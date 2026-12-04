use serde::{Deserialize, Serialize};
use text_expander_engine::{AccountSyncMeta, Snippet, UserPreferences};

use crate::crypto::KdfParams;

/// Google Drive non-sensitive Application Data Folder OAuth scope.
/// Never widen this to restricted scopes such as `auth/drive` or `auth/drive.readonly`.
pub const DRIVE_APPDATA_SCOPE: &str = "https://www.googleapis.com/auth/drive.appdata";

/// Minimal OpenID identity scope paired with `DRIVE_APPDATA_SCOPE`.
pub const OPENID_SCOPE: &str = "openid";

/// Unencrypted sync header file stored in `appDataFolder`.
pub const MANIFEST_FILE_NAME: &str = "manifest.json";

/// Encrypted user account state & preferences file stored in `appDataFolder`.
pub const ACCOUNT_PREFS_FILE_NAME: &str = "account_prefs.enc";

/// Compact after more than 50 immutable delta files accumulate in `appDataFolder`.
pub const COMPACTION_DELTA_THRESHOLD: usize = 50;

/// Sync header stored in `appDataFolder/manifest.json`. Contains no plaintext snippets or raw PII.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DriveManifest {
    pub schema_version: u32,
    pub account_sub_hash: String,
    pub active_snapshot_id: Option<String>,
    pub sync_epoch: u64,
    pub e2ee_enabled: bool,
    pub kdf_params: Option<KdfParams>,
    pub updated_at_ms: u64,
}

/// Payload stored inside `account_prefs.enc`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountPrefsPayload {
    pub account: AccountSyncMeta,
    pub preferences: UserPreferences,
}

/// Immutable per-device batch uploaded as `delta_<device_id>_<wall_ms>_<counter>.enc`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeltaBatch {
    pub device_id: String,
    pub created_at_ms: u64,
    pub snippets: Vec<Snippet>,
    pub account_prefs: Option<AccountPrefsPayload>,
}

/// Compacted full vault stored as `snapshot_<epoch>.enc`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SnapshotPayload {
    pub sync_epoch: u64,
    pub created_at_ms: u64,
    pub snippets: Vec<Snippet>,
    pub account_prefs: Option<AccountPrefsPayload>,
}

/// Summary metrics returned after a completed sync pass.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SyncReport {
    pub pushed_deltas: usize,
    pub pulled_deltas: usize,
    pub merged_snippets: usize,
    pub conflicts_recorded: usize,
    pub compacted: bool,
    pub sync_epoch: u64,
}
