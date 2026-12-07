use std::collections::HashSet;

use serde::{de::DeserializeOwned, Serialize};
use text_expander_engine::{ConflictRecord, Snippet};
use text_expander_storage::{OutboxEntry, VaultStore};
use uuid::Uuid;

use crate::crypto::{decrypt_payload, encrypt_payload, hash_account_sub, KdfParams, SyncKey};
use crate::protocol::{
    AccountPrefsPayload, DeltaBatch, DriveManifest, SnapshotPayload, SyncReport,
    ACCOUNT_PREFS_FILE_NAME, COMPACTION_DELTA_THRESHOLD, MANIFEST_FILE_NAME,
};
use crate::transport::{DriveFileMeta, DriveTransport};
use crate::SyncError;

const SYNC_KEY_START_PAGE_TOKEN: &str = "drive_start_page_token";
const SYNC_KEY_EPOCH: &str = "drive_sync_epoch";
const SYNC_KEY_DELTA_SEQ: &str = "drive_delta_counter";
const SYNC_KEY_KDF_PARAMS: &str = "drive_kdf_params_json";

/// Coordinates client-side encrypted delta sync, conflict resolution, and snapshot compaction
/// over Google Drive `spaces=appDataFolder`.
pub struct GoogleDriveSyncEngine<S, T> {
    store: S,
    transport: T,
    device_id: String,
    compaction_threshold: usize,
}

impl<S: VaultStore, T: DriveTransport> GoogleDriveSyncEngine<S, T> {
    pub fn new(store: S, transport: T, device_id: impl Into<String>) -> Self {
        Self {
            store,
            transport,
            device_id: device_id.into(),
            compaction_threshold: COMPACTION_DELTA_THRESHOLD,
        }
    }

    pub fn with_compaction_threshold(mut self, threshold: usize) -> Self {
        self.compaction_threshold = threshold.max(1);
        self
    }

    pub fn store(&self) -> &S {
        &self.store
    }

    pub fn store_mut(&mut self) -> &mut S {
        &mut self.store
    }

    pub fn transport(&self) -> &T {
        &self.transport
    }

