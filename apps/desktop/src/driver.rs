use std::sync::{Arc, Mutex};

use text_expander_engine::PlatformKind;
use text_expander_ffi::{FfiPlatformKind, TextExpanderCore};
use unicode_segmentation::UnicodeSegmentation;

use crate::platform::is_blocked_security_app;
use crate::DesktopError;

/// Marker stamped into `CGEventSourceSetUserData` (macOS) and `KEYBDINPUT.dwExtraInfo` (Windows)
/// so native event hooks ignore self-injected synthetic deletions and keystrokes.
pub const SYNTHETIC_EVENT_TAG: u64 = 0x5458_5045_5850_0001;

/// Phrases longer than 25 graphemes (or multi-line) use concealed clipboard paste + restore.
pub const CLIPBOARD_PASTE_THRESHOLD_GRAPHEMES: usize = 25;

/// Abstracts native OS text injection and clipboard preservation across macOS, Windows, Linux, and BSD.
pub trait DesktopInputSink {
    fn delete_graphemes(&mut self, count: usize) -> Result<(), DesktopError>;
    fn insert_text_keystrokes(&mut self, text: &str) -> Result<(), DesktopError>;
    fn insert_text_via_concealed_clipboard(&mut self, text: &str) -> Result<(), DesktopError>;
    fn move_cursor_left(&mut self, graphemes: usize) -> Result<(), DesktopError>;
    fn read_clipboard_if_not_concealed(&mut self) -> Result<Option<String>, DesktopError>;
    fn restore_clipboard(&mut self, previous: &str) -> Result<(), DesktopError>;
}

/// Probes OS focus, password/secure input mode, and screen lock state cleanly without storing PII.
pub trait SecureContextProbe {
    fn is_secure_field(&self) -> bool;
    fn is_screen_locked(&self) -> bool;
    fn active_app_id(&self) -> Option<String>;
}

/// Normalized host input event passed into `DesktopTriggerHost::handle_event`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InputEvent {
    KeyChar {
        ch: char,
        now_ms: u64,
        synthetic_tag: Option<u64>,
    },
    Backspace {
        synthetic_tag: Option<u64>,
    },
    FocusChanged {
        app_id: Option<String>,
    },
    SecureFieldChanged(bool),
    ScreenLocked(bool),
    EscapePressed,
    MouseClicked,
}

/// Outcome returned by `DesktopTriggerHost::handle_event`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HostEventOutcome {
    IgnoredSynthetic,
    Suppressed,
    NoMatch,
    Expanded {
        trigger: String,
        used_clipboard: bool,
        cursor_back_graphemes: usize,
    },
    Undone {
        restore_text: String,
    },
    ContextReset,
}

/// Cross-platform desktop trigger host binding `TextExpanderCore` (`core/ffi`) to an OS sink and probe.
pub struct DesktopTriggerHost<S, P> {
    core: Arc<TextExpanderCore>,
    platform: PlatformKind,
    sink: S,
    probe: P,
    date_str: String,
    time_str: String,
}

impl<S: DesktopInputSink, P: SecureContextProbe> DesktopTriggerHost<S, P> {
    pub fn new(
        core: Arc<TextExpanderCore>,
        platform: PlatformKind,
        sink: S,
        probe: P,
    ) -> Result<Self, DesktopError> {
        core.set_active_platform(FfiPlatformKind::from(platform))?;
        Ok(Self {
            core,
            platform,
            sink,
            probe,
            date_str: "2026-12-04".to_string(),
            time_str: "12:00".to_string(),
        })
    }

    pub fn set_clock_strings(&mut self, date_str: impl Into<String>, time_str: impl Into<String>) {
        self.date_str = date_str.into();
        self.time_str = time_str.into();
    }

    pub fn sink(&self) -> &S {
        &self.sink
    }

    pub fn sink_mut(&mut self) -> &mut S {
        &mut self.sink
    }

    pub fn probe(&self) -> &P {
        &self.probe
    }

    pub fn probe_mut(&mut self) -> &mut P {
        &mut self.probe
    }

