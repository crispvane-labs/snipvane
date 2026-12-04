use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::ptr;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use text_expander_engine::PlatformKind;

use crate::{FfiCaseMode, FfiPlatformKind, FfiSnippet, FfiTriggerBoundary, TextExpanderCore};

#[derive(Debug, Clone, Deserialize, Serialize)]
struct CAbiSnippetDto {
    #[serde(default)]
    id: Option<String>,
    trigger: String,
    replacement: String,
    #[serde(default = "default_boundary_str")]
    boundary: String,
    #[serde(default = "default_case_str")]
    case_mode: String,
    #[serde(default = "default_folder_str")]
    folder: String,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    app_exclusions: Vec<String>,
    #[serde(default)]
    platform_exclusions: Vec<String>,
    #[serde(default = "default_true")]
    enabled: bool,
    #[serde(default)]
    deleted: bool,
}

fn default_boundary_str() -> String {
    "WordBoundary".to_string()
}

fn default_case_str() -> String {
    "Exact".to_string()
}

fn default_folder_str() -> String {
    "General".to_string()
}

fn default_true() -> bool {
    true
}

fn platform_name(p: FfiPlatformKind) -> &'static str {
    match p {
        FfiPlatformKind::Android => "Android",
        FfiPlatformKind::IPadOs => "IPadOs",
        FfiPlatformKind::MacOs => "MacOs",
        FfiPlatformKind::IOs => "IOs",
        FfiPlatformKind::Windows => "Windows",
        FfiPlatformKind::Linux => "Linux",
        FfiPlatformKind::ChromeOs => "ChromeOs",
        FfiPlatformKind::GoogleBook => "GoogleBook",
        FfiPlatformKind::HarmonyOs => "HarmonyOs",
        FfiPlatformKind::VisionOs => "VisionOs",
        FfiPlatformKind::AndroidXr => "AndroidXr",
        FfiPlatformKind::WebExtension => "WebExtension",
        FfiPlatformKind::WebPwa => "WebPwa",
        FfiPlatformKind::Bsd => "Bsd",
        FfiPlatformKind::Unknown => "Unknown",
    }
}

fn parse_boundary(raw: &str) -> Result<FfiTriggerBoundary, ()> {
    match raw {
        "Immediate" => Ok(FfiTriggerBoundary::Immediate),
        "WordBoundary" => Ok(FfiTriggerBoundary::WordBoundary),
        "Delimiter" => Ok(FfiTriggerBoundary::Delimiter),
        _ => Err(()),
    }
}

fn parse_case_mode(raw: &str) -> Result<FfiCaseMode, ()> {
    match raw {
        "Exact" => Ok(FfiCaseMode::Exact),
        "CaseInsensitive" => Ok(FfiCaseMode::CaseInsensitive),
        "PropagateCase" => Ok(FfiCaseMode::PropagateCase),
        _ => Err(()),
    }
}

fn platform_from_c_id(id: u32) -> FfiPlatformKind {
    match id {
        1 => FfiPlatformKind::Android,
        2 => FfiPlatformKind::IPadOs,
        3 => FfiPlatformKind::MacOs,
        4 => FfiPlatformKind::IOs,
        5 => FfiPlatformKind::Windows,
        6 => FfiPlatformKind::Linux,
        7 => FfiPlatformKind::ChromeOs,
        8 => FfiPlatformKind::GoogleBook,
        9 => FfiPlatformKind::HarmonyOs,
        10 => FfiPlatformKind::VisionOs,
        11 => FfiPlatformKind::AndroidXr,
        12 => FfiPlatformKind::WebExtension,
        13 => FfiPlatformKind::WebPwa,
        14 => FfiPlatformKind::Bsd,
        _ => FfiPlatformKind::Unknown,
    }
}

unsafe fn cstr_to_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok().map(|s| s.to_string())
}

