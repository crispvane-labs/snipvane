pub mod ffi;

use std::sync::mpsc::{self, Receiver, SyncSender, TrySendError};
use std::sync::{Arc, Mutex};

use serde::Serialize;
use text_expander_desktop::driver::{
    DesktopInputSink, InputEvent, SecureContextProbe, SYNTHETIC_EVENT_TAG,
};
use text_expander_desktop::DesktopError;

/// Win32 `INPUT.type = INPUT_KEYBOARD`.
pub const INPUT_KEYBOARD: u32 = 1;
/// Win32 `KEYBDINPUT.dwFlags = KEYEVENTF_KEYUP`.
pub const KEYEVENTF_KEYUP: u32 = 0x0002;
/// Win32 `KEYBDINPUT.dwFlags = KEYEVENTF_UNICODE`.
pub const KEYEVENTF_UNICODE: u32 = 0x0004;

/// Win32 virtual keycode `VK_BACK`.
pub const VK_BACK: u16 = 0x08;
/// Win32 virtual keycode `VK_CONTROL`.
pub const VK_CONTROL: u16 = 0x11;
/// Win32 virtual keycode `VK_ESCAPE`.
pub const VK_ESCAPE: u16 = 0x1B;
/// Win32 virtual keycode `VK_LEFT`.
pub const VK_LEFT: u16 = 0x25;
/// Win32 virtual keycode `VK_V`.
pub const VK_V: u16 = 0x56;

/// Win32 `KBDLLHOOKSTRUCT.flags` bit `LLKHF_INJECTED`.
pub const LLKHF_INJECTED: u32 = 0x0000_0010;

/// Windows clipboard format instructing third-party monitors to ignore temporary paste data.
pub const WIN_CLIPBOARD_EXCLUDE_MONITOR: &str = "ExcludeClipboardContentFromMonitorProcessing";
/// Windows 10/11 Clipboard History format set to DWORD `0` on transient pastes.
pub const WIN_CLIPBOARD_HISTORY_FORMAT: &str = "CanIncludeInClipboardHistory";
/// Windows Cloud Clipboard sync suppression format set to DWORD `0` on transient pastes.
pub const WIN_CLOUD_CLIPBOARD_FORMAT: &str = "CanUploadToCloudClipboard";

/// Default bounded capacity for non-blocking `WH_KEYBOARD_LL` hook offloading.
pub const WIN_HOOK_QUEUE_CAPACITY: usize = 256;

/// Platform-neutral representation of a Win32 `KEYBDINPUT` record.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct KeybdInputRecord {
    pub vk: u16,
    pub scan: u16,
    pub flags: u32,
    pub extra_info: u64,
}

/// Encodes deletions, cursor moves, Ctrl+V pastes, and UTF-16 `KEYEVENTF_UNICODE` text batches
/// tagged with `dwExtraInfo = SYNTHETIC_EVENT_TAG`.
pub struct WindowsSendInputEncoder;

impl WindowsSendInputEncoder {
    /// Encodes `text` as paired `KEYEVENTF_UNICODE` key-down / key-up records per UTF-16 code unit,
    /// preserving UTF-16 surrogate pairs for non-BMP Unicode characters.
    pub fn encode_unicode_text(text: &str, extra_info: u64) -> Vec<KeybdInputRecord> {
        let units: Vec<u16> = text.encode_utf16().collect();
        let mut records = Vec::with_capacity(units.len() * 2);
        for unit in units {
            records.push(KeybdInputRecord {
                vk: 0,
                scan: unit,
                flags: KEYEVENTF_UNICODE,
                extra_info,
            });
            records.push(KeybdInputRecord {
                vk: 0,
                scan: unit,
                flags: KEYEVENTF_UNICODE | KEYEVENTF_KEYUP,
                extra_info,
            });
        }
        records
    }

    /// Encodes `count` full press/release cycles of a Win32 virtual keycode (`VK_*`).
    pub fn encode_virtual_key_press(
        vk: u16,
        count: usize,
        extra_info: u64,
    ) -> Vec<KeybdInputRecord> {
        let mut records = Vec::with_capacity(count * 2);
        for _ in 0..count {
            records.push(KeybdInputRecord {
                vk,
                scan: 0,
                flags: 0,
                extra_info,
            });
            records.push(KeybdInputRecord {
                vk,
                scan: 0,
                flags: KEYEVENTF_KEYUP,
                extra_info,
            });
        }
        records
    }