    pub fn handle_event(&mut self, event: InputEvent) -> Result<HostEventOutcome, DesktopError> {
        match event {
            InputEvent::KeyChar {
                synthetic_tag: Some(SYNTHETIC_EVENT_TAG),
                ..
            }
            | InputEvent::Backspace {
                synthetic_tag: Some(SYNTHETIC_EVENT_TAG),
            } => Ok(HostEventOutcome::IgnoredSynthetic),

            InputEvent::FocusChanged { app_id } => {
                let blocked = app_id
                    .as_deref()
                    .is_some_and(|id| is_blocked_security_app(id, self.platform));
                self.core.set_active_app(app_id)?;
                self.core.set_secure_field(blocked)?;
                self.core.reset_context()?;
                Ok(HostEventOutcome::ContextReset)
            }

            InputEvent::SecureFieldChanged(secure) => {
                self.core.set_secure_field(secure)?;
                if secure {
                    self.core.reset_context()?;
                }
                Ok(HostEventOutcome::ContextReset)
            }

            InputEvent::ScreenLocked(locked) => {
                self.core.set_paused(locked)?;
                if locked {
                    self.core.reset_context()?;
                }
                Ok(HostEventOutcome::ContextReset)
            }

            InputEvent::EscapePressed | InputEvent::MouseClicked => {
                self.core.reset_context()?;
                Ok(HostEventOutcome::ContextReset)
            }

            InputEvent::Backspace { .. } => {
                if self.is_currently_suppressed() {
                    self.core.reset_context()?;
                    return Ok(HostEventOutcome::Suppressed);
                }
                let Some(undo) = self.core.process_backspace()? else {
                    return Ok(HostEventOutcome::NoMatch);
                };
                self.sink.delete_graphemes(undo.delete_graphemes as usize)?;
                self.sink.insert_text_keystrokes(&undo.restore_text)?;
                Ok(HostEventOutcome::Undone {
                    restore_text: undo.restore_text,
                })
            }

            InputEvent::KeyChar { ch, now_ms, .. } => {
                if self.is_currently_suppressed() {
                    self.core.set_secure_field(true)?;
                    self.core.reset_context()?;
                    return Ok(HostEventOutcome::Suppressed);
                }
                self.core.set_secure_field(false)?;

                let clipboard_snapshot = self.sink.read_clipboard_if_not_concealed()?;
                let expansion = self.core.process_char(
                    ch.to_string(),
                    now_ms,
                    self.date_str.clone(),
                    self.time_str.clone(),
                    clipboard_snapshot.clone(),
                )?;

                let Some(action) = expansion else {
                    return Ok(HostEventOutcome::NoMatch);
                };

                self.sink
                    .delete_graphemes(action.delete_graphemes as usize)?;

                let grapheme_len = action.insert_text.graphemes(true).count();
                let use_clipboard = grapheme_len > CLIPBOARD_PASTE_THRESHOLD_GRAPHEMES
                    || action.insert_text.contains('\n');

                if use_clipboard {
                    self.sink
                        .insert_text_via_concealed_clipboard(&action.insert_text)?;
                    if let Some(prev) = clipboard_snapshot.as_deref() {
                        self.sink.restore_clipboard(prev)?;
                    }
                } else {
                    self.sink.insert_text_keystrokes(&action.insert_text)?;
                }

                let cursor_back = action.cursor_back_graphemes as usize;
                if cursor_back > 0 {
                    self.sink.move_cursor_left(cursor_back)?;
                }

                Ok(HostEventOutcome::Expanded {
                    trigger: action.trigger,
                    used_clipboard: use_clipboard,
                    cursor_back_graphemes: cursor_back,
                })
            }
        }
    }

    fn is_currently_suppressed(&self) -> bool {
        if self.probe.is_secure_field() || self.probe.is_screen_locked() {
            return true;
        }
        self.probe
            .active_app_id()
            .as_deref()
            .is_some_and(|app| is_blocked_security_app(app, self.platform))
    }
}

/// Deterministic in-memory desktop sink for unit tests and `--ipc-selftest`.
#[derive(Debug, Default)]
pub struct SimulatedDesktopSink {
    pub typed_buffer: String,
    pub caret_grapheme: usize,
    pub clipboard: Option<String>,
    pub clipboard_concealed: bool,
    pub concealed_clipboard_writes: Vec<String>,
    pub restored_clipboards: Vec<String>,
}

impl SimulatedDesktopSink {
    pub fn with_clipboard(text: impl Into<String>, concealed: bool) -> Self {
        Self {
            clipboard: Some(text.into()),
            clipboard_concealed: concealed,
            ..Self::default()
        }
    }