    /// Executes one full pull -> merge -> push -> optional compaction sync cycle.
    pub fn sync_once(
        &mut self,
        access_token: &str,
        account_sub: &str,
        key: Option<&SyncKey>,
        kdf_params: Option<KdfParams>,
        now_ms: u64,
    ) -> Result<SyncReport, SyncError> {
        let mut report = SyncReport::default();
        let sub_hash = hash_account_sub(account_sub);

        let all_files = self.transport.list_app_data_files(access_token)?;
        let manifest_meta = all_files
            .iter()
            .find(|f| f.name == MANIFEST_FILE_NAME)
            .cloned();

        let (mut manifest, manifest_file_id, manifest_etag, is_bootstrap) = match manifest_meta {
            Some(meta) => {
                let downloaded = self.transport.download_file(access_token, &meta.id)?;
                let parsed: DriveManifest = serde_json::from_slice(&downloaded.bytes)?;
                if parsed.account_sub_hash != sub_hash {
                    return Err(SyncError::AccountMismatch);
                }
                if parsed.e2ee_enabled && key.is_none() {
                    return Err(SyncError::MissingEncryptionKey);
                }
                let etag = if downloaded.etag.is_empty() {
                    meta.etag
                } else {
                    downloaded.etag
                };
                (parsed, meta.id, etag, false)
            }
            None => {
                let created_manifest = DriveManifest {
                    schema_version: 1,
                    account_sub_hash: sub_hash,
                    active_snapshot_id: None,
                    sync_epoch: 1,
                    e2ee_enabled: key.is_some(),
                    kdf_params,
                    updated_at_ms: now_ms,
                };
                let bytes = serde_json::to_vec(&created_manifest)?;
                let meta = self.transport.create_app_data_file(
                    access_token,
                    MANIFEST_FILE_NAME,
                    "application/json",
                    &bytes,
                )?;
                (created_manifest, meta.id, meta.etag, true)
            }
        };

        report.sync_epoch = manifest.sync_epoch;

        let pending_outbox = self.store.list_outbox()?;
        let pending_ids: HashSet<Uuid> = pending_outbox
            .iter()
            .filter_map(|row| match &row.entry {
                OutboxEntry::UpsertSnippet(s) => Some(s.id),
                OutboxEntry::UpdateAccountPrefs { .. } => None,
            })
            .collect();

        // 1. Pull remote snapshot / deltas unless this device just bootstrapped an empty Drive.
        if !is_bootstrap {
            self.pull_remote_changes(
                access_token,
                key,
                &manifest,
                &all_files,
                &pending_ids,
                now_ms,
                &mut report,
            )?;
        }

        // 2. Push queued local mutations as a single immutable delta batch (+ account_prefs.enc).
        if !pending_outbox.is_empty() {
            let max_seq = pending_outbox.last().map(|r| r.seq).unwrap_or(0);
            let mut latest_snippets: Vec<Snippet> = Vec::new();
            let mut seen_ids = HashSet::new();
            let mut latest_account_prefs: Option<AccountPrefsPayload> = None;

            for row in pending_outbox.iter().rev() {
                match &row.entry {
                    OutboxEntry::UpsertSnippet(s) => {
                        if seen_ids.insert(s.id) {
                            latest_snippets.push(s.clone());
                        }
                    }
                    OutboxEntry::UpdateAccountPrefs { account, prefs } => {
                        if latest_account_prefs.is_none() {
                            latest_account_prefs = Some(AccountPrefsPayload {
                                account: account.clone(),
                                preferences: prefs.clone(),
                            });
                        }
                    }
                }
            }
            latest_snippets.reverse();

            if let Some(ref acct_prefs) = latest_account_prefs {
                self.upsert_account_prefs_file(access_token, key, &all_files, acct_prefs)?;
            }

            let counter = self.next_delta_counter()?;
            let delta_name = format!("delta_{}_{}_{}.enc", self.device_id, now_ms, counter);
            let batch = DeltaBatch {
                device_id: self.device_id.clone(),
                created_at_ms: now_ms,
                snippets: latest_snippets,
                account_prefs: latest_account_prefs,
            };
            let payload_bytes = encode_payload(&batch, key)?;
            self.transport.create_app_data_file(
                access_token,
                &delta_name,
                "application/octet-stream",
                &payload_bytes,
            )?;
            self.store.clear_outbox_through(max_seq)?;
            report.pushed_deltas += 1;
        }

        // Refresh startPageToken if this was the initial bootstrap so we don't re-fetch our own upload.
        if is_bootstrap
            || self
                .store
                .get_sync_state(SYNC_KEY_START_PAGE_TOKEN)?
                .is_none()
        {
            let token = self.transport.get_start_page_token(access_token)?;
            self.store
                .set_sync_state(SYNC_KEY_START_PAGE_TOKEN, &token)?;
        }

        // 3. Compact deltas into a fresh encrypted snapshot once threshold is exceeded.
        let latest_files = self.transport.list_app_data_files(access_token)?;
        let delta_files: Vec<DriveFileMeta> = latest_files
            .iter()
            .filter(|f| f.name.starts_with("delta_"))
            .cloned()
            .collect();

        if delta_files.len() > self.compaction_threshold {
            let new_epoch = manifest.sync_epoch + 1;
            let all_snippets = self.store.list_snippets(true)?;
            let account_prefs = self
                .store
                .get_account_meta()?
                .map(|account| -> Result<AccountPrefsPayload, SyncError> {
                    Ok(AccountPrefsPayload {
                        account,
                        preferences: self.store.get_preferences()?,
                    })
                })
                .transpose()?;

            let snapshot = SnapshotPayload {
                sync_epoch: new_epoch,
                created_at_ms: now_ms,
                snippets: all_snippets,
                account_prefs,
            };
            let snap_bytes = encode_payload(&snapshot, key)?;
            let snap_name = format!("snapshot_{new_epoch}.enc");
            let snap_meta = self.transport.create_app_data_file(
                access_token,
                &snap_name,
                "application/octet-stream",
                &snap_bytes,
            )?;

            let prev_snapshot_id = manifest.active_snapshot_id.clone();
            manifest.active_snapshot_id = Some(snap_meta.id.clone());
            manifest.sync_epoch = new_epoch;
            manifest.updated_at_ms = now_ms;
            let manifest_bytes = serde_json::to_vec(&manifest)?;

            match self.transport.update_file_if_match(
                access_token,
                &manifest_file_id,
                &manifest_etag,
                "application/json",
                &manifest_bytes,
            ) {
                Ok(_) => {
                    for old_delta in &delta_files {
                        let _ = self.transport.delete_file(access_token, &old_delta.id);
                    }
                    if let Some(old_snap_id) = prev_snapshot_id {
                        let _ = self.transport.delete_file(access_token, &old_snap_id);
                    }
                    report.compacted = true;
                    report.sync_epoch = new_epoch;
                }
                Err(SyncError::PreconditionFailed) => {
                    // Another device compacted first; drop our uncommitted snapshot and leave deltas intact.
                    let _ = self.transport.delete_file(access_token, &snap_meta.id);
                }
                Err(err) => return Err(err),
            }
        }

        self.store
            .set_sync_state(SYNC_KEY_EPOCH, &report.sync_epoch.to_string())?;
        Ok(report)
    }