    /// Encodes a `Ctrl+V` chord tagged with `extra_info`.
    pub fn encode_ctrl_v(extra_info: u64) -> Vec<KeybdInputRecord> {
        vec![
            KeybdInputRecord {
                vk: VK_CONTROL,
                scan: 0,
                flags: 0,
                extra_info,
            },
            KeybdInputRecord {
                vk: VK_V,
                scan: 0,
                flags: 0,
                extra_info,
            },
            KeybdInputRecord {
                vk: VK_V,
                scan: 0,
                flags: KEYEVENTF_KEYUP,
                extra_info,
            },
            KeybdInputRecord {
                vk: VK_CONTROL,
                scan: 0,
                flags: KEYEVENTF_KEYUP,
                extra_info,
            },
        ]
    }
}

/// Raw event captured inside `LowLevelKeyboardProc` (`WH_KEYBOARD_LL`) and translated off-thread.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawWinHookEvent {
    pub vk_code: u32,
    pub unicode_char: Option<char>,
    pub flags: u32,
    pub extra_info: u64,
    pub now_ms: u64,
}

impl RawWinHookEvent {
    /// Translates raw Win32 hook fields into a normalized `InputEvent`, preserving `SYNTHETIC_EVENT_TAG`.
    pub fn to_input_event(&self) -> Option<InputEvent> {
        let synthetic_tag = (self.extra_info == SYNTHETIC_EVENT_TAG).then_some(SYNTHETIC_EVENT_TAG);

        if self.vk_code == u32::from(VK_BACK) {
            return Some(InputEvent::Backspace { synthetic_tag });
        }

        if self.vk_code == u32::from(VK_ESCAPE) && synthetic_tag.is_none() {
            return Some(InputEvent::EscapePressed);
        }

        self.unicode_char.map(|ch| InputEvent::KeyChar {
            ch,
            now_ms: self.now_ms,
            synthetic_tag,
        })
    }

    /// Returns `true` when `LLKHF_INJECTED` and `dwExtraInfo == SYNTHETIC_EVENT_TAG` identify a
    /// self-injected keystroke from this daemon.
    pub fn is_self_injected(&self) -> bool {
        (self.flags & LLKHF_INJECTED) != 0 && self.extra_info == SYNTHETIC_EVENT_TAG
    }
}

/// Non-blocking enqueue failure returned when offloading from `WH_KEYBOARD_LL`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HookQueueError {
    Full,
    Disconnected,
}

/// Lock-free / non-blocking bounded offloader keeping `WH_KEYBOARD_LL` callbacks well below
/// Windows' ~300 ms low-level hook timeout.
pub struct WindowsHookOffloader {
    tx: SyncSender<RawWinHookEvent>,
    rx: Mutex<Option<Receiver<RawWinHookEvent>>>,
}

impl WindowsHookOffloader {
    pub fn new(capacity: usize) -> Self {
        let bounded = capacity.max(1);
        let (tx, rx) = mpsc::sync_channel(bounded);
        Self {
            tx,
            rx: Mutex::new(Some(rx)),
        }
    }

    /// Enqueues an event without blocking inside the OS hook callback.
    pub fn try_enqueue(&self, event: RawWinHookEvent) -> Result<(), HookQueueError> {
        self.tx.try_send(event).map_err(|err| match err {
            TrySendError::Full(_) => HookQueueError::Full,
            TrySendError::Disconnected(_) => HookQueueError::Disconnected,
        })
    }

    /// Non-blocking dequeue for the worker thread driving `DesktopTriggerHost`.
    pub fn try_dequeue(&self) -> Option<RawWinHookEvent> {
        let guard = self.rx.lock().ok()?;
        guard.as_ref().and_then(|rx| rx.try_recv().ok())
    }

    /// Closes the worker receiver cleanly during daemon shutdown.
    pub fn close_receiver(&self) {
        if let Ok(mut guard) = self.rx.lock() {
            *guard = None;
        }
    }
}

#[derive(Debug, Clone, Default)]
struct WindowsProbeState {
    uia_is_password: bool,
    session_locked: bool,
    foreground_elevated_uipi: bool,
    active_process_name: Option<String>,
}

/// `SecureContextProbe` combining UI Automation `UIA_IsPasswordPropertyId`, WTS session lock,
/// UIPI elevation detection, and foreground process names (`apps/desktop` security blocklist).
#[derive(Debug, Clone, Default)]
pub struct WindowsSecureProbe {
    inner: Arc<Mutex<WindowsProbeState>>,
}

