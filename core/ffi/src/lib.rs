pub mod c_abi;

use std::sync::{Arc, Mutex};

use text_expander_engine::{
    AccountSyncMeta, CaseMode, EngineError, HlcTimestamp, MacroContext, PlatformKind, Snippet,
    TriggerBoundary, TriggerEngine, UserPreferences,
};
use text_expander_storage::{CompactIndex, SqliteVaultStore, StorageError, VaultStore};
use text_expander_sync::{GoogleDriveSyncEngine, HttpDriveTransport, SyncError};
use thiserror::Error;
use uuid::Uuid;

uniffi::setup_scaffolding!();

#[derive(Debug, Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum FfiError {
    #[error("engine error: {0}")]
    Engine(#[from] EngineError),
    #[error("storage error: {0}")]
    Storage(#[from] StorageError),
    #[error("sync error: {0}")]
    Sync(#[from] SyncError),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("internal state lock poisoned")]
    LockPoisoned,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPlatformKind {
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
    Unknown,
}

impl From<PlatformKind> for FfiPlatformKind {
    fn from(value: PlatformKind) -> Self {
        match value {
            PlatformKind::Android => Self::Android,
            PlatformKind::IPadOs => Self::IPadOs,
            PlatformKind::MacOs => Self::MacOs,
            PlatformKind::IOs => Self::IOs,
            PlatformKind::Windows => Self::Windows,
            PlatformKind::Linux => Self::Linux,
            PlatformKind::ChromeOs => Self::ChromeOs,
            PlatformKind::GoogleBook => Self::GoogleBook,
            PlatformKind::HarmonyOs => Self::HarmonyOs,
            PlatformKind::VisionOs => Self::VisionOs,
            PlatformKind::AndroidXr => Self::AndroidXr,
            PlatformKind::WebExtension => Self::WebExtension,
            PlatformKind::WebPwa => Self::WebPwa,
            PlatformKind::Bsd => Self::Bsd,
            PlatformKind::Unknown => Self::Unknown,
        }
    }
}

impl From<FfiPlatformKind> for PlatformKind {
    fn from(value: FfiPlatformKind) -> Self {
        match value {
            FfiPlatformKind::Android => Self::Android,
            FfiPlatformKind::IPadOs => Self::IPadOs,
            FfiPlatformKind::MacOs => Self::MacOs,
            FfiPlatformKind::IOs => Self::IOs,
            FfiPlatformKind::Windows => Self::Windows,
            FfiPlatformKind::Linux => Self::Linux,
            FfiPlatformKind::ChromeOs => Self::ChromeOs,
            FfiPlatformKind::GoogleBook => Self::GoogleBook,
            FfiPlatformKind::HarmonyOs => Self::HarmonyOs,
            FfiPlatformKind::VisionOs => Self::VisionOs,
            FfiPlatformKind::AndroidXr => Self::AndroidXr,
            FfiPlatformKind::WebExtension => Self::WebExtension,
            FfiPlatformKind::WebPwa => Self::WebPwa,
            FfiPlatformKind::Bsd => Self::Bsd,
            FfiPlatformKind::Unknown => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiTriggerBoundary {
    Immediate,
    WordBoundary,
    Delimiter,
}

impl From<TriggerBoundary> for FfiTriggerBoundary {
    fn from(value: TriggerBoundary) -> Self {
        match value {
            TriggerBoundary::Immediate => Self::Immediate,
            TriggerBoundary::WordBoundary => Self::WordBoundary,
            TriggerBoundary::Delimiter => Self::Delimiter,
        }
    }
}

impl From<FfiTriggerBoundary> for TriggerBoundary {
    fn from(value: FfiTriggerBoundary) -> Self {
        match value {
            FfiTriggerBoundary::Immediate => Self::Immediate,
            FfiTriggerBoundary::WordBoundary => Self::WordBoundary,
            FfiTriggerBoundary::Delimiter => Self::Delimiter,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCaseMode {
    Exact,
    CaseInsensitive,
    PropagateCase,
}

impl From<CaseMode> for FfiCaseMode {
    fn from(value: CaseMode) -> Self {
        match value {
            CaseMode::Exact => Self::Exact,
            CaseMode::CaseInsensitive => Self::CaseInsensitive,
            CaseMode::PropagateCase => Self::PropagateCase,
        }
    }
}

impl From<FfiCaseMode> for CaseMode {
    fn from(value: FfiCaseMode) -> Self {
        match value {
            FfiCaseMode::Exact => Self::Exact,
            FfiCaseMode::CaseInsensitive => Self::CaseInsensitive,
            FfiCaseMode::PropagateCase => Self::PropagateCase,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSnippet {
    pub id: Option<String>,
    pub trigger: String,
    pub replacement: String,
    pub boundary: FfiTriggerBoundary,
    pub case_mode: FfiCaseMode,
    pub folder: String,
    pub tags: Vec<String>,
    pub app_exclusions: Vec<String>,
    pub platform_exclusions: Vec<FfiPlatformKind>,
    pub enabled: bool,
    pub deleted: bool,
}

#[derive(Debug, Clone, serde::Serialize, uniffi::Record)]
pub struct FfiExpansion {
    pub snippet_id: String,
    pub trigger: String,
    pub delete_graphemes: u32,
    pub insert_text: String,
    pub cursor_back_graphemes: u32,
}

#[derive(Debug, Clone, serde::Serialize, uniffi::Record)]
pub struct FfiUndoAction {
    pub delete_graphemes: u32,
    pub restore_text: String,
}

#[derive(Debug, Clone, serde::Serialize, uniffi::Record)]
pub struct FfiExpandedPreview {
    pub text: String,
    pub cursor_back_graphemes: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPreferences {
    pub default_boundary: FfiTriggerBoundary,
    pub default_case_mode: FfiCaseMode,
    pub undo_on_backspace: bool,
    pub clipboard_restore_delay_ms: u32,
    pub global_app_exclusions: Vec<String>,
    pub delimiter_chars: String,
    pub sync_interval_minutes: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSyncReport {
    pub pushed_deltas: u32,
    pub pulled_deltas: u32,
    pub merged_snippets: u32,
    pub conflicts_recorded: u32,
    pub compacted: bool,
    pub sync_epoch: u64,
}

struct CoreState {
    store: SqliteVaultStore,
    engine: TriggerEngine,
    device_id: String,
    hlc: HlcTimestamp,
}

impl CoreState {
    fn new(store: SqliteVaultStore, device_id: String) -> Result<Self, FfiError> {
        let mut state = Self {
            store,
            engine: TriggerEngine::new(UserPreferences::default()),
            hlc: HlcTimestamp::new(0, 0, device_id.clone()),
            device_id,
        };
        state.reload_engine()?;
        Ok(state)
    }

    fn reload_engine(&mut self) -> Result<(), FfiError> {
        let mut snippets = self.store.list_snippets(true)?;
        let prefs = self.store.get_preferences()?;
        for snippet in &snippets {
            self.continue_clock_after(&snippet.updated_at);
        }
        self.continue_clock_after(&prefs.updated_at);

        snippets.retain(|snippet| !snippet.deleted);
        self.engine.set_preferences(prefs);
        self.engine.load_snippets(snippets);
        Ok(())
    }

    /// Makes the next change newer than `change`, which may come from a device whose clock is ahead. Otherwise an
    /// edit could count as older than the version it changes, and the next sync would undo it.
    fn continue_clock_after(&mut self, change: &HlcTimestamp) {
        if (change.wall_ms, change.counter) > (self.hlc.wall_ms, self.hlc.counter) {
            self.hlc = HlcTimestamp::new(change.wall_ms, change.counter, self.device_id.clone());
        }
    }
}

/// Thread-safe UniFFI facade exposing the shared Rust text replacement engine,
/// SQLite vault, compact index exporter, and Google Drive `appDataFolder` sync.
#[derive(uniffi::Object)]
pub struct TextExpanderCore {
    state: Mutex<CoreState>,
}

#[uniffi::export]
impl TextExpanderCore {
    #[uniffi::constructor]
    pub fn open_vault(db_path: String, device_id: String) -> Result<Arc<Self>, FfiError> {
        let store = SqliteVaultStore::open(&db_path)?;
        Ok(Arc::new(Self {
            state: Mutex::new(CoreState::new(store, device_id)?),
        }))
    }

    #[uniffi::constructor]
    pub fn open_in_memory(device_id: String) -> Result<Arc<Self>, FfiError> {
        let store = SqliteVaultStore::open_in_memory()?;
        Ok(Arc::new(Self {
            state: Mutex::new(CoreState::new(store, device_id)?),
        }))
    }

    pub fn upsert_snippet(&self, snippet: FfiSnippet, now_ms: u64) -> Result<String, FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let id = match snippet.id {
            Some(ref raw) if !raw.is_empty() => Uuid::parse_str(raw)
                .map_err(|e| FfiError::InvalidArgument(format!("invalid snippet UUID: {e}")))?,
            _ => Uuid::new_v4(),
        };
        guard.hlc = guard.hlc.tick(now_ms);
        let model = Snippet {
            id,
            trigger: snippet.trigger,
            replacement: snippet.replacement,
            boundary: snippet.boundary.into(),
            case_mode: snippet.case_mode.into(),
            folder: snippet.folder,
            tags: snippet.tags,
            app_exclusions: snippet.app_exclusions,
            platform_exclusions: snippet
                .platform_exclusions
                .into_iter()
                .map(Into::into)
                .collect(),
            enabled: snippet.enabled,
            updated_at: guard.hlc.clone(),
            deleted: snippet.deleted,
        };
        guard.store.upsert_snippet(&model, true)?;
        guard.reload_engine()?;
        Ok(id.to_string())
    }

    pub fn delete_snippet(&self, snippet_id: String, now_ms: u64) -> Result<bool, FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let id = Uuid::parse_str(&snippet_id)
            .map_err(|e| FfiError::InvalidArgument(format!("invalid snippet UUID: {e}")))?;
        guard.hlc = guard.hlc.tick(now_ms);
        let hlc = guard.hlc.clone();
        let deleted = guard.store.soft_delete_snippet(id, hlc, true)?;
        guard.reload_engine()?;
        Ok(deleted)
    }

    pub fn list_snippets(&self, include_deleted: bool) -> Result<Vec<FfiSnippet>, FfiError> {
        let guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let snippets = guard.store.list_snippets(include_deleted)?;
        Ok(snippets
            .into_iter()
            .map(|s| FfiSnippet {
                id: Some(s.id.to_string()),
                trigger: s.trigger,
                replacement: s.replacement,
                boundary: s.boundary.into(),
                case_mode: s.case_mode.into(),
                folder: s.folder,
                tags: s.tags,
                app_exclusions: s.app_exclusions,
                platform_exclusions: s.platform_exclusions.into_iter().map(Into::into).collect(),
                enabled: s.enabled,
                deleted: s.deleted,
            })
            .collect())
    }

    pub fn get_preferences(&self) -> Result<FfiPreferences, FfiError> {
        let guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let prefs = guard.store.get_preferences()?;
        Ok(FfiPreferences {
            default_boundary: prefs.default_boundary.into(),
            default_case_mode: prefs.default_case_mode.into(),
            undo_on_backspace: prefs.undo_on_backspace,
            clipboard_restore_delay_ms: prefs.clipboard_restore_delay_ms,
            global_app_exclusions: prefs.global_app_exclusions,
            delimiter_chars: prefs.delimiter_chars,
            sync_interval_minutes: prefs.sync_interval_minutes,
        })
    }

    pub fn update_preferences(&self, prefs: FfiPreferences, now_ms: u64) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.hlc = guard.hlc.tick(now_ms);
        let model = UserPreferences {
            default_boundary: prefs.default_boundary.into(),
            default_case_mode: prefs.default_case_mode.into(),
            undo_on_backspace: prefs.undo_on_backspace,
            clipboard_restore_delay_ms: prefs.clipboard_restore_delay_ms,
            global_app_exclusions: prefs.global_app_exclusions,
            delimiter_chars: prefs.delimiter_chars,
            sync_interval_minutes: prefs.sync_interval_minutes,
            updated_at: guard.hlc.clone(),
        };
        // Preferences are uploaded together with the account details, so there have to be some.
        if guard.store.get_account_meta()?.is_none() {
            let account = AccountSyncMeta::new_local(&guard.device_id, &guard.device_id);
            guard.store.set_account_meta(&account, false)?;
        }
        guard.store.set_preferences(&model, true)?;
        guard.reload_engine()?;
        Ok(())
    }

    pub fn export_compact_index_bytes(&self) -> Result<Vec<u8>, FfiError> {
        self.export_compact_index_for_platform(FfiPlatformKind::Unknown)
    }

    pub fn export_compact_index_for_platform(
        &self,
        platform: FfiPlatformKind,
    ) -> Result<Vec<u8>, FfiError> {
        let guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let snippets = guard.store.list_snippets(false)?;
        Ok(CompactIndex::encode_for_platform(
            &snippets,
            platform.into(),
        )?)
    }

    pub fn process_char(
        &self,
        ch: String,
        now_ms: u64,
        date_str: String,
        time_str: String,
        clipboard_text: Option<String>,
    ) -> Result<Option<FfiExpansion>, FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let ctx = MacroContext {
            date_str,
            time_str,
            clipboard_text,
            max_depth: text_expander_engine::MAX_MACRO_DEPTH,
        };
        let action = guard.engine.process_key(&ch, now_ms, &ctx)?;
        Ok(action.map(|a| FfiExpansion {
            snippet_id: a.snippet_id.to_string(),
            trigger: a.trigger,
            delete_graphemes: u32::try_from(a.delete_graphemes).unwrap_or(u32::MAX),
            insert_text: a.insert_text,
            cursor_back_graphemes: u32::try_from(a.cursor_back_graphemes).unwrap_or(u32::MAX),
        }))
    }

    pub fn process_backspace(&self) -> Result<Option<FfiUndoAction>, FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        Ok(guard.engine.process_backspace().map(|u| FfiUndoAction {
            delete_graphemes: u32::try_from(u.delete_graphemes).unwrap_or(u32::MAX),
            restore_text: u.restore_text,
        }))
    }

    pub fn expand_by_trigger(
        &self,
        trigger: String,
        date_str: String,
        time_str: String,
        clipboard_text: Option<String>,
    ) -> Result<Option<FfiExpandedPreview>, FfiError> {
        let guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let ctx = MacroContext {
            date_str,
            time_str,
            clipboard_text,
            max_depth: text_expander_engine::MAX_MACRO_DEPTH,
        };
        let expanded = guard.engine.expand_by_trigger(&trigger, &ctx)?;
        Ok(expanded.map(|out| FfiExpandedPreview {
            text: out.text,
            cursor_back_graphemes: u32::try_from(out.cursor_back_graphemes).unwrap_or(u32::MAX),
        }))
    }

    pub fn set_paused(&self, paused: bool) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.engine.set_paused(paused);
        Ok(())
    }

    pub fn set_secure_field(&self, secure: bool) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.engine.set_secure_field(secure);
        Ok(())
    }

    pub fn set_active_app(&self, app_id: Option<String>) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.engine.set_active_app(app_id);
        Ok(())
    }

    pub fn set_active_platform(&self, platform: FfiPlatformKind) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.engine.set_active_platform(platform.into());
        Ok(())
    }

    pub fn reset_context(&self) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.engine.reset_context();
        Ok(())
    }

    pub fn sync_with_google_drive(
        &self,
        access_token: String,
        account_sub: String,
        sync_passphrase: Option<String>,
        now_ms: u64,
    ) -> Result<FfiSyncReport, FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let device_id = guard.device_id.clone();
        let report = {
            let mut sync_engine =
                GoogleDriveSyncEngine::new(&mut guard.store, HttpDriveTransport::new(), device_id);
            sync_engine.sync_with_passphrase(
                &access_token,
                &account_sub,
                sync_passphrase.as_deref(),
                now_ms,
            )?
        };
        guard.reload_engine()?;

        Ok(FfiSyncReport {
            pushed_deltas: u32::try_from(report.pushed_deltas).unwrap_or(u32::MAX),
            pulled_deltas: u32::try_from(report.pulled_deltas).unwrap_or(u32::MAX),
            merged_snippets: u32::try_from(report.merged_snippets).unwrap_or(u32::MAX),
            conflicts_recorded: u32::try_from(report.conflicts_recorded).unwrap_or(u32::MAX),
            compacted: report.compacted,
            sync_epoch: report.sync_epoch,
        })
    }

    pub fn delete_account_and_all_data(
        &self,
        access_token: String,
        token_to_revoke: String,
    ) -> Result<u64, FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        let device_id = guard.device_id.clone();
        let deleted_cloud_files = {
            let mut sync_engine =
                GoogleDriveSyncEngine::new(&mut guard.store, HttpDriveTransport::new(), device_id);
            sync_engine.delete_account_and_cloud_data(&access_token, &token_to_revoke)
        };
        // Even if this failed, the local data may be gone, and deleted snippets must not be inserted any more.
        guard.reload_engine()?;
        Ok(u64::try_from(deleted_cloud_files?).unwrap_or(u64::MAX))
    }

    /// Deletes everything stored on this device. Data synced to Google Drive stays there.
    pub fn wipe_local_data(&self) -> Result<(), FfiError> {
        let mut guard = self.state.lock().map_err(|_| FfiError::LockPoisoned)?;
        guard.store.wipe_all_local_data()?;
        guard.engine.reset_context();
        guard.reload_engine()
    }
}
