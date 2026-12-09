#[cfg(feature = "sqlite")]
use std::path::Path;

#[cfg(feature = "sqlite")]
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use text_expander_engine::{
    AccountSyncMeta, ConflictRecord, HlcTimestamp, Snippet, UserPreferences,
};
#[cfg(feature = "sqlite")]
use text_expander_engine::{CaseMode, PlatformKind, TriggerBoundary};
use uuid::Uuid;

#[cfg(feature = "sqlite")]
use crate::schema::initialize_database;
use crate::StorageError;

/// Queued local mutation awaiting upload to Google Drive `appDataFolder`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum OutboxEntry {
    UpsertSnippet(Snippet),
    UpdateAccountPrefs {
        account: AccountSyncMeta,
        prefs: UserPreferences,
    },
}

/// Outbox row paired with its SQLite sequence ID for safe post-upload deletion.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingOutboxRow {
    pub seq: i64,
    pub entry: OutboxEntry,
    pub created_at_ms: u64,
}

/// Persistence abstraction shared by the sync engine and platform FFI wrapper.
pub trait VaultStore {
    fn upsert_snippet(
        &mut self,
        snippet: &Snippet,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError>;
    fn soft_delete_snippet(
        &mut self,
        id: Uuid,
        deleted_at: HlcTimestamp,
        enqueue_outbox: bool,
    ) -> Result<bool, StorageError>;
    fn get_snippet(&self, id: Uuid) -> Result<Option<Snippet>, StorageError>;
    fn list_snippets(&self, include_deleted: bool) -> Result<Vec<Snippet>, StorageError>;

    fn get_account_meta(&self) -> Result<Option<AccountSyncMeta>, StorageError>;
    fn set_account_meta(
        &mut self,
        meta: &AccountSyncMeta,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError>;

    fn get_preferences(&self) -> Result<UserPreferences, StorageError>;
    fn set_preferences(
        &mut self,
        prefs: &UserPreferences,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError>;

    fn list_outbox(&self) -> Result<Vec<PendingOutboxRow>, StorageError>;
    fn clear_outbox_through(&mut self, max_seq: i64) -> Result<(), StorageError>;

    fn record_conflict(&mut self, conflict: &ConflictRecord) -> Result<(), StorageError>;
    fn list_conflicts(&self) -> Result<Vec<ConflictRecord>, StorageError>;

    fn get_sync_state(&self, key: &str) -> Result<Option<String>, StorageError>;
    fn set_sync_state(&mut self, key: &str, value: &str) -> Result<(), StorageError>;
    fn remove_sync_state(&mut self, key: &str) -> Result<(), StorageError>;

    /// Deletes all local snippets, account metadata, preferences, outbox, sync tokens, and conflicts.
    fn wipe_all_local_data(&mut self) -> Result<(), StorageError>;
}

impl<V: VaultStore> VaultStore for &mut V {
    fn upsert_snippet(
        &mut self,
        snippet: &Snippet,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError> {
        (**self).upsert_snippet(snippet, enqueue_outbox)
    }

    fn soft_delete_snippet(
        &mut self,
        id: Uuid,
        deleted_at: HlcTimestamp,
        enqueue_outbox: bool,
    ) -> Result<bool, StorageError> {
        (**self).soft_delete_snippet(id, deleted_at, enqueue_outbox)
    }

    fn get_snippet(&self, id: Uuid) -> Result<Option<Snippet>, StorageError> {
        (**self).get_snippet(id)
    }

    fn list_snippets(&self, include_deleted: bool) -> Result<Vec<Snippet>, StorageError> {
        (**self).list_snippets(include_deleted)
    }

    fn get_account_meta(&self) -> Result<Option<AccountSyncMeta>, StorageError> {
        (**self).get_account_meta()
    }

    fn set_account_meta(
        &mut self,
        meta: &AccountSyncMeta,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError> {
        (**self).set_account_meta(meta, enqueue_outbox)
    }

    fn get_preferences(&self) -> Result<UserPreferences, StorageError> {
        (**self).get_preferences()
    }

    fn set_preferences(
        &mut self,
        prefs: &UserPreferences,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError> {
        (**self).set_preferences(prefs, enqueue_outbox)
    }

    fn list_outbox(&self) -> Result<Vec<PendingOutboxRow>, StorageError> {
        (**self).list_outbox()
    }

    fn clear_outbox_through(&mut self, max_seq: i64) -> Result<(), StorageError> {
        (**self).clear_outbox_through(max_seq)
    }

    fn record_conflict(&mut self, conflict: &ConflictRecord) -> Result<(), StorageError> {
        (**self).record_conflict(conflict)
    }

    fn list_conflicts(&self) -> Result<Vec<ConflictRecord>, StorageError> {
        (**self).list_conflicts()
    }

    fn get_sync_state(&self, key: &str) -> Result<Option<String>, StorageError> {
        (**self).get_sync_state(key)
    }

    fn set_sync_state(&mut self, key: &str, value: &str) -> Result<(), StorageError> {
        (**self).set_sync_state(key, value)
    }

    fn remove_sync_state(&mut self, key: &str) -> Result<(), StorageError> {
        (**self).remove_sync_state(key)
    }

    fn wipe_all_local_data(&mut self) -> Result<(), StorageError> {
        (**self).wipe_all_local_data()
    }
}

/// SQLite-backed implementation of `VaultStore`.
#[cfg(feature = "sqlite")]
pub struct SqliteVaultStore {
    conn: Connection,
}

#[cfg(feature = "sqlite")]
impl SqliteVaultStore {
    /// Opens or creates an on-disk SQLite WAL vault at `path`.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, StorageError> {
        let conn = Connection::open(&path)?;
        make_private(path.as_ref());
        initialize_database(&conn, true)?;
        Ok(Self { conn })
    }

    /// Opens an isolated in-memory vault for unit tests and ephemeral validation.
    pub fn open_in_memory() -> Result<Self, StorageError> {
        let conn = Connection::open_in_memory()?;
        initialize_database(&conn, false)?;
        Ok(Self { conn })
    }

    fn enqueue_outbox_internal(
        tx: &rusqlite::Transaction<'_>,
        entry: &OutboxEntry,
        created_at_ms: u64,
    ) -> Result<(), StorageError> {
        let entry_json = serde_json::to_string(entry)?;
        let ts = i64::try_from(created_at_ms).unwrap_or(i64::MAX);
        tx.execute(
            "INSERT INTO sync_outbox (entry_json, created_at_ms) VALUES (?1, ?2)",
            params![entry_json, ts],
        )?;
        Ok(())
    }

    fn load_account_meta_conn(conn: &Connection) -> Result<Option<AccountSyncMeta>, StorageError> {
        let payload: Option<String> = conn
            .query_row(
                "SELECT payload_json FROM account_meta WHERE singleton_id = 1",
                [],
                |row| row.get(0),
            )
            .optional()?;
        match payload {
            Some(json) => Ok(Some(serde_json::from_str(&json)?)),
            None => Ok(None),
        }
    }

    fn load_preferences_conn(conn: &Connection) -> Result<UserPreferences, StorageError> {
        let payload: Option<String> = conn
            .query_row(
                "SELECT payload_json FROM user_prefs WHERE singleton_id = 1",
                [],
                |row| row.get(0),
            )
            .optional()?;
        match payload {
            Some(json) => Ok(serde_json::from_str(&json)?),
            None => Ok(UserPreferences::default()),
        }
    }
}

#[cfg(feature = "sqlite")]
impl VaultStore for SqliteVaultStore {
    fn upsert_snippet(
        &mut self,
        snippet: &Snippet,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError> {
        let tx = self.conn.transaction()?;
        let boundary_json = serde_json::to_string(&snippet.boundary)?;
        let case_mode_json = serde_json::to_string(&snippet.case_mode)?;
        let tags_json = serde_json::to_string(&snippet.tags)?;
        let app_exclusions_json = serde_json::to_string(&snippet.app_exclusions)?;
        let platform_exclusions_json = serde_json::to_string(&snippet.platform_exclusions)?;
        let wall_ms = i64::try_from(snippet.updated_at.wall_ms).unwrap_or(i64::MAX);

        tx.execute(
            r#"
            INSERT INTO snippets (
                id, trigger_text, replacement_text, boundary, case_mode, folder,
                tags_json, app_exclusions_json, platform_exclusions_json, enabled,
                hlc_wall_ms, hlc_counter, hlc_device_id, deleted
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
            ON CONFLICT(id) DO UPDATE SET
                trigger_text = excluded.trigger_text,
                replacement_text = excluded.replacement_text,
                boundary = excluded.boundary,
                case_mode = excluded.case_mode,
                folder = excluded.folder,
                tags_json = excluded.tags_json,
                app_exclusions_json = excluded.app_exclusions_json,
                platform_exclusions_json = excluded.platform_exclusions_json,
                enabled = excluded.enabled,
                hlc_wall_ms = excluded.hlc_wall_ms,
                hlc_counter = excluded.hlc_counter,
                hlc_device_id = excluded.hlc_device_id,
                deleted = excluded.deleted
            "#,
            params![
                snippet.id.to_string(),
                snippet.trigger,
                snippet.replacement,
                boundary_json,
                case_mode_json,
                snippet.folder,
                tags_json,
                app_exclusions_json,
                platform_exclusions_json,
                i64::from(snippet.enabled),
                wall_ms,
                i64::from(snippet.updated_at.counter),
                snippet.updated_at.device_id,
                i64::from(snippet.deleted),
            ],
        )?;

        if enqueue_outbox {
            Self::enqueue_outbox_internal(
                &tx,
                &OutboxEntry::UpsertSnippet(snippet.clone()),
                snippet.updated_at.wall_ms,
            )?;
        }

        tx.commit()?;
        Ok(())
    }

    fn soft_delete_snippet(
        &mut self,
        id: Uuid,
        deleted_at: HlcTimestamp,
        enqueue_outbox: bool,
    ) -> Result<bool, StorageError> {
        let Some(mut existing) = self.get_snippet(id)? else {
            return Ok(false);
        };
        existing.deleted = true;
        existing.enabled = false;
        existing.updated_at = deleted_at;
        self.upsert_snippet(&existing, enqueue_outbox)?;
        Ok(true)
    }

    fn get_snippet(&self, id: Uuid) -> Result<Option<Snippet>, StorageError> {
        let mut stmt = self.conn.prepare(
            r#"
            SELECT id, trigger_text, replacement_text, boundary, case_mode, folder,
                   tags_json, app_exclusions_json, platform_exclusions_json, enabled,
                   hlc_wall_ms, hlc_counter, hlc_device_id, deleted
            FROM snippets
            WHERE id = ?1
            "#,
        )?;

        let row = stmt
            .query_row(params![id.to_string()], row_to_snippet)
            .optional()?;
        match row {
            Some(Ok(snippet)) => Ok(Some(snippet)),
            Some(Err(err)) => Err(err),
            None => Ok(None),
        }
    }

    fn list_snippets(&self, include_deleted: bool) -> Result<Vec<Snippet>, StorageError> {
        let sql = if include_deleted {
            r#"
            SELECT id, trigger_text, replacement_text, boundary, case_mode, folder,
                   tags_json, app_exclusions_json, platform_exclusions_json, enabled,
                   hlc_wall_ms, hlc_counter, hlc_device_id, deleted
            FROM snippets
            ORDER BY trigger_text ASC
            "#
        } else {
            r#"
            SELECT id, trigger_text, replacement_text, boundary, case_mode, folder,
                   tags_json, app_exclusions_json, platform_exclusions_json, enabled,
                   hlc_wall_ms, hlc_counter, hlc_device_id, deleted
            FROM snippets
            WHERE deleted = 0
            ORDER BY trigger_text ASC
            "#
        };

        let mut stmt = self.conn.prepare(sql)?;
        let rows = stmt.query_map([], row_to_snippet)?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item??);
        }
        Ok(out)
    }

    fn get_account_meta(&self) -> Result<Option<AccountSyncMeta>, StorageError> {
        Self::load_account_meta_conn(&self.conn)
    }

    fn set_account_meta(
        &mut self,
        meta: &AccountSyncMeta,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError> {
        let json = serde_json::to_string(meta)?;
        let prefs = Self::load_preferences_conn(&self.conn)?;
        let tx = self.conn.transaction()?;
        tx.execute(
            r#"
            INSERT INTO account_meta (singleton_id, payload_json)
            VALUES (1, ?1)
            ON CONFLICT(singleton_id) DO UPDATE SET payload_json = excluded.payload_json
            "#,
            params![json],
        )?;
        if enqueue_outbox {
            Self::enqueue_outbox_internal(
                &tx,
                &OutboxEntry::UpdateAccountPrefs {
                    account: meta.clone(),
                    prefs,
                },
                meta.updated_at.wall_ms,
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    fn get_preferences(&self) -> Result<UserPreferences, StorageError> {
        Self::load_preferences_conn(&self.conn)
    }

    fn set_preferences(
        &mut self,
        prefs: &UserPreferences,
        enqueue_outbox: bool,
    ) -> Result<(), StorageError> {
        let json = serde_json::to_string(prefs)?;
        let account = Self::load_account_meta_conn(&self.conn)?;
        let tx = self.conn.transaction()?;
        tx.execute(
            r#"
            INSERT INTO user_prefs (singleton_id, payload_json)
            VALUES (1, ?1)
            ON CONFLICT(singleton_id) DO UPDATE SET payload_json = excluded.payload_json
            "#,
            params![json],
        )?;
        if enqueue_outbox {
            if let Some(account_meta) = account {
                Self::enqueue_outbox_internal(
                    &tx,
                    &OutboxEntry::UpdateAccountPrefs {
                        account: account_meta,
                        prefs: prefs.clone(),
                    },
                    prefs.updated_at.wall_ms,
                )?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    fn list_outbox(&self) -> Result<Vec<PendingOutboxRow>, StorageError> {
        let mut stmt = self
            .conn
            .prepare("SELECT seq, entry_json, created_at_ms FROM sync_outbox ORDER BY seq ASC")?;
        let rows = stmt.query_map([], |row| {
            let seq: i64 = row.get(0)?;
            let entry_json: String = row.get(1)?;
            let created_at_ms: i64 = row.get(2)?;
            Ok((seq, entry_json, created_at_ms))
        })?;

        let mut out = Vec::new();
        for row in rows {
            let (seq, entry_json, created_at_ms) = row?;
            let entry: OutboxEntry = serde_json::from_str(&entry_json)?;
            out.push(PendingOutboxRow {
                seq,
                entry,
                created_at_ms: u64::try_from(created_at_ms).unwrap_or(0),
            });
        }
        Ok(out)
    }

    fn clear_outbox_through(&mut self, max_seq: i64) -> Result<(), StorageError> {
        self.conn
            .execute("DELETE FROM sync_outbox WHERE seq <= ?1", params![max_seq])?;
        Ok(())
    }

    fn record_conflict(&mut self, conflict: &ConflictRecord) -> Result<(), StorageError> {
        let winning_hlc_json = serde_json::to_string(&conflict.winning_hlc)?;
        let superseded_hlc_json = serde_json::to_string(&conflict.superseded_hlc)?;
        let detected_at = i64::try_from(conflict.detected_at_ms).unwrap_or(i64::MAX);
        self.conn.execute(
            r#"
            INSERT INTO conflict_history (
                snippet_id, trigger_text, winning_replacement, superseded_replacement,
                winning_hlc_json, superseded_hlc_json, detected_at_ms
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
            "#,
            params![
                conflict.snippet_id.to_string(),
                conflict.trigger,
                conflict.winning_replacement,
                conflict.superseded_replacement,
                winning_hlc_json,
                superseded_hlc_json,
                detected_at,
            ],
        )?;
        Ok(())
    }

    fn list_conflicts(&self) -> Result<Vec<ConflictRecord>, StorageError> {
        let mut stmt = self.conn.prepare(
            r#"
            SELECT snippet_id, trigger_text, winning_replacement, superseded_replacement,
                   winning_hlc_json, superseded_hlc_json, detected_at_ms
            FROM conflict_history
            ORDER BY id DESC
            "#,
        )?;
        let rows = stmt.query_map([], |row| {
            let id_str: String = row.get(0)?;
            let trigger: String = row.get(1)?;
            let winning_replacement: String = row.get(2)?;
            let superseded_replacement: String = row.get(3)?;
            let winning_hlc_json: String = row.get(4)?;
            let superseded_hlc_json: String = row.get(5)?;
            let detected_at_ms: i64 = row.get(6)?;
            Ok((
                id_str,
                trigger,
                winning_replacement,
                superseded_replacement,
                winning_hlc_json,
                superseded_hlc_json,
                detected_at_ms,
            ))
        })?;

        let mut out = Vec::new();
        for row in rows {
            let (
                id_str,
                trigger,
                winning_replacement,
                superseded_replacement,
                winning_hlc_json,
                superseded_hlc_json,
                detected_at_ms,
            ) = row?;
            let snippet_id = Uuid::parse_str(&id_str)
                .map_err(|e| StorageError::CorruptData(format!("invalid conflict UUID: {e}")))?;
            out.push(ConflictRecord {
                snippet_id,
                trigger,
                winning_replacement,
                superseded_replacement,
                winning_hlc: serde_json::from_str(&winning_hlc_json)?,
                superseded_hlc: serde_json::from_str(&superseded_hlc_json)?,
                detected_at_ms: u64::try_from(detected_at_ms).unwrap_or(0),
            });
        }
        Ok(out)
    }

    fn get_sync_state(&self, key: &str) -> Result<Option<String>, StorageError> {
        let val = self
            .conn
            .query_row(
                "SELECT value FROM sync_state WHERE key = ?1",
                params![key],
                |row| row.get(0),
            )
            .optional()?;
        Ok(val)
    }

    fn set_sync_state(&mut self, key: &str, value: &str) -> Result<(), StorageError> {
        self.conn.execute(
            r#"
            INSERT INTO sync_state (key, value)
            VALUES (?1, ?2)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            "#,
            params![key, value],
        )?;
        Ok(())
    }

    fn remove_sync_state(&mut self, key: &str) -> Result<(), StorageError> {
        self.conn
            .execute("DELETE FROM sync_state WHERE key = ?1", params![key])?;
        Ok(())
    }

    fn wipe_all_local_data(&mut self) -> Result<(), StorageError> {
        let tx = self.conn.transaction()?;
        tx.execute_batch(
            r#"
            DELETE FROM snippets;
            DELETE FROM account_meta;
            DELETE FROM user_prefs;
            DELETE FROM sync_outbox;
            DELETE FROM sync_state;
            DELETE FROM conflict_history;
            "#,
        )?;
        tx.commit()?;
        // Deleted rows can still be read from the files until SQLite has rewritten them.
        self.conn
            .execute_batch("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }
}

/// Lets only this user read the vault. SQLite gives the files that it adds next to it the same permissions.
#[cfg(feature = "sqlite")]
fn make_private(path: &Path) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        // Not every file system has permissions, and an in-memory database has no file.
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
    }
    #[cfg(not(unix))]
    let _ = path;
}

#[cfg(feature = "sqlite")]
fn row_to_snippet(row: &rusqlite::Row<'_>) -> rusqlite::Result<Result<Snippet, StorageError>> {
    let id_str: String = row.get(0)?;
    let trigger: String = row.get(1)?;
    let replacement: String = row.get(2)?;
    let boundary_json: String = row.get(3)?;
    let case_mode_json: String = row.get(4)?;
    let folder: String = row.get(5)?;
    let tags_json: String = row.get(6)?;
    let app_exclusions_json: String = row.get(7)?;
    let platform_exclusions_json: String = row.get(8)?;
    let enabled: i64 = row.get(9)?;
    let hlc_wall_ms: i64 = row.get(10)?;
    let hlc_counter: i64 = row.get(11)?;
    let hlc_device_id: String = row.get(12)?;
    let deleted: i64 = row.get(13)?;

    let parsed = (|| -> Result<Snippet, StorageError> {
        let id = Uuid::parse_str(&id_str)
            .map_err(|e| StorageError::CorruptData(format!("invalid snippet UUID: {e}")))?;
        let boundary: TriggerBoundary = serde_json::from_str(&boundary_json)?;
        let case_mode: CaseMode = serde_json::from_str(&case_mode_json)?;
        let tags: Vec<String> = serde_json::from_str(&tags_json)?;
        let app_exclusions: Vec<String> = serde_json::from_str(&app_exclusions_json)?;
        let platform_exclusions: Vec<PlatformKind> =
            serde_json::from_str(&platform_exclusions_json)?;
        Ok(Snippet {
            id,
            trigger,
            replacement,
            boundary,
            case_mode,
            folder,
            tags,
            app_exclusions,
            platform_exclusions,
            enabled: enabled != 0,
            updated_at: HlcTimestamp::new(
                u64::try_from(hlc_wall_ms).unwrap_or(0),
                u32::try_from(hlc_counter).unwrap_or(0),
                hlc_device_id,
            ),
            deleted: deleted != 0,
        })
    })();

    Ok(parsed)
}