impl WindowsSecureProbe {
    pub fn new(
        uia_is_password: bool,
        session_locked: bool,
        foreground_elevated_uipi: bool,
        active_process_name: Option<String>,
    ) -> Self {
        Self {
            inner: Arc::new(Mutex::new(WindowsProbeState {
                uia_is_password,
                session_locked,
                foreground_elevated_uipi,
                active_process_name,
            })),
        }
    }

    pub fn set_uia_is_password(&self, is_password: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.uia_is_password = is_password;
        }
    }

    pub fn set_session_locked(&self, locked: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.session_locked = locked;
        }
    }

    pub fn set_foreground_elevated_uipi(&self, elevated: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.foreground_elevated_uipi = elevated;
        }
    }

    pub fn set_active_process_name(&self, process_name: Option<String>) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.active_process_name = process_name;
        }
    }

    /// Indicates whether UIPI prevents medium-integrity `SendInput` into the active window.
    pub fn is_foreground_elevated_uipi(&self) -> bool {
        self.inner
            .lock()
            .map(|g| g.foreground_elevated_uipi)
            .unwrap_or(true)
    }
}

impl SecureContextProbe for WindowsSecureProbe {
    fn is_secure_field(&self) -> bool {
        self.inner
            .lock()
            .map(|g| g.uia_is_password || g.foreground_elevated_uipi)
            .unwrap_or(true)
    }

    fn is_screen_locked(&self) -> bool {
        self.inner.lock().map(|g| g.session_locked).unwrap_or(true)
    }

    fn active_app_id(&self) -> Option<String> {
        self.inner
            .lock()
            .ok()
            .and_then(|g| g.active_process_name.clone())
    }
}

/// Execution mode for `WindowsSendInputSink`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WindowsSinkMode {
    RecordedDryRun,
    LiveWin32,
}

/// Recorded Win32 `SendInput` or concealed clipboard operation for verification.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WindowsSyntheticOp {
    InputBatch(Vec<KeybdInputRecord>),
    ConcealedClipboardWrite {
        text: String,
        excluded_formats: Vec<&'static str>,
    },
    ClipboardRestore {
        text: String,
    },
}

#[derive(Debug, Clone, Default)]
struct WindowsClipboardSlot {
    text: Option<String>,
    excluded: bool,
    formats: Vec<&'static str>,
}

/// Windows `SendInput` (`KEYEVENTF_UNICODE`) + Clipboard History suppression `DesktopInputSink`.
#[derive(Debug)]
pub struct WindowsSendInputSink {
    mode: WindowsSinkMode,
    clipboard: WindowsClipboardSlot,
    recorded_ops: Vec<WindowsSyntheticOp>,
}

impl WindowsSendInputSink {
    pub fn new_dry_run() -> Self {
        Self {
            mode: WindowsSinkMode::RecordedDryRun,
            clipboard: WindowsClipboardSlot::default(),
            recorded_ops: Vec::new(),
        }
    }

    pub fn new_live() -> Self {
        Self {
            mode: WindowsSinkMode::LiveWin32,
            clipboard: WindowsClipboardSlot::default(),
            recorded_ops: Vec::new(),
        }
    }

    pub fn with_clipboard(mut self, text: impl Into<String>, excluded: bool) -> Self {
        let formats = if excluded {
            vec![
                WIN_CLIPBOARD_EXCLUDE_MONITOR,
                WIN_CLIPBOARD_HISTORY_FORMAT,
                WIN_CLOUD_CLIPBOARD_FORMAT,
            ]
        } else {
            vec!["CF_UNICODETEXT"]
        };
        self.clipboard = WindowsClipboardSlot {
            text: Some(text.into()),
            excluded,
            formats,
        };
        self
    }

    pub fn set_clipboard(
        &mut self,
        text: Option<String>,
        excluded: bool,
        formats: Vec<&'static str>,
    ) {
        self.clipboard = WindowsClipboardSlot {
            text,
            excluded,
            formats,
        };
    }

    pub fn recorded_ops(&self) -> &[WindowsSyntheticOp] {
        &self.recorded_ops
    }

    pub fn clear_recorded_ops(&mut self) {
        self.recorded_ops.clear();
    }

    pub fn clipboard_text(&self) -> Option<&str> {
        self.clipboard.text.as_deref()
    }