    pub fn push_user_char(&mut self, ch: char) {
        let insert_idx;
        let left;
        let right;
        {
            let graphemes: Vec<&str> = self.typed_buffer.graphemes(true).collect();
            insert_idx = self.caret_grapheme.min(graphemes.len());
            left = graphemes[..insert_idx].concat();
            right = graphemes[insert_idx..].concat();
        }
        let ch_str = ch.to_string();
        self.typed_buffer = format!("{left}{ch_str}{right}");
        self.caret_grapheme = insert_idx + 1;
    }

    pub fn simulate_backspace(&mut self) {
        if self.caret_grapheme == 0 {
            return;
        }
        let graphemes: Vec<&str> = self.typed_buffer.graphemes(true).collect();
        let idx = self.caret_grapheme.min(graphemes.len());
        let left: String = graphemes[..idx - 1].concat();
        let right: String = graphemes[idx..].concat();
        self.typed_buffer = format!("{left}{right}");
        self.caret_grapheme = idx - 1;
    }

    fn splice_insert(&mut self, text: &str) {
        let graphemes: Vec<&str> = self.typed_buffer.graphemes(true).collect();
        let idx = self.caret_grapheme.min(graphemes.len());
        let left: String = graphemes[..idx].concat();
        let right: String = graphemes[idx..].concat();
        let added = text.graphemes(true).count();
        self.typed_buffer = format!("{left}{text}{right}");
        self.caret_grapheme = idx + added;
    }
}

impl DesktopInputSink for SimulatedDesktopSink {
    fn delete_graphemes(&mut self, count: usize) -> Result<(), DesktopError> {
        let graphemes: Vec<&str> = self.typed_buffer.graphemes(true).collect();
        let idx = self.caret_grapheme.min(graphemes.len());
        let keep_left = idx.saturating_sub(count);
        let left: String = graphemes[..keep_left].concat();
        let right: String = graphemes[idx..].concat();
        self.typed_buffer = format!("{left}{right}");
        self.caret_grapheme = keep_left;
        Ok(())
    }

    fn insert_text_keystrokes(&mut self, text: &str) -> Result<(), DesktopError> {
        self.splice_insert(text);
        Ok(())
    }

    fn insert_text_via_concealed_clipboard(&mut self, text: &str) -> Result<(), DesktopError> {
        self.concealed_clipboard_writes.push(text.to_string());
        self.clipboard = Some(text.to_string());
        self.clipboard_concealed = true;
        self.splice_insert(text);
        Ok(())
    }

    fn move_cursor_left(&mut self, graphemes: usize) -> Result<(), DesktopError> {
        self.caret_grapheme = self.caret_grapheme.saturating_sub(graphemes);
        Ok(())
    }

    fn read_clipboard_if_not_concealed(&mut self) -> Result<Option<String>, DesktopError> {
        if self.clipboard_concealed {
            Ok(None)
        } else {
            Ok(self.clipboard.clone())
        }
    }

    fn restore_clipboard(&mut self, previous: &str) -> Result<(), DesktopError> {
        self.clipboard = Some(previous.to_string());
        self.clipboard_concealed = false;
        self.restored_clipboards.push(previous.to_string());
        Ok(())
    }
}

/// Configurable mock OS security/focus probe for testing without host Accessibility permissions.
#[derive(Debug, Clone, Default)]
pub struct MockSecureProbe {
    inner: Arc<Mutex<(bool, bool, Option<String>)>>,
}

impl MockSecureProbe {
    pub fn new(secure_field: bool, screen_locked: bool, active_app: Option<String>) -> Self {
        Self {
            inner: Arc::new(Mutex::new((secure_field, screen_locked, active_app))),
        }
    }

    pub fn set_secure_field(&self, secure: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.0 = secure;
        }
    }

    pub fn set_screen_locked(&self, locked: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.1 = locked;
        }
    }

    pub fn set_active_app(&self, app_id: Option<String>) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.2 = app_id;
        }
    }
}

impl SecureContextProbe for MockSecureProbe {
    fn is_secure_field(&self) -> bool {
        self.inner.lock().map(|g| g.0).unwrap_or(true)
    }

    fn is_screen_locked(&self) -> bool {
        self.inner.lock().map(|g| g.1).unwrap_or(true)
    }

    fn active_app_id(&self) -> Option<String> {
        self.inner.lock().ok().and_then(|g| g.2.clone())
    }
}
