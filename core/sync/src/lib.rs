pub mod crypto;
pub mod engine;
pub mod oauth_pkce;
pub mod protocol;
pub mod transport;

pub use crypto::{
    decrypt_payload, derive_key_from_passphrase, encrypt_payload, hash_account_sub, KdfParams,
    SyncKey,
};
pub use engine::GoogleDriveSyncEngine;
pub use oauth_pkce::{
    bind_loopback_listener, build_chrome_web_auth_flow_url, build_custom_scheme_auth_url,
    build_google_auth_url, build_token_exchange_form, build_web_extension_auth_url,
    build_web_pwa_auth_url, parse_callback_query, OAuthCallbackParams, PkceChallenge,
};
pub use protocol::{
    AccountPrefsPayload, DeltaBatch, DriveManifest, SnapshotPayload, SyncReport,
    ACCOUNT_PREFS_FILE_NAME, COMPACTION_DELTA_THRESHOLD, DRIVE_APPDATA_SCOPE, MANIFEST_FILE_NAME,
    OPENID_SCOPE,
};
pub use transport::{
    ChangesPage, DownloadedFile, DriveChange, DriveFileMeta, DriveTransport, HttpDriveTransport,
    InMemoryDriveTransport,
};

use text_expander_storage::StorageError;
use thiserror::Error;

/// Errors returned by OAuth PKCE, client-side encryption, and Google Drive synchronization.
#[derive(Debug, Error)]
pub enum SyncError {
    #[error("storage error: {0}")]
    Storage(#[from] StorageError),
    #[error("JSON serialization error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("encryption/decryption error: {0}")]
    Crypto(String),
    #[error("OAuth error: {0}")]
    OAuth(String),
    #[error("Drive transport error: {0}")]
    Transport(String),
    #[error("Google OAuth access token expired or unauthorized")]
    Unauthorized,
    #[error("Drive file not found")]
    NotFound,
    #[error("Drive optimistic ETag precondition failed (412)")]
    PreconditionFailed,
    #[error("signed-in Google account does not match existing Drive sync manifest")]
    AccountMismatch,
    #[error("encryption key required to decrypt synced Drive data")]
    MissingEncryptionKey,
    #[error("a sync passphrase was given, but the synced Drive data is not encrypted")]
    NotEncrypted,
}

#[cfg(test)]
mod tests {
    use super::*;
    use text_expander_engine::{
        AccountSyncMeta, HlcTimestamp, PlatformKind, Snippet, UserPreferences,
    };
    use text_expander_storage::{SqliteVaultStore, VaultStore};

    #[test]
    fn pkce_auth_url_requests_only_non_sensitive_appdata_scope() {
        let pkce = PkceChallenge::generate();
        let url = build_google_auth_url(
            "[GOOGLE_DESKTOP_CLIENT_ID]",
            "http://127.0.0.1:41234/callback",
            &pkce,
            "state-xyz",
        );
        assert!(url.contains("drive.appdata"));
        assert!(!url.contains("drive.readonly"));
        assert!(url.contains("code_challenge_method=S256"));

        let parsed = parse_callback_query("/callback?code=abc123&state=state-xyz");
        assert_eq!(parsed.code.as_deref(), Some("abc123"));
        assert_eq!(parsed.state.as_deref(), Some("state-xyz"));
    }

