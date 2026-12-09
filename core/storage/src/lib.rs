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
    use text_expander_engine::{CaseMode, HlcTimestamp, PlatformKind, Snippet, TriggerBoundary};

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

    /// The Swift code has a test with the same bytes, because each side reads what the other one wrote.
    #[test]
    fn compact_index_has_the_format_that_the_apple_apps_use() {
        let id = 0x0011_2233_4455_6677_8899_aabb_ccdd_eeff_u128;
        let mut snippet = Snippet::new(";é👋🏽", "a\n$|", HlcTimestamp::new(1, 0, "dev-1"));
        snippet.id = uuid::Uuid::from_u128(id);
        snippet.boundary = TriggerBoundary::Delimiter;
        snippet.case_mode = CaseMode::PropagateCase;
        snippet.app_exclusions = vec!["com.example.app".to_string()];

        let mut expected = b"TXPX\x01\0\x01\0\0\0".to_vec();
        expected.extend(id.to_be_bytes());
        expected.extend([2, 2]);
        expected.extend(b"\x0b\0\0\0;\xc3\xa9\xf0\x9f\x91\x8b\xf0\x9f\x8f\xbd");
        expected.extend(b"\x04\0\0\0a\n$|");
        expected.extend(b"\x01\0\0\0\x0f\0\0\0com.example.app");
        assert_eq!(
            CompactIndex::encode(std::slice::from_ref(&snippet)).unwrap(),
            expected
        );

        let decoded = CompactIndex::decode(&expected).unwrap();
        assert_eq!(decoded.entries().len(), 1);
        assert_eq!(decoded.entries()[0].id, snippet.id);
        assert_eq!(decoded.entries()[0].trigger, snippet.trigger);
        assert_eq!(decoded.entries()[0].replacement, snippet.replacement);
        assert_eq!(decoded.entries()[0].boundary, snippet.boundary);
        assert_eq!(decoded.entries()[0].case_mode, snippet.case_mode);
        assert_eq!(decoded.entries()[0].app_exclusions, snippet.app_exclusions);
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