    fn is_clipboard_concealed(&self) -> bool {
        if self.clipboard.excluded {
            return true;
        }
        self.clipboard.formats.iter().any(|fmt| {
            *fmt == WIN_CLIPBOARD_EXCLUDE_MONITOR
                || *fmt == WIN_CLIPBOARD_HISTORY_FORMAT
                || *fmt == WIN_CLOUD_CLIPBOARD_FORMAT
        })
    }

    fn dispatch_batch(&mut self, batch: Vec<KeybdInputRecord>) -> Result<(), DesktopError> {
        if batch.is_empty() {
            return Ok(());
        }
        match self.mode {
            WindowsSinkMode::RecordedDryRun => {
                self.recorded_ops
                    .push(WindowsSyntheticOp::InputBatch(batch));
                Ok(())
            }
            WindowsSinkMode::LiveWin32 => {
                ffi::send_win32_inputs(&batch)?;
                Ok(())
            }
        }
    }
}

impl DesktopInputSink for WindowsSendInputSink {
    fn delete_graphemes(&mut self, count: usize) -> Result<(), DesktopError> {
        let batch =
            WindowsSendInputEncoder::encode_virtual_key_press(VK_BACK, count, SYNTHETIC_EVENT_TAG);
        self.dispatch_batch(batch)
    }

    fn insert_text_keystrokes(&mut self, text: &str) -> Result<(), DesktopError> {
        let batch = WindowsSendInputEncoder::encode_unicode_text(text, SYNTHETIC_EVENT_TAG);
        self.dispatch_batch(batch)
    }

    fn insert_text_via_concealed_clipboard(&mut self, text: &str) -> Result<(), DesktopError> {
        let excluded_formats = vec![
            WIN_CLIPBOARD_EXCLUDE_MONITOR,
            WIN_CLIPBOARD_HISTORY_FORMAT,
            WIN_CLOUD_CLIPBOARD_FORMAT,
        ];
        self.clipboard = WindowsClipboardSlot {
            text: Some(text.to_string()),
            excluded: true,
            formats: excluded_formats.clone(),
        };
        if self.mode == WindowsSinkMode::RecordedDryRun {
            self.recorded_ops
                .push(WindowsSyntheticOp::ConcealedClipboardWrite {
                    text: text.to_string(),
                    excluded_formats,
                });
        }
        let batch = WindowsSendInputEncoder::encode_ctrl_v(SYNTHETIC_EVENT_TAG);
        self.dispatch_batch(batch)
    }

    fn move_cursor_left(&mut self, graphemes: usize) -> Result<(), DesktopError> {
        let batch = WindowsSendInputEncoder::encode_virtual_key_press(
            VK_LEFT,
            graphemes,
            SYNTHETIC_EVENT_TAG,
        );
        self.dispatch_batch(batch)
    }

    fn read_clipboard_if_not_concealed(&mut self) -> Result<Option<String>, DesktopError> {
        if self.is_clipboard_concealed() {
            Ok(None)
        } else {
            Ok(self.clipboard.text.clone())
        }
    }