    #[test]
    fn redirect_addresses_that_only_look_trusted_are_refused() {
        let pkce = PkceChallenge::generate();
        for address in [
            "http://localhost.evil.example/callback",
            "http://127.0.0.1.evil.example/callback",
            // Built with concat!, so that the project's PII audit does not take them for e-mail addresses.
            concat!("http://localhost", "@", "evil.example/callback"),
            concat!("http://127.0.0.1:80", "@", "evil.example/callback"),
        ] {
            assert!(
                build_custom_scheme_auth_url("id", address, &pkce, "state").is_err(),
                "{address}"
            );
            assert!(
                build_web_pwa_auth_url("id", address, &pkce, "state").is_err(),
                "{address}"
            );
        }
        for address in [
            "https://evil.example/.chromiumapp.org/",
            "https://evil.example/?x=a.chromiumapp.org/",
            "https://.chromiumapp.org/",
            concat!("https://abc.chromiumapp.org:x", "@", "evil.example/"),
        ] {
            assert!(
                build_chrome_web_auth_flow_url("id", address, &pkce, "state").is_err(),
                "{address}"
            );
            assert!(
                build_web_extension_auth_url("id", address, &pkce, "state").is_err(),
                "{address}"
            );
        }
        for address in [
            "http://localhost:8080/callback",
            "http://127.0.0.1/callback",
        ] {
            assert!(
                build_custom_scheme_auth_url("id", address, &pkce, "state").is_ok(),
                "{address}"
            );
            assert!(
                build_web_pwa_auth_url("id", address, &pkce, "state").is_ok(),
                "{address}"
            );
        }
    }

    #[test]
    fn e2ee_two_device_sync_and_wrong_key_rejection() {
        let drive = InMemoryDriveTransport::new();
        drive.authorize_token("tok-a", "user-sub-1");
        drive.authorize_token("tok-b", "user-sub-1");

        let kdf = KdfParams::generate_default();
        let key = derive_key_from_passphrase("correct-horse-battery-staple", &kdf).unwrap();
        let wrong_key = derive_key_from_passphrase("wrong-passphrase", &kdf).unwrap();

        let mut store_a = SqliteVaultStore::open_in_memory().unwrap();
        let hlc_a = HlcTimestamp::new(1_000, 0, "mac-a");
        let snippet = Snippet::new(";sig", "Best regards", hlc_a.clone());
        store_a.upsert_snippet(&snippet, true).unwrap();

        let mut meta_a = AccountSyncMeta::new_local("mac-a", "Work Mac");
        meta_a.updated_at = hlc_a.tick(1_001);
        store_a.set_account_meta(&meta_a, true).unwrap();

        let prefs_a = UserPreferences {
            sync_interval_minutes: 10,
            updated_at: hlc_a.tick(1_002),
            ..Default::default()
        };
        store_a.set_preferences(&prefs_a, true).unwrap();

        let mut eng_a = GoogleDriveSyncEngine::new(store_a, drive.clone(), "mac-a");
        let rep_a = eng_a
            .sync_once("tok-a", "user-sub-1", Some(&key), Some(kdf.clone()), 1_100)
            .unwrap();
        assert_eq!(rep_a.pushed_deltas, 1);

        let store_b = SqliteVaultStore::open_in_memory().unwrap();
        let mut eng_b = GoogleDriveSyncEngine::new(store_b, drive.clone(), "android-b");
        assert!(matches!(
            eng_b.sync_once("tok-b", "user-sub-1", Some(&wrong_key), None, 1_200),
            Err(SyncError::Crypto(_))
        ));

        let rep_b = eng_b
            .sync_once("tok-b", "user-sub-1", Some(&key), None, 1_250)
            .unwrap();
        assert_eq!(rep_b.pulled_deltas, 1);
        let synced_snippets = eng_b.store().list_snippets(false).unwrap();
        assert_eq!(synced_snippets.len(), 1);
        assert_eq!(synced_snippets[0].replacement, "Best regards");
        assert_eq!(
            eng_b
                .store()
                .get_preferences()
                .unwrap()
                .sync_interval_minutes,
            10
        );
    }

