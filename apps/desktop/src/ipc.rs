use std::sync::Arc;

use rand::RngCore;
use serde::{Deserialize, Serialize};
use text_expander_engine::{CaseMode, PlatformKind, TriggerBoundary};
use text_expander_ffi::{
    FfiCaseMode, FfiExpandedPreview, FfiPlatformKind, FfiSnippet, FfiTriggerBoundary,
    TextExpanderCore,
};
use zeroize::Zeroizing;

use crate::platform::{detect_host_platform, inspect_host_capabilities, platform_display_name};

/// Wire-serializable snippet payload exchanged over authenticated desktop local IPC.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IpcSnippet {
    pub id: Option<String>,
    pub trigger: String,
    pub replacement: String,
    #[serde(default = "default_boundary_name")]
    pub boundary: String,
    #[serde(default = "default_case_name")]
    pub case_mode: String,
    #[serde(default)]
    pub folder: String,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub app_exclusions: Vec<String>,
    #[serde(default)]
    pub platform_exclusions: Vec<String>,
    #[serde(default = "default_enabled")]
    pub enabled: bool,
    #[serde(default)]
    pub deleted: bool,
}

fn default_boundary_name() -> String {
    "WordBoundary".to_string()
}

fn default_case_name() -> String {
    "Exact".to_string()
}

fn default_enabled() -> bool {
    true
}

impl From<FfiSnippet> for IpcSnippet {
    fn from(s: FfiSnippet) -> Self {
        Self {
            id: s.id,
            trigger: s.trigger,
            replacement: s.replacement,
            boundary: match s.boundary {
                FfiTriggerBoundary::Immediate => "Immediate".to_string(),
                FfiTriggerBoundary::WordBoundary => "WordBoundary".to_string(),
                FfiTriggerBoundary::Delimiter => "Delimiter".to_string(),
            },
            case_mode: match s.case_mode {
                FfiCaseMode::Exact => "Exact".to_string(),
                FfiCaseMode::CaseInsensitive => "CaseInsensitive".to_string(),
                FfiCaseMode::PropagateCase => "PropagateCase".to_string(),
            },
            folder: s.folder,
            tags: s.tags,
            app_exclusions: s.app_exclusions,
            platform_exclusions: s
                .platform_exclusions
                .into_iter()
                .map(|p| platform_display_name(p.into()).to_string())
                .collect(),
            enabled: s.enabled,
            deleted: s.deleted,
        }
    }
}

impl TryFrom<IpcSnippet> for FfiSnippet {
    type Error = String;

    fn try_from(s: IpcSnippet) -> Result<Self, Self::Error> {
        let boundary = match s.boundary.as_str() {
            "Immediate" => FfiTriggerBoundary::Immediate,
            "WordBoundary" => FfiTriggerBoundary::WordBoundary,
            "Delimiter" => FfiTriggerBoundary::Delimiter,
            other => return Err(format!("invalid trigger boundary: {other}")),
        };
        let case_mode = match s.case_mode.as_str() {
            "Exact" => FfiCaseMode::Exact,
            "CaseInsensitive" => FfiCaseMode::CaseInsensitive,
            "PropagateCase" => FfiCaseMode::PropagateCase,
            other => return Err(format!("invalid case mode: {other}")),
        };
        let platform_exclusions = s
            .platform_exclusions
            .iter()
            .map(|name| FfiPlatformKind::from(parse_platform_kind(name)))
            .collect();

        // Keep compiler import verification clean on core model enums.
        let _: TriggerBoundary = boundary.into();
        let _: CaseMode = case_mode.into();

        Ok(Self {
            id: s.id,
            trigger: s.trigger,
            replacement: s.replacement,
            boundary,
            case_mode,
            folder: s.folder,
            tags: s.tags,
            app_exclusions: s.app_exclusions,
            platform_exclusions,
            enabled: s.enabled,
            deleted: s.deleted,
        })
    }
}