    /// Convenience wrapper that loads remote or local Argon2id `KdfParams`, derives `SyncKey`
    /// when `passphrase` is provided, and runs `sync_once`.
    pub fn sync_with_passphrase(
        &mut self,
        access_token: &str,
        account_sub: &str,
        passphrase: Option<&str>,
        now_ms: u64,
    ) -> Result<SyncReport, SyncError> {
        let Some(pass) = passphrase.filter(|s| !s.is_empty()) else {
            return self.sync_once(access_token, account_sub, None, None, now_ms);
        };

        let remote_files = self.transport.list_app_data_files(access_token)?;
        let remote_kdf =
            if let Some(meta) = remote_files.iter().find(|f| f.name == MANIFEST_FILE_NAME) {
                let downloaded = self.transport.download_file(access_token, &meta.id)?;
                let manifest: DriveManifest = serde_json::from_slice(&downloaded.bytes)?;
                manifest.kdf_params
            } else {
                None
            };

        let kdf = match remote_kdf {
            Some(params) => {
                let json = serde_json::to_string(&params)?;
                self.store.set_sync_state(SYNC_KEY_KDF_PARAMS, &json)?;
                params
            }
            None => match self.store.get_sync_state(SYNC_KEY_KDF_PARAMS)? {
                Some(json) => serde_json::from_str(&json)?,
                None => {
                    let generated = KdfParams::generate_default();
                    let json = serde_json::to_string(&generated)?;
                    self.store.set_sync_state(SYNC_KEY_KDF_PARAMS, &json)?;
                    generated
                }
            },
        };

        let key = crate::crypto::derive_key_from_passphrase(pass, &kdf)?;
        self.sync_once(access_token, account_sub, Some(&key), Some(kdf), now_ms)
    }

    /// Deletes all files stored in Google Drive `appDataFolder`, revokes the OAuth token,
    /// and wipes all local snippets, preferences, tokens, and conflict records.
    pub fn delete_account_and_cloud_data(
        &mut self,
        access_token: &str,
        token_to_revoke: &str,
    ) -> Result<usize, SyncError> {
        let files = self.transport.list_app_data_files(access_token)?;
        let count = files.len();
        for file in files {
            self.transport.delete_file(access_token, &file.id)?;
        }
        self.transport.revoke_oauth_token(token_to_revoke)?;
        self.store.wipe_all_local_data()?;
        Ok(count)
    }