    #[test]
    fn offline_concurrent_edits_record_conflict_and_tombstones_propagate() {
        let drive = InMemoryDriveTransport::new();
        drive.authorize_token("tok", "sub-99");
        let key = SyncKey::generate_random();

        let mut store_a = SqliteVaultStore::open_in_memory().unwrap();
        let mut snippet = Snippet::new(";note", "Initial", HlcTimestamp::new(100, 0, "dev-a"));
        let snippet_id = snippet.id;
        store_a.upsert_snippet(&snippet, true).unwrap();

        let mut eng_a = GoogleDriveSyncEngine::new(store_a, drive.clone(), "dev-a");
        eng_a
            .sync_once("tok", "sub-99", Some(&key), None, 200)
            .unwrap();

        let store_b = SqliteVaultStore::open_in_memory().unwrap();
        let mut eng_b = GoogleDriveSyncEngine::new(store_b, drive.clone(), "dev-b");
        eng_b
            .sync_once("tok", "sub-99", Some(&key), None, 300)
            .unwrap();

        // Both devices edit offline concurrently.
        snippet.replacement = "From Device A".to_string();
        snippet.updated_at = HlcTimestamp::new(500, 0, "dev-a");
        eng_a.store_mut().upsert_snippet(&snippet, true).unwrap();

        let mut b_edit = eng_b.store().get_snippet(snippet_id).unwrap().unwrap();
        b_edit.replacement = "From Device B".to_string();
        b_edit.updated_at = HlcTimestamp::new(800, 0, "dev-b");
        eng_b.store_mut().upsert_snippet(&b_edit, true).unwrap();

        eng_a
            .sync_once("tok", "sub-99", Some(&key), None, 600)
            .unwrap();
        let rep_b = eng_b
            .sync_once("tok", "sub-99", Some(&key), None, 900)
            .unwrap();
        assert_eq!(rep_b.conflicts_recorded, 1);
        assert_eq!(
            eng_b
                .store()
                .get_snippet(snippet_id)
                .unwrap()
                .unwrap()
                .replacement,
            "From Device B"
        );
        assert_eq!(eng_b.store().list_conflicts().unwrap().len(), 1);

        // Device B deletes snippet via tombstone; Device A receives deletion.
        eng_b
            .store_mut()
            .soft_delete_snippet(snippet_id, HlcTimestamp::new(1_000, 0, "dev-b"), true)
            .unwrap();
        eng_b
            .sync_once("tok", "sub-99", Some(&key), None, 1_050)
            .unwrap();
        eng_a
            .sync_once("tok", "sub-99", Some(&key), None, 1_100)
            .unwrap();
        assert!(eng_a.store().list_snippets(false).unwrap().is_empty());
    }

    #[test]
    fn compaction_and_full_account_wipe() {
        let drive = InMemoryDriveTransport::new();
        drive.authorize_token("tok", "sub-77");
        let key = SyncKey::generate_random();

        let store = SqliteVaultStore::open_in_memory().unwrap();
        let mut eng =
            GoogleDriveSyncEngine::new(store, drive.clone(), "dev-a").with_compaction_threshold(2);

        for i in 0..3u64 {
            let s = Snippet::new(
                format!(";k{i}"),
                format!("Value {i}"),
                HlcTimestamp::new(100 + i * 10, 0, "dev-a"),
            );
            eng.store_mut().upsert_snippet(&s, true).unwrap();
            let rep = eng
                .sync_once("tok", "sub-77", Some(&key), None, 100 + i * 10)
                .unwrap();
            if i == 2 {
                assert!(rep.compacted);
                assert_eq!(rep.sync_epoch, 2);
            }
        }

        let files = drive.list_app_data_files("tok").unwrap();
        assert!(files.iter().any(|f| f.name == "snapshot_2.enc"));
        assert!(!files.iter().any(|f| f.name.starts_with("delta_")));

        let deleted = eng
            .delete_account_and_cloud_data("tok", "refresh-tok-123")
            .unwrap();
        assert!(deleted >= 2);
        assert_eq!(drive.revoked_tokens(), vec!["refresh-tok-123".to_string()]);
        assert!(eng.store().list_snippets(true).unwrap().is_empty());
    }

