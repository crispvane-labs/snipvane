//! Several devices sharing one simulated Google Drive. Nothing that was saved may get lost.

use std::cell::RefCell;

use text_expander_engine::{HlcTimestamp, Snippet};
use text_expander_storage::{SqliteVaultStore, VaultStore};
use text_expander_sync::{
    derive_key_from_passphrase, ChangesPage, DownloadedFile, DriveFileMeta, DriveTransport,
    GoogleDriveSyncEngine, InMemoryDriveTransport, KdfParams, SyncError, SyncReport,
    MANIFEST_FILE_NAME,
};

const TOKEN: &str = "token";
const ACCOUNT: &str = "account";

type Interruption = RefCell<Option<Box<dyn FnOnce()>>>;

/// One device's connection to the shared Drive. Something else can happen between two of its requests.
#[derive(Default)]
struct Connection {
    drive: InMemoryDriveTransport,
    before_listing_changes: Interruption,
    before_upload: Interruption,
    cannot_revoke: bool,
}

impl Connection {
    fn interrupt(interruption: &Interruption) {
        let action = interruption.borrow_mut().take();
        if let Some(action) = action {
            action();
        }
    }
}

impl DriveTransport for Connection {
    fn list_app_data_files(&self, token: &str) -> Result<Vec<DriveFileMeta>, SyncError> {
        self.drive.list_app_data_files(token)
    }

    fn download_file(&self, token: &str, id: &str) -> Result<DownloadedFile, SyncError> {
        self.drive.download_file(token, id)
    }