    #[allow(clippy::too_many_arguments)]
    fn pull_remote_changes(
        &mut self,
        access_token: &str,
        key: Option<&SyncKey>,
        manifest: &DriveManifest,
        all_files: &[DriveFileMeta],
        pending_ids: &HashSet<Uuid>,
        now_ms: u64,
        report: &mut SyncReport,
    ) -> Result<(), SyncError> {
        let existing_token = self.store.get_sync_state(SYNC_KEY_START_PAGE_TOKEN)?;

        match existing_token {
            None => {
                // Capture token before listing/applying files so concurrent writes aren't missed.
                let start_token = self.transport.get_start_page_token(access_token)?;

                if let Some(ref snap_id) = manifest.active_snapshot_id {
                    let downloaded = self.transport.download_file(access_token, snap_id)?;
                    let snapshot: SnapshotPayload = decode_payload(&downloaded.bytes, key)?;
                    for snippet in snapshot.snippets {
                        self.merge_remote_snippet(&snippet, pending_ids, now_ms, report)?;
                    }
                    if let Some(acct_prefs) = snapshot.account_prefs {
                        self.merge_remote_account_prefs(&acct_prefs)?;
                    }
                }

                if let Some(acct_meta) =
                    all_files.iter().find(|f| f.name == ACCOUNT_PREFS_FILE_NAME)
                {
                    let downloaded = self.transport.download_file(access_token, &acct_meta.id)?;
                    let acct_prefs: AccountPrefsPayload = decode_payload(&downloaded.bytes, key)?;
                    self.merge_remote_account_prefs(&acct_prefs)?;
                }

                let mut delta_metas: Vec<&DriveFileMeta> = all_files
                    .iter()
                    .filter(|f| f.name.starts_with("delta_"))
                    .collect();
                delta_metas.sort_by(|a, b| a.name.cmp(&b.name));

                for meta in delta_metas {
                    let downloaded = self.transport.download_file(access_token, &meta.id)?;
                    let batch: DeltaBatch = decode_payload(&downloaded.bytes, key)?;
                    self.apply_delta_batch(batch, pending_ids, now_ms, report)?;
                }

                self.store
                    .set_sync_state(SYNC_KEY_START_PAGE_TOKEN, &start_token)?;
            }
            Some(mut page_token) => {
                let mut changed_deltas: Vec<(String, String)> = Vec::new();
                let mut changed_account_prefs_id: Option<String> = None;
                let mut changed_snapshot_id: Option<String> = None;
                let newest_start_token: Option<String>;

                loop {
                    let page = self.transport.list_changes(access_token, &page_token)?;
                    for change in page.changes {
                        if change.removed {
                            continue;
                        }
                        if let Some(file) = change.file {
                            if file.name.starts_with("delta_") {
                                changed_deltas.push((file.name, file.id));
                            } else if file.name == ACCOUNT_PREFS_FILE_NAME {
                                changed_account_prefs_id = Some(file.id);
                            } else if manifest
                                .active_snapshot_id
                                .as_deref()
                                .is_some_and(|sid| sid == file.id)
                            {
                                changed_snapshot_id = Some(file.id);
                            }
                        }
                    }

                    if let Some(next) = page.next_page_token {
                        page_token = next;
                    } else {
                        newest_start_token = page.new_start_page_token;
                        break;
                    }
                }

                if let Some(snap_id) = changed_snapshot_id {
                    let downloaded = self.transport.download_file(access_token, &snap_id)?;
                    let snapshot: SnapshotPayload = decode_payload(&downloaded.bytes, key)?;
                    for snippet in snapshot.snippets {
                        self.merge_remote_snippet(&snippet, pending_ids, now_ms, report)?;
                    }
                    if let Some(acct_prefs) = snapshot.account_prefs {
                        self.merge_remote_account_prefs(&acct_prefs)?;
                    }
                }

                if let Some(acct_id) = changed_account_prefs_id {
                    let downloaded = self.transport.download_file(access_token, &acct_id)?;
                    let acct_prefs: AccountPrefsPayload = decode_payload(&downloaded.bytes, key)?;
                    self.merge_remote_account_prefs(&acct_prefs)?;
                }

                changed_deltas.sort_by(|a, b| a.0.cmp(&b.0));
                for (_, file_id) in changed_deltas {
                    let downloaded = self.transport.download_file(access_token, &file_id)?;
                    let batch: DeltaBatch = decode_payload(&downloaded.bytes, key)?;
                    if batch.device_id != self.device_id {
                        self.apply_delta_batch(batch, pending_ids, now_ms, report)?;
                    }
                }

                if let Some(tok) = newest_start_token {
                    self.store.set_sync_state(SYNC_KEY_START_PAGE_TOKEN, &tok)?;
                }
            }
        }

        Ok(())
    }

    fn apply_delta_batch(
        &mut self,
        batch: DeltaBatch,
        pending_ids: &HashSet<Uuid>,
        now_ms: u64,
        report: &mut SyncReport,
    ) -> Result<(), SyncError> {
        report.pulled_deltas += 1;
        for snippet in batch.snippets {
            self.merge_remote_snippet(&snippet, pending_ids, now_ms, report)?;
        }
        if let Some(acct_prefs) = batch.account_prefs {
            self.merge_remote_account_prefs(&acct_prefs)?;
        }
        Ok(())
    }