pub fn parse_platform_kind(raw: &str) -> PlatformKind {
    PlatformKind::from_str_lossy(raw)
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct DesktopIpcEnvelope {
    pub auth_token: String,
    pub request: DesktopIpcRequest,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum DesktopIpcRequest {
    Ping,
    GetStatus,
    SetPaused {
        paused: bool,
    },
    UpsertSnippet {
        snippet: IpcSnippet,
        now_ms: u64,
    },
    DeleteSnippet {
        snippet_id: String,
        now_ms: u64,
    },
    ListSnippets {
        include_deleted: bool,
    },
    ExpandByTrigger {
        trigger: String,
        date_str: String,
        time_str: String,
        clipboard_text: Option<String>,
    },
    ExportCompactIndex {
        platform: String,
    },
    ResetContext,
    WipeLocalVault,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum DesktopIpcResponse {
    Ok {
        #[serde(skip_serializing_if = "Option::is_none")]
        data: Option<serde_json::Value>,
    },
    Unauthorized,
    Error {
        message: String,
    },
}

/// Session-token-authenticated IPC dispatcher bridging the Tauri UI and desktop trigger daemon.
pub struct DesktopIpcServer {
    core: Arc<TextExpanderCore>,
    session_token: Zeroizing<String>,
}

impl DesktopIpcServer {
    /// Creates a new IPC server protected by a fresh 256-bit random session bearer token.
    pub fn new(core: Arc<TextExpanderCore>) -> Self {
        let mut raw = [0u8; 32];
        rand::rngs::OsRng.fill_bytes(&mut raw);
        let mut hex = String::with_capacity(64);
        for byte in raw {
            use std::fmt::Write as _;
            let _ = write!(&mut hex, "{byte:02x}");
        }
        Self {
            core,
            session_token: Zeroizing::new(hex),
        }
    }

    pub fn auth_token(&self) -> &str {
        self.session_token.as_str()
    }

    /// Parses and dispatches one JSON IPC message, rejecting unauthenticated callers cleanly.
    pub fn handle_json(&self, raw_json: &str) -> String {
        let envelope: DesktopIpcEnvelope = match serde_json::from_str(raw_json) {
            Ok(env) => env,
            Err(err) => {
                return serialize_response(&DesktopIpcResponse::Error {
                    message: format!("invalid IPC JSON: {err}"),
                });
            }
        };

        if !constant_time_eq(
            envelope.auth_token.as_bytes(),
            self.session_token.as_bytes(),
        ) {
            return serialize_response(&DesktopIpcResponse::Unauthorized);
        }

        let response = match self.dispatch(envelope.request) {
            Ok(data) => DesktopIpcResponse::Ok { data },
            Err(message) => DesktopIpcResponse::Error { message },
        };
        serialize_response(&response)
    }

    fn dispatch(&self, request: DesktopIpcRequest) -> Result<Option<serde_json::Value>, String> {
        match request {
            DesktopIpcRequest::Ping => Ok(Some(serde_json::json!({ "pong": true }))),
            DesktopIpcRequest::GetStatus => {
                let caps = inspect_host_capabilities();
                let count = self
                    .core
                    .list_snippets(false)
                    .map_err(|e| e.to_string())?
                    .len();
                Ok(Some(serde_json::json!({
                    "capabilities": caps,
                    "active_snippet_count": count,
                    "host_platform": platform_display_name(detect_host_platform()),
                })))
            }
            DesktopIpcRequest::SetPaused { paused } => {
                self.core.set_paused(paused).map_err(|e| e.to_string())?;
                Ok(Some(serde_json::json!({ "paused": paused })))
            }
            DesktopIpcRequest::UpsertSnippet { snippet, now_ms } => {
                let ffi_snippet = FfiSnippet::try_from(snippet)?;
                let id = self
                    .core
                    .upsert_snippet(ffi_snippet, now_ms)
                    .map_err(|e| e.to_string())?;
                Ok(Some(serde_json::json!({ "id": id })))
            }
            DesktopIpcRequest::DeleteSnippet { snippet_id, now_ms } => {
                let deleted = self
                    .core
                    .delete_snippet(snippet_id, now_ms)
                    .map_err(|e| e.to_string())?;
                Ok(Some(serde_json::json!({ "deleted": deleted })))
            }
            DesktopIpcRequest::ListSnippets { include_deleted } => {
                let items: Vec<IpcSnippet> = self
                    .core
                    .list_snippets(include_deleted)
                    .map_err(|e| e.to_string())?
                    .into_iter()
                    .map(IpcSnippet::from)
                    .collect();
                Ok(Some(
                    serde_json::to_value(items).map_err(|e| e.to_string())?,
                ))
            }
            DesktopIpcRequest::ExpandByTrigger {
                trigger,
                date_str,
                time_str,
                clipboard_text,
            } => {
                let preview: Option<FfiExpandedPreview> = self
                    .core
                    .expand_by_trigger(trigger, date_str, time_str, clipboard_text)
                    .map_err(|e| e.to_string())?;
                Ok(Some(
                    serde_json::to_value(preview).map_err(|e| e.to_string())?,
                ))
            }
            DesktopIpcRequest::ExportCompactIndex { platform } => {
                let target = FfiPlatformKind::from(parse_platform_kind(&platform));
                let blob = self
                    .core
                    .export_compact_index_for_platform(target)
                    .map_err(|e| e.to_string())?;
                Ok(Some(serde_json::json!({
                    "byte_len": blob.len(),
                    "bytes": blob,
                })))
            }
            DesktopIpcRequest::ResetContext => {
                self.core.reset_context().map_err(|e| e.to_string())?;
                Ok(Some(serde_json::json!({ "reset": true })))
            }
            DesktopIpcRequest::WipeLocalVault => {
                let existing = self.core.list_snippets(false).map_err(|e| e.to_string())?;
                for item in existing {
                    if let Some(id) = item.id {
                        self.core.delete_snippet(id, 0).map_err(|e| e.to_string())?;
                    }
                }
                self.core.reset_context().map_err(|e| e.to_string())?;
                Ok(Some(serde_json::json!({ "wiped": true })))
            }
        }
    }
}

fn serialize_response(resp: &DesktopIpcResponse) -> String {
    serde_json::to_string(resp)
        .unwrap_or_else(|_| r#"{"status":"error","message":"serialization failure"}"#.to_string())
}

/// Fixed-time byte slice comparison preventing timing leaks on local IPC session tokens.
pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (lhs, rhs) in a.iter().zip(b.iter()) {
        diff |= lhs ^ rhs;
    }
    diff == 0
}
