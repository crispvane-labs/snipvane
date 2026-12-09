use std::cmp::Ordering;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// Hybrid Logical Clock (HLC) timestamp providing deterministic total ordering across
/// offline devices during Google Drive delta merges.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HlcTimestamp {
    pub wall_ms: u64,
    pub counter: u32,
    pub device_id: String,
}

impl HlcTimestamp {
    /// Creates a new HLC timestamp for a device.
    pub fn new(wall_ms: u64, counter: u32, device_id: impl Into<String>) -> Self {
        Self {
            wall_ms,
            counter,
            device_id: device_id.into(),
        }
    }

    /// Advances the local clock monotonically on a local mutation.
    pub fn tick(&self, now_ms: u64) -> Self {
        if now_ms > self.wall_ms {
            Self {
                wall_ms: now_ms,
                counter: 0,
                device_id: self.device_id.clone(),
            }
        } else {
            Self {
                wall_ms: self.wall_ms,
                counter: self.counter.saturating_add(1),
                device_id: self.device_id.clone(),
            }
        }
    }

    /// Updates the local clock after observing a remote HLC timestamp.
    pub fn observe(&self, remote: &Self, now_ms: u64) -> Self {
        let max_wall = self.wall_ms.max(remote.wall_ms).max(now_ms);
        let counter = if max_wall == self.wall_ms && max_wall == remote.wall_ms {
            self.counter.max(remote.counter).saturating_add(1)
        } else if max_wall == self.wall_ms {
            self.counter.saturating_add(1)
        } else if max_wall == remote.wall_ms {
            remote.counter.saturating_add(1)
        } else {
            0
        };

        Self {
            wall_ms: max_wall,
            counter,
            device_id: self.device_id.clone(),
        }
    }
}

impl Ord for HlcTimestamp {
    fn cmp(&self, other: &Self) -> Ordering {
        self.wall_ms
            .cmp(&other.wall_ms)
            .then_with(|| self.counter.cmp(&other.counter))
            .then_with(|| self.device_id.cmp(&other.device_id))
    }
}

impl PartialOrd for HlcTimestamp {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

/// Controls when a typed trigger keyword fires an expansion.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum TriggerBoundary {
    /// Fires as soon as the trigger's final character is typed.
    Immediate,
    /// Fires when preceded by a word boundary (start of buffer or whitespace/punctuation)
    /// and followed immediately by a configured delimiter character.
    #[default]
    WordBoundary,
    /// Fires immediately when preceded by start-of-buffer or whitespace only
    /// (not punctuation), without requiring a trailing delimiter.
    Delimiter,
}

/// Controls how trigger matching and replacement casing behave.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum CaseMode {
    /// Trigger must match character-for-character; replacement is inserted verbatim.
    Exact,
    /// Trigger matches case-insensitively; replacement is inserted verbatim.
    #[default]
    CaseInsensitive,
    /// Trigger matches case-insensitively and adapts replacement casing (`lower`, `Title`, `UPPER`).
    PropagateCase,
}

/// Supported target operating systems and runtimes across the text replacement suite.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
pub enum PlatformKind {
    Android,
    IPadOs,
    MacOs,
    IOs,
    Windows,
    Linux,
    ChromeOs,
    GoogleBook,
    HarmonyOs,
    VisionOs,
    AndroidXr,
    WebExtension,
    WebPwa,
    Bsd,
    #[default]
    Unknown,
}

impl PlatformKind {
    /// Parses a platform string identifier case-insensitively.
    pub fn from_str_lossy(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "android" | "grapheneos" | "lineageos" | "e_os" | "/e/os" | "fireos" | "dex" => {
                Self::Android
            }
            "ipados" => Self::IPadOs,
            "macos" | "darwin" => Self::MacOs,
            "ios" => Self::IOs,
            "windows" | "win32" => Self::Windows,
            "linux" | "steamos" | "bazzite" => Self::Linux,
            "chromeos" | "chrome_os" => Self::ChromeOs,
            "googlebook" | "google_book" | "aluminium" | "aluminiumos" => Self::GoogleBook,
            "harmonyos" | "harmony_os" | "harmony" | "ohos" => Self::HarmonyOs,
            "visionos" | "vision_os" => Self::VisionOs,
            "androidxr" | "android_xr" => Self::AndroidXr,
            "webextension" | "web_extension" | "browser" | "firefox" | "edge" | "safari-ext" => {
                Self::WebExtension
            }
            "webpwa" | "web_pwa" | "pwa" | "web" => Self::WebPwa,
            "bsd" | "freebsd" | "openbsd" => Self::Bsd,
            _ => Self::Unknown,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Android => "android",
            Self::IPadOs => "ipados",
            Self::MacOs => "macos",
            Self::IOs => "ios",
            Self::Windows => "windows",
            Self::Linux => "linux",
            Self::ChromeOs => "chromeos",
            Self::GoogleBook => "googlebook",
            Self::HarmonyOs => "harmonyos",
            Self::VisionOs => "visionos",
            Self::AndroidXr => "androidxr",
            Self::WebExtension => "webextension",
            Self::WebPwa => "webpwa",
            Self::Bsd => "bsd",
            Self::Unknown => "unknown",
        }
    }
}