    fn create_app_data_file(
        &self,
        token: &str,
        name: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError> {
        Self::interrupt(&self.before_upload);
        self.drive
            .create_app_data_file(token, name, mime_type, bytes)
    }

    fn update_file_if_match(
        &self,
        token: &str,
        id: &str,
        etag: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError> {
        self.drive
            .update_file_if_match(token, id, etag, mime_type, bytes)
    }

    fn delete_file(&self, token: &str, id: &str) -> Result<(), SyncError> {
        self.drive.delete_file(token, id)
    }

    fn get_start_page_token(&self, token: &str) -> Result<String, SyncError> {
        self.drive.get_start_page_token(token)
    }

    fn list_changes(&self, token: &str, page_token: &str) -> Result<ChangesPage, SyncError> {
        Self::interrupt(&self.before_listing_changes);
        self.drive.list_changes(token, page_token)
    }

    fn revoke_oauth_token(&self, token: &str) -> Result<(), SyncError> {
        if self.cannot_revoke {
            return Err(SyncError::Transport("no connection".to_string()));
        }
        self.drive.revoke_oauth_token(token)
    }
}

struct Device {
    name: &'static str,
    sync: GoogleDriveSyncEngine<SqliteVaultStore, Connection>,
}

impl Device {
    fn new(name: &'static str, drive: &InMemoryDriveTransport) -> Self {
        Self::with_store(name, drive, SqliteVaultStore::open_in_memory().unwrap())
    }

    fn with_store(
        name: &'static str,
        drive: &InMemoryDriveTransport,
        store: SqliteVaultStore,
    ) -> Self {
        let connection = Connection {
            drive: drive.clone(),
            ..Connection::default()
        };
        Self {
            name,
            sync: GoogleDriveSyncEngine::new(store, connection, name),
        }
    }

    fn compacting_above(mut self, deltas: usize) -> Self {
        self.sync = self.sync.with_compaction_threshold(deltas);
        self
    }

    fn save(&mut self, trigger: &str, at: u64) {
        let snippet = Snippet::new(trigger, "text", HlcTimestamp::new(at, 0, self.name));
        self.sync
            .store_mut()
            .upsert_snippet(&snippet, true)
            .unwrap();
    }

    fn try_sync(&mut self, at: u64) -> Result<SyncReport, SyncError> {
        self.sync.sync_once(TOKEN, ACCOUNT, None, None, at)
    }

    fn sync(&mut self, at: u64) -> SyncReport {
        self.try_sync(at)
            .unwrap_or_else(|error| panic!("{} cannot sync: {error}", self.name))
    }

    fn triggers(&self) -> Vec<String> {
        let snippets = self.sync.store().list_snippets(false).unwrap();
        snippets.into_iter().map(|s| s.trigger).collect()
    }
}

fn shared_drive() -> InMemoryDriveTransport {
    let drive = InMemoryDriveTransport::new();
    drive.authorize_token(TOKEN, ACCOUNT);
    drive
}

#[test]
fn compaction_keeps_what_another_device_uploads_at_the_same_time() {
    let drive = shared_drive();
    let mut a = Device::new("a", &drive).compacting_above(1);
    let mut b = Device::new("b", &drive);
    a.save(";1", 100);
    a.sync(110);
    b.sync(120);

    a.save(";2", 200);
    b.save(";3", 200);
    a.sync
        .transport()
        .before_upload
        .replace(Some(Box::new(move || {
            b.sync(210);
        })));
    assert!(a.sync(220).compacted);

    let mut new_device = Device::new("c", &drive);
    new_device.sync(300);
    assert_eq!(new_device.triggers(), [";1", ";2", ";3"]);
    a.sync(310);
    assert_eq!(a.triggers(), [";1", ";2", ";3"]);
}

#[test]
fn a_device_that_was_offline_during_a_compaction_catches_up() {
    let drive = shared_drive();
    let mut a = Device::new("a", &drive).compacting_above(1);
    let mut b = Device::new("b", &drive);
    a.save(";1", 100);
    a.sync(110);
    b.sync(120);

    a.save(";2", 200);
    assert!(a.sync(210).compacted);

    b.sync(300);
    assert_eq!(b.triggers(), [";1", ";2"]);
}

#[test]
fn a_compaction_in_the_middle_of_a_sync_is_not_missed() {
    let drive = shared_drive();
    let mut a = Device::new("a", &drive).compacting_above(1);
    let mut b = Device::new("b", &drive);
    a.save(";1", 100);
    a.sync(110);
    b.sync(120);

    a.save(";2", 200);
    let interruption = move || assert!(a.sync(210).compacted);
    b.sync
        .transport()
        .before_listing_changes
        .replace(Some(Box::new(interruption)));
    // This attempt may fail or be incomplete, but the next one has to see everything.
    let _ = b.try_sync(300);
    b.sync(310);
    assert_eq!(b.triggers(), [";1", ";2"]);
}

#[test]
fn files_left_without_a_manifest_are_still_used() {
    let drive = shared_drive();
    let mut a = Device::new("a", &drive);
    a.save(";1", 100);
    a.sync(110);
    for file in drive.list_app_data_files(TOKEN).unwrap() {
        if file.name == MANIFEST_FILE_NAME {
            drive.delete_file(TOKEN, &file.id).unwrap();
        }
    }

    let mut b = Device::new("b", &drive).compacting_above(1);
    b.save(";2", 200);
    b.sync(210);
    assert_eq!(b.triggers(), [";1", ";2"]);
    let mut new_device = Device::new("c", &drive);
    new_device.sync(300);
    assert_eq!(new_device.triggers(), [";1", ";2"]);
}

#[test]
fn a_restored_backup_gets_back_what_the_device_had_uploaded_since() {
    let folder = std::env::temp_dir().join(format!("sync-backup-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir(&folder).unwrap();
    let vault = folder.join("vault.sqlite");
    let backup = folder.join("backup.sqlite");
    let drive = shared_drive();

    let open = || Device::with_store("a", &drive, SqliteVaultStore::open(&vault).unwrap());
    let mut a = open();
    a.save(";1", 100);
    a.sync(110);
    drop(a);
    std::fs::copy(&vault, &backup).unwrap();
    let mut a = open();
    a.save(";2", 200);
    a.sync(210);
    drop(a);

    std::fs::copy(&backup, &vault).unwrap();
    let mut a = open();
    assert_eq!(a.triggers(), [";1"]);
    a.sync(300);
    assert_eq!(a.triggers(), [";1", ";2"]);
    std::fs::remove_dir_all(&folder).unwrap();
}

#[test]
fn a_passphrase_is_refused_if_the_synced_data_is_not_encrypted() {
    let drive = shared_drive();
    let mut a = Device::new("a", &drive);
    let mut b = Device::new("b", &drive);
    a.save(";1", 100);
    a.sync(110);
    b.sync(120);

    // Encrypting only what comes next would lock out every other device.
    a.save(";2", 200);
    let result = a
        .sync
        .sync_with_passphrase(TOKEN, ACCOUNT, Some("passphrase"), 210);
    assert!(result.is_err());
    b.sync(220);
    a.sync(230);
    b.sync(240);
    assert_eq!(b.triggers(), [";1", ";2"]);
}

#[test]
fn deleting_everything_clears_the_device_even_if_the_token_cannot_be_revoked() {
    let drive = shared_drive();
    let mut a = Device::new("a", &drive);
    a.save(";1", 100);
    a.sync(110);

    let connection = Connection {
        drive: drive.clone(),
        cannot_revoke: true,
        ..Connection::default()
    };
    let mut sync = GoogleDriveSyncEngine::new(a.sync.store_mut(), connection, "a");
    assert!(
        sync.delete_account_and_cloud_data(TOKEN, "refresh-token")
            .is_err(),
        "the failure has to be reported"
    );
    assert!(a.sync.store().list_snippets(true).unwrap().is_empty());
    assert!(drive.list_app_data_files(TOKEN).unwrap().is_empty());
}

#[test]
fn key_derivation_refuses_costs_that_would_hang_the_app() {
    let params = |mem_cost_kib, time_cost, parallelism| KdfParams {
        mem_cost_kib,
        time_cost,
        parallelism,
        ..KdfParams::generate_default()
    };
    // The manifest on Drive is not protected against changes, so these can be anything.
    assert!(derive_key_from_passphrase("passphrase", &params(64, 5_000, 1)).is_err());
    assert!(derive_key_from_passphrase("passphrase", &params(4_096, 1, 500)).is_err());
    assert!(derive_key_from_passphrase("passphrase", &params(1_024, 1, 1)).is_ok());
}

/// A small generator, so that a failure can be repeated.
struct Random(u64);

impl Random {
    fn below(&mut self, limit: usize) -> usize {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        ((self.0 >> 33) as usize) % limit
    }
}

#[test]
fn devices_agree_after_any_sequence_of_edits_and_syncs() {
    for seed in 0..100 {
        let mut random = Random(seed);
        let drive = shared_drive();
        let mut devices = ["a", "b", "c"].map(|name| Device::new(name, &drive).compacting_above(2));
        let ids: Vec<_> = (0..6).map(|_| uuid::Uuid::new_v4()).collect();
        let mut newest = [None; 6];
        for step in 1..=150 {
            let device = &mut devices[random.below(3)];
            if random.below(3) == 0 {
                device.sync(step);
                continue;
            }
            let edited = random.below(ids.len());
            let mut snippet = Snippet::new(
                format!(";{edited}"),
                step.to_string(),
                HlcTimestamp::new(step, 0, device.name),
            );
            snippet.id = ids[edited];
            snippet.deleted = random.below(5) == 0;
            device
                .sync
                .store_mut()
                .upsert_snippet(&snippet, true)
                .unwrap();
            newest[edited] = Some((step, snippet.deleted));
        }

        // The first round uploads everything, the second one downloads it.
        for round in 0..2 {
            for device in &mut devices {
                device.sync(1_000 + round);
            }
        }
        let mut new_device = Device::new("d", &drive);
        new_device.sync(2_000);
        for device in devices.iter().chain([&new_device]) {
            for (index, expected) in newest.iter().enumerate() {
                let found = device.sync.store().get_snippet(ids[index]).unwrap();
                let found = found.map(|s| (s.replacement.parse().unwrap(), s.deleted));
                assert_eq!(&found, expected, "device {}, seed {seed}", device.name);
            }
        }
    }
}