fn string_to_cstr(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(cs) => cs.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Opens a persistent SQLite vault for HarmonyOS NEXT (`aarch64-unknown-linux-ohos`) NAPI bindings.
///
/// # Safety
/// `db_path` and `device_id` must be valid, NUL-terminated UTF-8 C strings for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn txp_core_open_vault(
    db_path: *const c_char,
    device_id: *const c_char,
) -> *mut TextExpanderCore {
    let Some(path) = cstr_to_string(db_path) else {
        return ptr::null_mut();
    };
    let Some(dev) = cstr_to_string(device_id) else {
        return ptr::null_mut();
    };

    match TextExpanderCore::open_vault(path, dev) {
        Ok(core) => Arc::into_raw(core).cast_mut(),
        Err(_) => ptr::null_mut(),
    }
}

/// Opens an in-memory vault for native tests or ephemeral sessions.
///
/// # Safety
/// `device_id` must be a valid, NUL-terminated UTF-8 C string for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn txp_core_open_in_memory(
    device_id: *const c_char,
) -> *mut TextExpanderCore {
    let Some(dev) = cstr_to_string(device_id) else {
        return ptr::null_mut();
    };

    match TextExpanderCore::open_in_memory(dev) {
        Ok(core) => Arc::into_raw(core).cast_mut(),
        Err(_) => ptr::null_mut(),
    }
}

/// Releases a `TextExpanderCore` handle allocated by `txp_core_open_*`.
///
/// # Safety
/// `ptr` must be NULL or a live pointer previously returned by `txp_core_open_*` and not yet freed.
#[no_mangle]
pub unsafe extern "C" fn txp_core_free(ptr: *mut TextExpanderCore) {
    if !ptr.is_null() {
        drop(Arc::from_raw(ptr.cast_const()));
    }
}