    fn merge_remote_snippet(
        &mut self,
        remote: &Snippet,
        pending_ids: &HashSet<Uuid>,
        now_ms: u64,
        report: &mut SyncReport,
    ) -> Result<(), SyncError> {
        match self.store.get_snippet(remote.id)? {
            None => {
                self.store.upsert_snippet(remote, false)?;
                report.merged_snippets += 1;
            }
            Some(local) => {
                let differs = local.trigger != remote.trigger
                    || local.replacement != remote.replacement
                    || local.deleted != remote.deleted;
                let is_concurrent_conflict = differs
                    && pending_ids.contains(&remote.id)
                    && local.updated_at.device_id != remote.updated_at.device_id;

                if remote.updated_at > local.updated_at {
                    if is_concurrent_conflict {
                        self.store.record_conflict(&ConflictRecord {
                            snippet_id: remote.id,
                            trigger: remote.trigger.clone(),
                            winning_replacement: remote.replacement.clone(),
                            superseded_replacement: local.replacement.clone(),
                            winning_hlc: remote.updated_at.clone(),
                            superseded_hlc: local.updated_at.clone(),
                            detected_at_ms: now_ms,
                        })?;
                        report.conflicts_recorded += 1;
                    }
                    self.store.upsert_snippet(remote, false)?;
                    report.merged_snippets += 1;
                } else if local.updated_at > remote.updated_at && is_concurrent_conflict {
                    self.store.record_conflict(&ConflictRecord {
                        snippet_id: local.id,
                        trigger: local.trigger.clone(),
                        winning_replacement: local.replacement.clone(),
                        superseded_replacement: remote.replacement.clone(),
                        winning_hlc: local.updated_at.clone(),
                        superseded_hlc: remote.updated_at.clone(),
                        detected_at_ms: now_ms,
                    })?;
                    report.conflicts_recorded += 1;
                }
            }
        }
        Ok(())
    }

    fn merge_remote_account_prefs(
        &mut self,
        remote: &AccountPrefsPayload,
    ) -> Result<(), SyncError> {
        let local_acct = self.store.get_account_meta()?;
        let should_apply_acct = match local_acct {
            None => true,
            Some(local) => remote.account.updated_at > local.updated_at,
        };
        if should_apply_acct {
            self.store.set_account_meta(&remote.account, false)?;
        }

        let local_prefs = self.store.get_preferences()?;
        if remote.preferences.updated_at > local_prefs.updated_at {
            self.store.set_preferences(&remote.preferences, false)?;
        }
        Ok(())
    }

    fn upsert_account_prefs_file(
        &self,
        access_token: &str,
        key: Option<&SyncKey>,
        all_files: &[DriveFileMeta],
        payload: &AccountPrefsPayload,
    ) -> Result<(), SyncError> {
        let bytes = encode_payload(payload, key)?;
        if let Some(existing) = all_files.iter().find(|f| f.name == ACCOUNT_PREFS_FILE_NAME) {
            self.transport.update_file_if_match(
                access_token,
                &existing.id,
                &existing.etag,
                "application/octet-stream",
                &bytes,
            )?;
        } else {
            self.transport.create_app_data_file(
                access_token,
                ACCOUNT_PREFS_FILE_NAME,
                "application/octet-stream",
                &bytes,
            )?;
        }
        Ok(())
    }

    fn next_delta_counter(&mut self) -> Result<u64, SyncError> {
        let current = self
            .store
            .get_sync_state(SYNC_KEY_DELTA_SEQ)?
            .and_then(|v| v.parse::<u64>().ok())
            .unwrap_or(0);
        let next = current + 1;
        self.store
            .set_sync_state(SYNC_KEY_DELTA_SEQ, &next.to_string())?;
        Ok(next)
    }
}

fn encode_payload<T: Serialize>(value: &T, key: Option<&SyncKey>) -> Result<Vec<u8>, SyncError> {
    let json = serde_json::to_vec(value)?;
    match key {
        Some(sync_key) => encrypt_payload(sync_key, &json),
        None => Ok(json),
    }
}

fn decode_payload<T: DeserializeOwned>(raw: &[u8], key: Option<&SyncKey>) -> Result<T, SyncError> {
    let plaintext = match key {
        Some(sync_key) => decrypt_payload(sync_key, raw)?,
        None => raw.to_vec(),
    };
    Ok(serde_json::from_slice(&plaintext)?)
}
