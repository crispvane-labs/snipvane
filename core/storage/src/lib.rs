pub mod compact_index;
#[cfg(feature = "sqlite")]
pub mod schema;
pub mod vault;

pub use compact_index::{CompactEntry, CompactIndex, COMPACT_MAGIC, COMPACT_VERSION};
#[cfg(feature = "sqlite")]
pub use vault::SqliteVaultStore;
pub use vault::{OutboxEntry, PendingOutboxRow, VaultStore};

use thiserror::Error;

/// Errors returned by local vault persistence and compact index serialization.
#[derive(Debug, Error)]
pub enum StorageError {
    #[cfg(feature = "sqlite")]
    #[error("SQLite error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("JSON serialization error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("corrupt stored data: {0}")]
    CorruptData(String),
    #[error("invalid compact index: {0}")]
    InvalidCompactIndex(String),
}

#[cfg(test)]
mod tests {
    use super::*;
    use text_expander_engine::{HlcTimestamp, PlatformKind, Snippet};

    #[cfg(feature = "sqlite")]
    #[test]
    fn sqlite_vault_crud_tombstone_outbox_and_wipe() {
        use text_expander_engine::{AccountSyncMeta, UserPreferences};

        let mut store = SqliteVaultStore::open_in_memory().unwrap();
        let hlc = HlcTimestamp::new(1_000, 0, "dev-1");
        let mut snippet = Snippet::new(";addr", "123 Example Street", hlc.clone());
        snippet.platform_exclusions = vec![PlatformKind::HarmonyOs];
        let id = snippet.id;

        store.upsert_snippet(&snippet, true).unwrap();
        let fetched = store.get_snippet(id).unwrap().unwrap();
        assert_eq!(fetched.platform_exclusions, vec![PlatformKind::HarmonyOs]);
        assert_eq!(store.list_snippets(false).unwrap().len(), 1);
        assert_eq!(store.list_outbox().unwrap().len(), 1);

        let deleted_hlc = hlc.tick(2_000);
        assert!(store.soft_delete_snippet(id, deleted_hlc, true).unwrap());
        assert_eq!(store.list_snippets(false).unwrap().len(), 0);
        assert_eq!(store.list_snippets(true).unwrap().len(), 1);
        assert_eq!(store.list_outbox().unwrap().len(), 2);

        let meta = AccountSyncMeta::new_for_platform("dev-1", "Book", PlatformKind::GoogleBook);
        store.set_account_meta(&meta, true).unwrap();
        assert_eq!(store.get_account_meta().unwrap(), Some(meta));

        let prefs = UserPreferences {
            sync_interval_minutes: 30,
            ..Default::default()
        };
        store.set_preferences(&prefs, true).unwrap();
        assert_eq!(store.get_preferences().unwrap().sync_interval_minutes, 30);

        store.wipe_all_local_data().unwrap();
        assert!(store.list_snippets(true).unwrap().is_empty());
        assert!(store.list_outbox().unwrap().is_empty());
        assert!(store.get_account_meta().unwrap().is_none());
    }

    #[test]
    fn compact_index_round_trip_excludes_deleted_disabled_and_platform() {
        let hlc = HlcTimestamp::new(500, 0, "dev-1");
        let active = Snippet::new(";hi", "Hello!", hlc.clone());
        let mut disabled = Snippet::new(";off", "Disabled", hlc.clone());
        disabled.enabled = false;
        let mut deleted = Snippet::new(";del", "Deleted", hlc.clone());
        deleted.deleted = true;
        let mut chrome_excluded = Snippet::new(";cb", "Not on ChromeOS", hlc);
        chrome_excluded.platform_exclusions = vec![PlatformKind::ChromeOs];

        let all = vec![active, disabled, deleted, chrome_excluded];
        let encoded = CompactIndex::encode(&all).unwrap();
        let decoded = CompactIndex::decode(&encoded).unwrap();
        assert_eq!(decoded.entries().len(), 2);
        assert_eq!(decoded.find_trigger(";HI").unwrap().replacement, "Hello!");
        assert!(decoded.find_trigger(";off").is_none());
        assert!(decoded.find_trigger(";del").is_none());

        let chrome_blob = CompactIndex::encode_for_platform(&all, PlatformKind::ChromeOs).unwrap();
        let chrome_idx = CompactIndex::decode(&chrome_blob).unwrap();
        assert_eq!(chrome_idx.entries().len(), 1);
        assert!(chrome_idx.find_trigger(";cb").is_none());

        let harmony_blob =
            CompactIndex::encode_for_platform(&all, PlatformKind::HarmonyOs).unwrap();
        let harmony_idx = CompactIndex::decode(&harmony_blob).unwrap();
        assert_eq!(harmony_idx.entries().len(), 2);
        assert!(harmony_idx.find_trigger(";cb").is_some());
    }
}