    fn restore_clipboard(&mut self, previous: &str) -> Result<(), DesktopError> {
        self.clipboard = WindowsClipboardSlot {
            text: Some(previous.to_string()),
            excluded: false,
            formats: vec!["CF_UNICODETEXT"],
        };
        if self.mode == WindowsSinkMode::RecordedDryRun {
            self.recorded_ops
                .push(WindowsSyntheticOp::ClipboardRestore {
                    text: previous.to_string(),
                });
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use text_expander_desktop::driver::{
        DesktopTriggerHost, HostEventOutcome, SYNTHETIC_EVENT_TAG,
    };
    use text_expander_engine::PlatformKind;
    use text_expander_ffi::{FfiCaseMode, FfiSnippet, FfiTriggerBoundary, TextExpanderCore};

    use super::*;

    fn make_snippet(trigger: &str, replacement: &str) -> FfiSnippet {
        FfiSnippet {
            id: None,
            trigger: trigger.to_string(),
            replacement: replacement.to_string(),
            boundary: FfiTriggerBoundary::WordBoundary,
            case_mode: FfiCaseMode::Exact,
            folder: "Windows".to_string(),
            tags: vec![],
            app_exclusions: vec![],
            platform_exclusions: vec![],
            enabled: true,
            deleted: false,
        }
    }

    #[test]
    fn send_input_encoder_preserves_utf16_surrogate_pairs_and_tags() {
        let records = WindowsSendInputEncoder::encode_unicode_text("A🔑", SYNTHETIC_EVENT_TAG);
        // 'A' = 1 UTF-16 unit, '🔑' (U+1F511) = 2 surrogate UTF-16 units -> 3 * 2 = 6 events.
        assert_eq!(records.len(), 6);
        assert_eq!(records[0].scan, 'A' as u16);
        assert_eq!(records[0].flags, KEYEVENTF_UNICODE);
        assert_eq!(records[2].scan, 0xD83D);
        assert_eq!(records[4].scan, 0xDD11);
        assert!(records
            .iter()
            .all(|r| r.vk == 0 && r.extra_info == SYNTHETIC_EVENT_TAG));

        // Verify Win32 `INPUT` struct alignment matches 40 bytes on 64-bit x64/ARM64 targets.
        #[cfg(target_pointer_width = "64")]
        assert_eq!(ffi::win32_input_struct_size(), 40);
    }

    #[test]
    fn hook_offloader_is_non_blocking_and_filters_synthetic_events() {
        let offloader = WindowsHookOffloader::new(2);
        let synthetic_ev = RawWinHookEvent {
            vk_code: 0x41,
            unicode_char: Some('a'),
            flags: LLKHF_INJECTED,
            extra_info: SYNTHETIC_EVENT_TAG,
            now_ms: 100,
        };
        assert!(synthetic_ev.is_self_injected());
        assert_eq!(
            synthetic_ev.to_input_event(),
            Some(InputEvent::KeyChar {
                ch: 'a',
                now_ms: 100,
                synthetic_tag: Some(SYNTHETIC_EVENT_TAG),
            })
        );

        offloader.try_enqueue(synthetic_ev.clone()).unwrap();
        offloader.try_enqueue(synthetic_ev.clone()).unwrap();
        assert_eq!(
            offloader.try_enqueue(synthetic_ev.clone()),
            Err(HookQueueError::Full)
        );
        assert!(offloader.try_dequeue().is_some());
        assert!(offloader.try_dequeue().is_some());
        assert!(offloader.try_dequeue().is_none());

        offloader.close_receiver();
        assert_eq!(
            offloader.try_enqueue(synthetic_ev),
            Err(HookQueueError::Disconnected)
        );
    }

    #[test]
    fn windows_host_end_to_end_uipi_uia_password_and_clipboard_history_suppression() {
        let core = TextExpanderCore::open_in_memory("win-driver-1".to_string()).unwrap();
        core.upsert_snippet(make_snippet(";w", "Win {{clipboard}}"), 100)
            .unwrap();
        core.upsert_snippet(
            make_snippet(";tpl", "Hello from Windows ARM64/x64\nLine 2 $| end"),
            101,
        )
        .unwrap();

        let sink = WindowsSendInputSink::new_dry_run().with_clipboard("CLIP_WIN", false);
        let probe = WindowsSecureProbe::new(false, false, false, Some("notepad.exe".to_string()));
        let mut host =
            DesktopTriggerHost::new(core, PlatformKind::Windows, sink, probe.clone()).unwrap();

        // Synthetic Win32 hook event must immediately be dropped.
        let injected = RawWinHookEvent {
            vk_code: 0x41,
            unicode_char: Some(';'),
            flags: LLKHF_INJECTED,
            extra_info: SYNTHETIC_EVENT_TAG,
            now_ms: 105,
        };
        assert_eq!(
            host.handle_event(injected.to_input_event().unwrap())
                .unwrap(),
            HostEventOutcome::IgnoredSynthetic
        );

        // Short expansion interpolates non-excluded clipboard via KEYEVENTF_UNICODE records.
        for (idx, ch) in ";w ".chars().enumerate() {
            let ev = RawWinHookEvent {
                vk_code: 0,
                unicode_char: Some(ch),
                flags: 0,
                extra_info: 0,
                now_ms: 200 + idx as u64,
            };
            host.handle_event(ev.to_input_event().unwrap()).unwrap();
        }
        assert!(host.sink().recorded_ops().iter().any(|op| {
            matches!(op, WindowsSyntheticOp::InputBatch(batch)
                if batch.iter().all(|r| r.extra_info == SYNTHETIC_EVENT_TAG)
                    && batch.iter().any(|r| r.flags == KEYEVENTF_UNICODE))
        }));

        // Clipboard marked `CanIncludeInClipboardHistory = 0` must not leak into `{{clipboard}}`.
        host.sink_mut().clear_recorded_ops();
        host.sink_mut().set_clipboard(
            Some("SECRET_WIN_PW".to_string()),
            false,
            vec![WIN_CLIPBOARD_HISTORY_FORMAT],
        );
        for (idx, ch) in ";w ".chars().enumerate() {
            let ev = RawWinHookEvent {
                vk_code: 0,
                unicode_char: Some(ch),
                flags: 0,
                extra_info: 0,
                now_ms: 300 + idx as u64,
            };
            host.handle_event(ev.to_input_event().unwrap()).unwrap();
        }
        let saw_secret = host.sink().recorded_ops().iter().any(|op| {
            if let WindowsSyntheticOp::InputBatch(batch) = op {
                let decoded: String = batch
                    .iter()
                    .filter(|r| r.flags == KEYEVENTF_UNICODE)
                    .map(|r| char::from_u32(u32::from(r.scan)).unwrap_or('?'))
                    .collect();
                decoded.contains("SECRET_WIN_PW")
            } else {
                false
            }
        });
        assert!(!saw_secret);

        // Multi-line expansion sets Windows clipboard-history exclusion markers, sends Ctrl+V,
        // restores user clipboard, and moves cursor left past `$|`.
        host.sink_mut().clear_recorded_ops();
        host.sink_mut()
            .set_clipboard(Some("KEEP_WIN".to_string()), false, vec!["CF_UNICODETEXT"]);
        for (idx, ch) in ";tpl ".chars().enumerate() {
            let ev = RawWinHookEvent {
                vk_code: 0,
                unicode_char: Some(ch),
                flags: 0,
                extra_info: 0,
                now_ms: 400 + idx as u64,
            };
            let out = host.handle_event(ev.to_input_event().unwrap()).unwrap();
            if ch == ' ' {
                assert_eq!(
                    out,
                    HostEventOutcome::Expanded {
                        trigger: ";tpl".to_string(),
                        used_clipboard: true,
                        cursor_back_graphemes: 5,
                    }
                );
            }
        }
        let ops = host.sink().recorded_ops();
        assert!(ops.iter().any(|op| matches!(
            op,
            WindowsSyntheticOp::ConcealedClipboardWrite { excluded_formats, .. }
                if excluded_formats.contains(&WIN_CLIPBOARD_EXCLUDE_MONITOR)
                    && excluded_formats.contains(&WIN_CLIPBOARD_HISTORY_FORMAT)
                    && excluded_formats.contains(&WIN_CLOUD_CLIPBOARD_FORMAT)
        )));
        assert!(ops.iter().any(|op| matches!(
            op,
            WindowsSyntheticOp::InputBatch(batch)
                if batch.len() == 4 && batch[0].vk == VK_CONTROL && batch[1].vk == VK_V
        )));
        assert!(ops.iter().any(|op| matches!(
            op,
            WindowsSyntheticOp::InputBatch(batch)
                if batch.len() == 10 && batch.iter().all(|r| r.vk == VK_LEFT)
        )));
        assert_eq!(host.sink().clipboard_text(), Some("KEEP_WIN"));

        // UIA password field, UIPI elevated foreground process, WTS session lock, and
        // `credentialuibroker.exe` all suppress triggers cleanly.
        probe.set_uia_is_password(true);
        let key_ev = RawWinHookEvent {
            vk_code: 0,
            unicode_char: Some(';'),
            flags: 0,
            extra_info: 0,
            now_ms: 500,
        };
        assert_eq!(
            host.handle_event(key_ev.to_input_event().unwrap()).unwrap(),
            HostEventOutcome::Suppressed
        );

        probe.set_uia_is_password(false);
        probe.set_foreground_elevated_uipi(true);
        assert!(probe.is_foreground_elevated_uipi());
        assert_eq!(
            host.handle_event(key_ev.to_input_event().unwrap()).unwrap(),
            HostEventOutcome::Suppressed
        );

        probe.set_foreground_elevated_uipi(false);
        probe.set_session_locked(true);
        assert_eq!(
            host.handle_event(key_ev.to_input_event().unwrap()).unwrap(),
            HostEventOutcome::Suppressed
        );

        probe.set_session_locked(false);
        probe.set_active_process_name(Some("credentialuibroker.exe".to_string()));
        assert_eq!(
            host.handle_event(key_ev.to_input_event().unwrap()).unwrap(),
            HostEventOutcome::Suppressed
        );
    }
}