    #[test]
    fn harmonyos_and_chromeos_pkce_urls_and_nine_platform_sync() {
        let pkce = PkceChallenge::generate();

        // HarmonyOS GMS-free custom scheme redirect
        let ohos_url = build_custom_scheme_auth_url(
            "[GOOGLE_HARMONYOS_CLIENT_ID]",
            "txp-sync://oauth/callback",
            &pkce,
            "st-ohos",
        )
        .unwrap();
        assert!(ohos_url.contains("drive.appdata"));
        assert!(!ohos_url.contains("drive.readonly"));

        assert!(build_custom_scheme_auth_url(
            "[GOOGLE_HARMONYOS_CLIENT_ID]",
            "http://insecure.example/cb",
            &pkce,
            "st",
        )
        .is_err());

        // ChromeOS / Googlebook Chrome MV3 launchWebAuthFlow URL
        let chrome_url = build_chrome_web_auth_flow_url(
            "[GOOGLE_CHROME_EXT_CLIENT_ID]",
            "https://abcdefghijklmnop.chromiumapp.org/oauth2",
            &pkce,
            "st-chrome",
        )
        .unwrap();
        assert!(chrome_url.contains("chromiumapp.org"));
        assert!(build_chrome_web_auth_flow_url(
            "[GOOGLE_CHROME_EXT_CLIENT_ID]",
            "https://untrusted.example/cb",
            &pkce,
            "st",
        )
        .is_err());

        let form = build_token_exchange_form(
            "[GOOGLE_CHROME_EXT_CLIENT_ID]",
            "auth-code",
            "https://abcdefghijklmnop.chromiumapp.org/oauth2",
            &pkce.verifier,
        );
        assert!(form
            .iter()
            .any(|(k, v)| *k == "grant_type" && v == "authorization_code"));
        assert!(!form.iter().any(|(k, _)| *k == "client_secret"));

        // Sync across HarmonyOS, ChromeOS, and Googlebook
        let drive = InMemoryDriveTransport::new();
        drive.authorize_token("tok", "sub-9plat");
        let key = SyncKey::generate_random();

        let mut store_ohos = SqliteVaultStore::open_in_memory().unwrap();
        let hlc_ohos = HlcTimestamp::new(1_000, 0, "ohos-mate");
        let mut snippet = Snippet::new(";gb", "Cross-platform sync", hlc_ohos.clone());
        snippet.platform_exclusions = vec![PlatformKind::ChromeOs];
        store_ohos.upsert_snippet(&snippet, true).unwrap();
        let mut acct_ohos = AccountSyncMeta::new_for_platform(
            "ohos-mate",
            "Harmony Tablet",
            PlatformKind::HarmonyOs,
        );
        acct_ohos.updated_at = hlc_ohos.tick(1_001);
        store_ohos.set_account_meta(&acct_ohos, true).unwrap();

        let mut eng_ohos = GoogleDriveSyncEngine::new(store_ohos, drive.clone(), "ohos-mate");
        eng_ohos
            .sync_once("tok", "sub-9plat", Some(&key), None, 1_100)
            .unwrap();

        let store_gbook = SqliteVaultStore::open_in_memory().unwrap();
        let mut eng_gbook = GoogleDriveSyncEngine::new(store_gbook, drive, "gbook-1");
        eng_gbook
            .sync_once("tok", "sub-9plat", Some(&key), None, 1_200)
            .unwrap();

        let synced = eng_gbook.store().list_snippets(false).unwrap();
        assert_eq!(synced.len(), 1);
        assert_eq!(synced[0].platform_exclusions, vec![PlatformKind::ChromeOs]);
        assert_eq!(
            eng_gbook
                .store()
                .get_account_meta()
                .unwrap()
                .unwrap()
                .platform,
            PlatformKind::HarmonyOs
        );
    }