/// Canonical synced text replacement snippet.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Snippet {
    pub id: Uuid,
    pub trigger: String,
    pub replacement: String,
    pub boundary: TriggerBoundary,
    pub case_mode: CaseMode,
    pub folder: String,
    pub tags: Vec<String>,
    pub app_exclusions: Vec<String>,
    #[serde(default)]
    pub platform_exclusions: Vec<PlatformKind>,
    pub enabled: bool,
    pub updated_at: HlcTimestamp,
    pub deleted: bool,
}

impl Snippet {
    /// Constructs a new enabled snippet stamped with `updated_at`.
    pub fn new(
        trigger: impl Into<String>,
        replacement: impl Into<String>,
        updated_at: HlcTimestamp,
    ) -> Self {
        Self {
            id: Uuid::new_v4(),
            trigger: trigger.into(),
            replacement: replacement.into(),
            boundary: TriggerBoundary::default(),
            case_mode: CaseMode::default(),
            folder: String::new(),
            tags: Vec::new(),
            app_exclusions: Vec::new(),
            platform_exclusions: Vec::new(),
            enabled: true,
            updated_at,
            deleted: false,
        }
    }
}

/// Account and device metadata synced inside `account_prefs.enc`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountSyncMeta {
    /// SHA-256 hex digest of the Google OpenID `sub` identifier (no raw email/PII stored in manifest).
    pub account_sub_hash: Option<String>,
    pub device_id: String,
    pub device_label: String,
    #[serde(default)]
    pub platform: PlatformKind,
    pub schema_version: u32,
    pub e2ee_enabled: bool,
    pub updated_at: HlcTimestamp,
}

impl AccountSyncMeta {
    pub fn new_local(device_id: impl Into<String>, device_label: impl Into<String>) -> Self {
        Self::new_for_platform(device_id, device_label, PlatformKind::Unknown)
    }

    pub fn new_for_platform(
        device_id: impl Into<String>,
        device_label: impl Into<String>,
        platform: PlatformKind,
    ) -> Self {
        let dev = device_id.into();
        Self {
            account_sub_hash: None,
            device_id: dev.clone(),
            device_label: device_label.into(),
            platform,
            schema_version: 1,
            e2ee_enabled: true,
            updated_at: HlcTimestamp::new(0, 0, dev),
        }
    }
}

/// User preferences synced across devices inside `account_prefs.enc`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UserPreferences {
    pub default_boundary: TriggerBoundary,
    pub default_case_mode: CaseMode,
    pub undo_on_backspace: bool,
    pub clipboard_restore_delay_ms: u32,
    pub global_app_exclusions: Vec<String>,
    pub delimiter_chars: String,
    pub sync_interval_minutes: u32,
    pub updated_at: HlcTimestamp,
}

impl Default for UserPreferences {
    fn default() -> Self {
        Self {
            default_boundary: TriggerBoundary::WordBoundary,
            default_case_mode: CaseMode::CaseInsensitive,
            undo_on_backspace: true,
            clipboard_restore_delay_ms: 150,
            global_app_exclusions: Vec::new(),
            delimiter_chars: " \t\n.,;:!?()[]{}\"'/".to_string(),
            sync_interval_minutes: 15,
            updated_at: HlcTimestamp::new(0, 0, "local"),
        }
    }
}

/// Local-only audit entry preserving superseded edits when two offline devices
/// modify the same snippet concurrently.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConflictRecord {
    pub snippet_id: Uuid,
    pub trigger: String,
    pub winning_replacement: String,
    pub superseded_replacement: String,
    pub winning_hlc: HlcTimestamp,
    pub superseded_hlc: HlcTimestamp,
    pub detected_at_ms: u64,
}