/// Updates whether the focused input field is secure (e.g. password/PIN entry).
///
/// # Safety
/// `ptr` must be NULL or a live pointer returned by `txp_core_open_*`.
#[no_mangle]
pub unsafe extern "C" fn txp_core_set_secure_field(
    ptr: *mut TextExpanderCore,
    secure: bool,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let core = &*ptr;
    match core.set_secure_field(secure) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Sets the active runtime platform ID (`TXP_PLATFORM_*`).
///
/// # Safety
/// `ptr` must be NULL or a live pointer returned by `txp_core_open_*`.
#[no_mangle]
pub unsafe extern "C" fn txp_core_set_active_platform(
    ptr: *mut TextExpanderCore,
    platform_id: u32,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let core = &*ptr;
    match core.set_active_platform(platform_from_c_id(platform_id)) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Clears the volatile keystroke ring buffer and pending undo state.
///
/// # Safety
/// `ptr` must be NULL or a live pointer returned by `txp_core_open_*`.
#[no_mangle]
pub unsafe extern "C" fn txp_core_reset_context(ptr: *mut TextExpanderCore) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let core = &*ptr;
    match core.reset_context() {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Processes a single committed UTF-8 character and returns a heap-allocated JSON string
/// representing `Option<FfiExpansion>` (must be freed with `txp_string_free`), or NULL if none.
///
/// # Safety
/// `ptr` must be NULL or a live handle, and non-NULL string parameters must be valid NUL-terminated UTF-8 C strings.
#[no_mangle]
pub unsafe extern "C" fn txp_core_process_char_json(
    ptr: *mut TextExpanderCore,
    ch_utf8: *const c_char,
    now_ms: u64,
    date_utf8: *const c_char,
    time_utf8: *const c_char,
    clipboard_utf8: *const c_char,
) -> *mut c_char {
    if ptr.is_null() {
        return ptr::null_mut();
    }
    let Some(ch) = cstr_to_string(ch_utf8) else {
        return ptr::null_mut();
    };
    let date_str = cstr_to_string(date_utf8).unwrap_or_default();
    let time_str = cstr_to_string(time_utf8).unwrap_or_default();
    let clipboard_text = cstr_to_string(clipboard_utf8);

    let core = &*ptr;
    match core.process_char(ch, now_ms, date_str, time_str, clipboard_text) {
        Ok(Some(expansion)) => match serde_json::to_string(&expansion) {
            Ok(json) => string_to_cstr(json),
            Err(_) => ptr::null_mut(),
        },
        Ok(None) | Err(_) => ptr::null_mut(),
    }
}

/// Processes Backspace and returns a heap-allocated JSON string for `FfiUndoAction`
/// (must be freed with `txp_string_free`), or NULL if no undo applies.
///
/// # Safety
/// `ptr` must be NULL or a live pointer returned by `txp_core_open_*`.
#[no_mangle]
pub unsafe extern "C" fn txp_core_process_backspace_json(
    ptr: *mut TextExpanderCore,
) -> *mut c_char {
    if ptr.is_null() {
        return ptr::null_mut();
    }
    let core = &*ptr;
    match core.process_backspace() {
        Ok(Some(undo)) => match serde_json::to_string(&undo) {
            Ok(json) => string_to_cstr(json),
            Err(_) => ptr::null_mut(),
        },
        Ok(None) | Err(_) => ptr::null_mut(),
    }
}

/// Evaluates a snippet trigger directly for 1-click Snippet Pickers and returns JSON for
/// `FfiExpandedPreview` (must be freed with `txp_string_free`), or NULL if not found/excluded.
///
/// # Safety
/// `ptr` must be NULL or a live handle, and non-NULL string parameters must be valid NUL-terminated UTF-8 C strings.
#[no_mangle]
pub unsafe extern "C" fn txp_core_expand_by_trigger_json(
    ptr: *mut TextExpanderCore,
    trigger_utf8: *const c_char,
    date_utf8: *const c_char,
    time_utf8: *const c_char,
    clipboard_utf8: *const c_char,
) -> *mut c_char {
    if ptr.is_null() {
        return ptr::null_mut();
    }
    let Some(trigger) = cstr_to_string(trigger_utf8) else {
        return ptr::null_mut();
    };
    let date_str = cstr_to_string(date_utf8).unwrap_or_default();
    let time_str = cstr_to_string(time_utf8).unwrap_or_default();
    let clipboard_text = cstr_to_string(clipboard_utf8);

    let core = &*ptr;
    match core.expand_by_trigger(trigger, date_str, time_str, clipboard_text) {
        Ok(Some(preview)) => match serde_json::to_string(&preview) {
            Ok(json) => string_to_cstr(json),
            Err(_) => ptr::null_mut(),
        },
        Ok(None) | Err(_) => ptr::null_mut(),
    }
}

/// Frees a UTF-8 C string returned by `txp_core_*_json`.
///
/// # Safety
/// `s` must be NULL or a pointer previously returned by `txp_core_*_json` and not yet freed.
#[no_mangle]
pub unsafe extern "C" fn txp_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

/// Pauses or resumes trigger matching on an open `TextExpanderCore`.
///
/// # Safety
/// `ptr` must be NULL or a live pointer returned by `txp_core_open_*`.
#[no_mangle]
pub unsafe extern "C" fn txp_core_set_paused(ptr: *mut TextExpanderCore, paused: bool) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let core = &*ptr;
    match core.set_paused(paused) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Updates the active foreground application bundle/app identifier; NULL clears the active app.
///
/// # Safety
/// `ptr` must be NULL or a live pointer, and non-NULL `app_id_utf8` must be NUL-terminated UTF-8.
#[no_mangle]
pub unsafe extern "C" fn txp_core_set_active_app(
    ptr: *mut TextExpanderCore,
    app_id_utf8: *const c_char,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let app_id = if app_id_utf8.is_null() {
        None
    } else {
        match cstr_to_string(app_id_utf8) {
            Some(s) => Some(s),
            None => return -1,
        }
    };
    let core = &*ptr;
    match core.set_active_app(app_id) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Upserts a JSON-serialized snippet record and returns its UUID C string (free via `txp_string_free`).
///
/// # Safety
/// `ptr` must be NULL or a live pointer, and `snippet_json_utf8` must be NUL-terminated UTF-8 JSON.
#[no_mangle]
pub unsafe extern "C" fn txp_core_upsert_snippet_json(
    ptr: *mut TextExpanderCore,
    snippet_json_utf8: *const c_char,
    now_ms: u64,
) -> *mut c_char {
    if ptr.is_null() {
        return ptr::null_mut();
    }
    let Some(json_str) = cstr_to_string(snippet_json_utf8) else {
        return ptr::null_mut();
    };
    let Ok(dto) = serde_json::from_str::<CAbiSnippetDto>(&json_str) else {
        return ptr::null_mut();
    };
    let Ok(boundary) = parse_boundary(&dto.boundary) else {
        return ptr::null_mut();
    };
    let Ok(case_mode) = parse_case_mode(&dto.case_mode) else {
        return ptr::null_mut();
    };

    let ffi_snippet = FfiSnippet {
        id: dto.id,
        trigger: dto.trigger,
        replacement: dto.replacement,
        boundary,
        case_mode,
        folder: dto.folder,
        tags: dto.tags,
        app_exclusions: dto.app_exclusions,
        platform_exclusions: dto
            .platform_exclusions
            .iter()
            .map(|name| FfiPlatformKind::from(PlatformKind::from_str_lossy(name)))
            .collect(),
        enabled: dto.enabled,
        deleted: dto.deleted,
    };

    let core = &*ptr;
    match core.upsert_snippet(ffi_snippet, now_ms) {
        Ok(id) => string_to_cstr(id),
        Err(_) => ptr::null_mut(),
    }
}

/// Soft-deletes a snippet by UUID. Returns `1` if deleted, `0` if missing, or `-1` on invalid input.
///
/// # Safety
/// `ptr` must be NULL or a live pointer, and `snippet_id_utf8` must be NUL-terminated UTF-8 UUID.
#[no_mangle]
pub unsafe extern "C" fn txp_core_delete_snippet(
    ptr: *mut TextExpanderCore,
    snippet_id_utf8: *const c_char,
    now_ms: u64,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let Some(id_str) = cstr_to_string(snippet_id_utf8) else {
        return -1;
    };
    let core = &*ptr;
    match core.delete_snippet(id_str, now_ms) {
        Ok(true) => 1,
        Ok(false) => 0,
        Err(_) => -1,
    }
}

/// Lists vault snippets as a JSON array string (free via `txp_string_free`), or NULL on error.
///
/// # Safety
/// `ptr` must be NULL or a live pointer returned by `txp_core_open_*`.
#[no_mangle]
pub unsafe extern "C" fn txp_core_list_snippets_json(
    ptr: *mut TextExpanderCore,
    include_deleted: bool,
) -> *mut c_char {
    if ptr.is_null() {
        return ptr::null_mut();
    }
    let core = &*ptr;
    let Ok(snippets) = core.list_snippets(include_deleted) else {
        return ptr::null_mut();
    };
    let dtos: Vec<CAbiSnippetDto> = snippets
        .into_iter()
        .map(|s| CAbiSnippetDto {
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
                .map(|p| platform_name(p).to_string())
                .collect(),
            enabled: s.enabled,
            deleted: s.deleted,
        })
        .collect();

    match serde_json::to_string(&dtos) {
        Ok(json) => string_to_cstr(json),
        Err(_) => ptr::null_mut(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn c_abi_full_lifecycle_matches_harmonyos_napi_contract() {
        unsafe {
            let dev = CString::new("ohos-c-test").unwrap();
            let ptr = txp_core_open_in_memory(dev.as_ptr());
            assert!(!ptr.is_null());

            // 9 == TXP_PLATFORM_HARMONYOS
            assert_eq!(txp_core_set_active_platform(ptr, 9), 0);

            let snip_json = CString::new(
                r#"{"trigger":";hi","replacement":"hello ohos","boundary":"WordBoundary","case_mode":"PropagateCase","app_exclusions":["com.bank.ohos"]}"#,
            )
            .unwrap();
            let id_ptr = txp_core_upsert_snippet_json(ptr, snip_json.as_ptr(), 100);
            assert!(!id_ptr.is_null());
            let id_str = CStr::from_ptr(id_ptr).to_str().unwrap().to_string();
            txp_string_free(id_ptr);

            let excluded_json = CString::new(
                r#"{"trigger":";skip","replacement":"hidden","boundary":"Immediate","platform_exclusions":["HarmonyOs"]}"#,
            )
            .unwrap();
            let excluded_id = txp_core_upsert_snippet_json(ptr, excluded_json.as_ptr(), 101);
            assert!(!excluded_id.is_null());
            txp_string_free(excluded_id);

            let list_ptr = txp_core_list_snippets_json(ptr, false);
            assert!(!list_ptr.is_null());
            let list_text = CStr::from_ptr(list_ptr).to_str().unwrap();
            assert!(list_text.contains(";hi"));
            txp_string_free(list_ptr);

            let date = CString::new("2026-12-04").unwrap();
            let time = CString::new("13:30").unwrap();

            // App exclusion suppresses matching.
            let bank_app = CString::new("com.bank.ohos").unwrap();
            assert_eq!(txp_core_set_active_app(ptr, bank_app.as_ptr()), 0);
            let hi_trig = CString::new(";hi").unwrap();
            assert!(txp_core_expand_by_trigger_json(
                ptr,
                hi_trig.as_ptr(),
                date.as_ptr(),
                time.as_ptr(),
                ptr::null(),
            )
            .is_null());

            // Platform exclusion suppresses `;skip` on HarmonyOS even outside blocked apps.
            assert_eq!(txp_core_set_active_app(ptr, ptr::null()), 0);
            let skip_trig = CString::new(";skip").unwrap();
            assert!(txp_core_expand_by_trigger_json(
                ptr,
                skip_trig.as_ptr(),
                date.as_ptr(),
                time.as_ptr(),
                ptr::null(),
            )
            .is_null());

            // Pause and secure field suppress matching cleanly.
            assert_eq!(txp_core_set_paused(ptr, true), 0);
            let semi = CString::new(";").unwrap();
            assert!(txp_core_process_char_json(
                ptr,
                semi.as_ptr(),
                200,
                date.as_ptr(),
                time.as_ptr(),
                ptr::null(),
            )
            .is_null());
            assert_eq!(txp_core_set_paused(ptr, false), 0);

            assert_eq!(txp_core_set_secure_field(ptr, true), 0);
            assert!(txp_core_expand_by_trigger_json(
                ptr,
                hi_trig.as_ptr(),
                date.as_ptr(),
                time.as_ptr(),
                ptr::null(),
            )
            .is_null());
            assert_eq!(txp_core_set_secure_field(ptr, false), 0);

            // PropagateCase expansion + Backspace undo over C ABI.
            for (i, ch) in [";", "H", "i"].iter().enumerate() {
                let c_ch = CString::new(*ch).unwrap();
                assert!(txp_core_process_char_json(
                    ptr,
                    c_ch.as_ptr(),
                    300 + i as u64,
                    date.as_ptr(),
                    time.as_ptr(),
                    ptr::null(),
                )
                .is_null());
            }
            let space = CString::new(" ").unwrap();
            let hit_ptr = txp_core_process_char_json(
                ptr,
                space.as_ptr(),
                310,
                date.as_ptr(),
                time.as_ptr(),
                ptr::null(),
            );
            assert!(!hit_ptr.is_null());
            let hit_json = CStr::from_ptr(hit_ptr).to_str().unwrap();
            assert!(hit_json.contains("Hello ohos "));
            txp_string_free(hit_ptr);

            let undo_ptr = txp_core_process_backspace_json(ptr);
            assert!(!undo_ptr.is_null());
            let undo_json = CStr::from_ptr(undo_ptr).to_str().unwrap();
            assert!(undo_json.contains(";Hi "));
            txp_string_free(undo_ptr);

            // Delete snippet.
            let del_id = CString::new(id_str).unwrap();
            assert_eq!(txp_core_delete_snippet(ptr, del_id.as_ptr(), 400), 1);

            txp_core_free(ptr);
        }
    }
}