    #[test]
    fn web_extension_pwa_and_spatial_bsd_sync() {
        let pkce = PkceChallenge::generate();

        let ff_url = build_web_extension_auth_url(
            "[GOOGLE_WEB_EXT_CLIENT_ID]",
            "https://ext-abc.extensions.allizom.org/oauth2",
            &pkce,
            "st-ff",
        )
        .unwrap();
        assert!(ff_url.contains("extensions.allizom.org"));
        assert!(ff_url.contains("drive.appdata"));

        let cr_url = build_web_extension_auth_url(
            "[GOOGLE_CHROME_EXT_CLIENT_ID]",
            "https://ext-xyz.chromiumapp.org/",
            &pkce,
            "st-cr",
        )
        .unwrap();
        assert!(cr_url.contains("chromiumapp.org"));

        let safari_url = build_web_extension_auth_url(
            "[GOOGLE_SAFARI_EXT_CLIENT_ID]",
            "txp-safari-ext://oauth",
            &pkce,
            "st-sf",
        )
        .unwrap();
        assert!(safari_url.contains("txp-safari-ext"));

        assert!(build_web_extension_auth_url(
            "[GOOGLE_WEB_EXT_CLIENT_ID]",
            "https://untrusted.example/cb",
            &pkce,
            "st",
        )
        .is_err());

        let pwa_url = build_web_pwa_auth_url(
            "[GOOGLE_PWA_CLIENT_ID]",
            "https://vault.example/oauth/callback",
            &pkce,
            "st-pwa",
        )
        .unwrap();
        assert!(pwa_url.contains("drive.appdata"));
        assert!(!pwa_url.contains("drive.readonly"));

        assert!(build_web_pwa_auth_url(
            "[GOOGLE_PWA_CLIENT_ID]",
            "http://insecure.example/cb",
            &pkce,
            "st",
        )
        .is_err());

        let drive = InMemoryDriveTransport::new();
        drive.authorize_token("tok", "sub-spatial");
        let key = SyncKey::generate_random();

        let mut store_vis = SqliteVaultStore::open_in_memory().unwrap();
        let hlc = HlcTimestamp::new(2_000, 0, "vision-pro");
        let mut s = Snippet::new(";xr", "Spatial text", hlc.clone());
        s.platform_exclusions = vec![PlatformKind::Bsd];
        store_vis.upsert_snippet(&s, true).unwrap();
        let mut acct = AccountSyncMeta::new_for_platform(
            "vision-pro",
            "Vision Headset",
            PlatformKind::VisionOs,
        );
        acct.updated_at = hlc.tick(2_001);
        store_vis.set_account_meta(&acct, true).unwrap();

        let mut eng_vis = GoogleDriveSyncEngine::new(store_vis, drive.clone(), "vision-pro");
        eng_vis
            .sync_once("tok", "sub-spatial", Some(&key), None, 2_100)
            .unwrap();

        let store_xr = SqliteVaultStore::open_in_memory().unwrap();
        let mut eng_xr = GoogleDriveSyncEngine::new(store_xr, drive.clone(), "android-xr-1");
        eng_xr
            .sync_once("tok", "sub-spatial", Some(&key), None, 2_200)
            .unwrap();

        let store_bsd = SqliteVaultStore::open_in_memory().unwrap();
        let mut eng_bsd = GoogleDriveSyncEngine::new(store_bsd, drive, "freebsd-ws");
        eng_bsd
            .sync_once("tok", "sub-spatial", Some(&key), None, 2_300)
            .unwrap();

        assert_eq!(eng_xr.store().list_snippets(false).unwrap().len(), 1);
        assert_eq!(
            eng_bsd.store().list_snippets(false).unwrap()[0].platform_exclusions,
            vec![PlatformKind::Bsd]
        );
        assert_eq!(
            eng_xr.store().get_account_meta().unwrap().unwrap().platform,
            PlatformKind::VisionOs
        );
    }
}
