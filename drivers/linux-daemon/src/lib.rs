#[cfg(target_os = "linux")]
pub mod evdev_linux;

use std::sync::{Arc, Mutex};

use serde::Serialize;
use text_expander_desktop::driver::{DesktopInputSink, SecureContextProbe};
use text_expander_desktop::DesktopError;

/// Freedesktop / KDE Wayland MIME marker signaling secret clipboard contents.
pub const UNIX_CONCEALED_CLIPBOARD_MIME: &str = "x-kde-passwordManagerHint";
/// Value paired with `UNIX_CONCEALED_CLIPBOARD_MIME` when suppressing clipboard history.
pub const UNIX_CONCEALED_CLIPBOARD_VALUE: &str = "secret";
/// D-Bus service name observed to pause expansion on screen lock.
pub const FREE_DESKTOP_SCREENSAVER_BUS: &str = "org.freedesktop.ScreenSaver";
/// systemd-logind D-Bus service name for `Lock` / `Unlock` session transitions.
pub const LOGIND_MANAGER_BUS: &str = "org.freedesktop.login1";
/// XDG Desktop Portal interface preferred under Wayland desktops.
pub const PORTAL_REMOTE_DESKTOP_IFACE: &str = "org.freedesktop.portal.RemoteDesktop";

/// Snapshot of Wayland/X11/SteamOS/portal environment signals used to select a Unix driver.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct UnixEnvSnapshot {
    pub wayland_display: Option<String>,
    pub x11_display: Option<String>,
    pub xdg_session_type: Option<String>,
    pub gamescope_wayland_display: Option<String>,
    pub steam_gamepad_ui: bool,
    pub portal_libei_available: bool,
    pub uinput_accessible: bool,
}

impl UnixEnvSnapshot {
    /// Captures display, SteamOS Gamescope, portal, and Linux uinput signals from the host
    /// environment without mutating permissions or connecting to sockets.
    pub fn from_host_env() -> Self {
        let wayland_display = non_empty_env("WAYLAND_DISPLAY");
        let x11_display = non_empty_env("DISPLAY");
        let xdg_session_type = non_empty_env("XDG_SESSION_TYPE");
        let gamescope_wayland_display = non_empty_env("GAMESCOPE_WAYLAND_DISPLAY");
        let steam_gamepad_ui = std::env::var_os("SteamGamepadUI")
            .is_some_and(|val| val == "1" || val.eq_ignore_ascii_case("true"));
        let dbus_session = non_empty_env("DBUS_SESSION_BUS_ADDRESS");
        let portal_libei_available = wayland_display.is_some() && dbus_session.is_some();

        #[cfg(target_os = "linux")]
        let uinput_accessible = evdev_linux::uinput_device_exists();
        #[cfg(not(target_os = "linux"))]
        let uinput_accessible = false;

        Self {
            wayland_display,
            x11_display,
            xdg_session_type,
            gamescope_wayland_display,
            steam_gamepad_ui,
            portal_libei_available,
            uinput_accessible,
        }
    }
}

fn non_empty_env(name: &str) -> Option<String> {
    std::env::var(name)
        .ok()
        .filter(|val| !val.trim().is_empty())
}

/// Active display/input backend selected for Linux, SteamOS Desktop Mode, FreeBSD, or OpenBSD.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum UnixSessionBackend {
    WaylandPortalLibei,
    X11XTest,
    LinuxEvdevUinput,
    SteamOsGamingModeBlocked,
    HeadlessUnavailable,
}

/// Selects the safest, portal-first Unix input backend for `target_os`.
///
/// Linux kernel-specific `LinuxEvdevUinput` is only ever chosen when `target_os == "linux"`,
/// keeping FreeBSD / OpenBSD targets (`PlatformKind::Bsd`) strictly on Wayland portal or X11.
pub fn select_unix_backend(env: &UnixEnvSnapshot, target_os: &str) -> UnixSessionBackend {
    let has_gamescope = env
        .gamescope_wayland_display
        .as_deref()
        .is_some_and(|val| !val.trim().is_empty());
    if env.steam_gamepad_ui || has_gamescope {
        return UnixSessionBackend::SteamOsGamingModeBlocked;
    }

    let is_wayland = env
        .wayland_display
        .as_deref()
        .is_some_and(|val| !val.trim().is_empty())
        || env
            .xdg_session_type
            .as_deref()
            .is_some_and(|val| val.eq_ignore_ascii_case("wayland"));

    if is_wayland {
        if env.portal_libei_available || matches!(target_os, "freebsd" | "openbsd" | "netbsd") {
            return UnixSessionBackend::WaylandPortalLibei;
        }
        if target_os == "linux" && env.uinput_accessible {
            return UnixSessionBackend::LinuxEvdevUinput;
        }
        if env
            .x11_display
            .as_deref()
            .is_some_and(|val| !val.trim().is_empty())
        {
            return UnixSessionBackend::X11XTest;
        }
        return UnixSessionBackend::HeadlessUnavailable;
    }

    let is_x11 = env
        .x11_display
        .as_deref()
        .is_some_and(|val| !val.trim().is_empty())
        || env
            .xdg_session_type
            .as_deref()
            .is_some_and(|val| val.eq_ignore_ascii_case("x11"));
    if is_x11 {
        return UnixSessionBackend::X11XTest;
    }

    if target_os == "linux" && env.uinput_accessible {
        return UnixSessionBackend::LinuxEvdevUinput;
    }

    UnixSessionBackend::HeadlessUnavailable
}

#[derive(Debug, Clone, Default)]
struct UnixProbeState {
    secure_field: bool,
    screensaver_active: bool,
    logind_locked: bool,
    steamos_gaming_mode: bool,
    active_app_id: Option<String>,
}

/// `SecureContextProbe` for Linux/BSD monitoring screen locks (`org.freedesktop.ScreenSaver`,
/// `org.freedesktop.login1`), SteamOS Gaming Mode, and GNOME/KDE security apps.
#[derive(Debug, Clone, Default)]
pub struct UnixSecureProbe {
    inner: Arc<Mutex<UnixProbeState>>,
}

impl UnixSecureProbe {
    pub fn new(
        secure_field: bool,
        screensaver_active: bool,
        logind_locked: bool,
        steamos_gaming_mode: bool,
        active_app_id: Option<String>,
    ) -> Self {
        Self {
            inner: Arc::new(Mutex::new(UnixProbeState {
                secure_field,
                screensaver_active,
                logind_locked,
                steamos_gaming_mode,
                active_app_id,
            })),
        }
    }

    pub fn set_secure_field(&self, secure: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.secure_field = secure;
        }
    }

    pub fn set_screensaver_active(&self, active: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.screensaver_active = active;
        }
    }

    pub fn set_logind_locked(&self, locked: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.logind_locked = locked;
        }
    }

    pub fn set_steamos_gaming_mode(&self, gaming_mode: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.steamos_gaming_mode = gaming_mode;
        }
    }

    pub fn set_active_app_id(&self, app_id: Option<String>) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.active_app_id = app_id;
        }
    }
}

impl SecureContextProbe for UnixSecureProbe {
    fn is_secure_field(&self) -> bool {
        self.inner.lock().map(|g| g.secure_field).unwrap_or(true)
    }

    fn is_screen_locked(&self) -> bool {
        self.inner
            .lock()
            .map(|g| g.screensaver_active || g.logind_locked || g.steamos_gaming_mode)
            .unwrap_or(true)
    }

    fn active_app_id(&self) -> Option<String> {
        self.inner.lock().ok().and_then(|g| g.active_app_id.clone())
    }
}

/// Recorded synthetic operation dispatched through a Unix desktop session backend.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UnixInjectOp {
    Backspace {
        count: usize,
        backend: UnixSessionBackend,
    },
    TypeUnicode {
        text: String,
        backend: UnixSessionBackend,
    },
    ConcealedClipboardPaste {
        text: String,
        mime_type: &'static str,
        mime_value: &'static str,
        backend: UnixSessionBackend,
    },
    MoveLeft {
        graphemes: usize,
        backend: UnixSessionBackend,
    },
    RestoreClipboard {
        text: String,
    },
}

/// Wayland Portal/EIS + X11 `XTest` + Linux `uinput` implementation of `DesktopInputSink`.
#[derive(Debug)]
pub struct UnixPortalSink {
    backend: UnixSessionBackend,
    clipboard: Option<String>,
    clipboard_mime_hint: Option<(&'static str, &'static str)>,
    recorded_ops: Vec<UnixInjectOp>,
}

impl UnixPortalSink {
    pub fn new(backend: UnixSessionBackend) -> Self {
        Self {
            backend,
            clipboard: None,
            clipboard_mime_hint: None,
            recorded_ops: Vec::new(),
        }
    }

    pub fn with_clipboard(mut self, text: impl Into<String>, concealed: bool) -> Self {
        self.clipboard = Some(text.into());
        self.clipboard_mime_hint = concealed.then_some((
            UNIX_CONCEALED_CLIPBOARD_MIME,
            UNIX_CONCEALED_CLIPBOARD_VALUE,
        ));
        self
    }

    pub fn set_backend(&mut self, backend: UnixSessionBackend) {
        self.backend = backend;
    }

    pub fn backend(&self) -> UnixSessionBackend {
        self.backend
    }

    pub fn set_clipboard(
        &mut self,
        text: Option<String>,
        mime_hint: Option<(&'static str, &'static str)>,
    ) {
        self.clipboard = text;
        self.clipboard_mime_hint = mime_hint;
    }

    pub fn recorded_ops(&self) -> &[UnixInjectOp] {
        &self.recorded_ops
    }

    pub fn clear_recorded_ops(&mut self) {
        self.recorded_ops.clear();
    }

    pub fn clipboard_text(&self) -> Option<&str> {
        self.clipboard.as_deref()
    }

    fn is_clipboard_concealed(&self) -> bool {
        matches!(
            self.clipboard_mime_hint,
            Some((UNIX_CONCEALED_CLIPBOARD_MIME, _))
        )
    }

    fn ensure_writable_backend(&self) -> Result<UnixSessionBackend, DesktopError> {
        match self.backend {
            UnixSessionBackend::SteamOsGamingModeBlocked => Err(DesktopError::Driver(
                "SteamOS Gamescope Gaming Mode isolates input via Steam overlay keyboard"
                    .to_string(),
            )),
            UnixSessionBackend::HeadlessUnavailable => Err(DesktopError::Driver(
                "No Wayland portal, X11 display, or accessible /dev/uinput backend is active"
                    .to_string(),
            )),
            other => Ok(other),
        }
    }
}

impl DesktopInputSink for UnixPortalSink {
    fn delete_graphemes(&mut self, count: usize) -> Result<(), DesktopError> {
        let backend = self.ensure_writable_backend()?;
        self.recorded_ops
            .push(UnixInjectOp::Backspace { count, backend });
        Ok(())
    }

    fn insert_text_keystrokes(&mut self, text: &str) -> Result<(), DesktopError> {
        let backend = self.ensure_writable_backend()?;
        self.recorded_ops.push(UnixInjectOp::TypeUnicode {
            text: text.to_string(),
            backend,
        });
        Ok(())
    }

    fn insert_text_via_concealed_clipboard(&mut self, text: &str) -> Result<(), DesktopError> {
        let backend = self.ensure_writable_backend()?;
        self.clipboard = Some(text.to_string());
        self.clipboard_mime_hint = Some((
            UNIX_CONCEALED_CLIPBOARD_MIME,
            UNIX_CONCEALED_CLIPBOARD_VALUE,
        ));
        self.recorded_ops
            .push(UnixInjectOp::ConcealedClipboardPaste {
                text: text.to_string(),
                mime_type: UNIX_CONCEALED_CLIPBOARD_MIME,
                mime_value: UNIX_CONCEALED_CLIPBOARD_VALUE,
                backend,
            });
        Ok(())
    }

    fn move_cursor_left(&mut self, graphemes: usize) -> Result<(), DesktopError> {
        let backend = self.ensure_writable_backend()?;
        self.recorded_ops
            .push(UnixInjectOp::MoveLeft { graphemes, backend });
        Ok(())
    }

    fn read_clipboard_if_not_concealed(&mut self) -> Result<Option<String>, DesktopError> {
        if self.is_clipboard_concealed() {
            Ok(None)
        } else {
            Ok(self.clipboard.clone())
        }
    }

    fn restore_clipboard(&mut self, previous: &str) -> Result<(), DesktopError> {
        self.clipboard = Some(previous.to_string());
        self.clipboard_mime_hint = None;
        self.recorded_ops.push(UnixInjectOp::RestoreClipboard {
            text: previous.to_string(),
        });
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use text_expander_desktop::driver::{DesktopTriggerHost, HostEventOutcome, InputEvent};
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
            folder: "Unix".to_string(),
            tags: vec![],
            app_exclusions: vec![],
            platform_exclusions: vec![],
            enabled: true,
            deleted: false,
        }
    }

    #[test]
    fn unix_backend_selection_covers_wayland_x11_steamos_and_bsd() {
        // Wayland + portal/libei wins on modern Linux desktops and SteamOS Desktop Mode.
        let steamos_desktop = UnixEnvSnapshot {
            wayland_display: Some("wayland-0".to_string()),
            xdg_session_type: Some("wayland".to_string()),
            portal_libei_available: true,
            uinput_accessible: true,
            ..UnixEnvSnapshot::default()
        };
        assert_eq!(
            select_unix_backend(&steamos_desktop, "linux"),
            UnixSessionBackend::WaylandPortalLibei
        );

        // SteamOS Gamescope Gaming Mode blocks third-party background expansion.
        let steamos_gaming = UnixEnvSnapshot {
            gamescope_wayland_display: Some("gamescope-0".to_string()),
            steam_gamepad_ui: true,
            wayland_display: Some("wayland-0".to_string()),
            portal_libei_available: true,
            uinput_accessible: true,
            ..UnixEnvSnapshot::default()
        };
        assert_eq!(
            select_unix_backend(&steamos_gaming, "linux"),
            UnixSessionBackend::SteamOsGamingModeBlocked
        );

        // Linux without portal falls back cleanly to /dev/uinput on Wayland.
        let wayland_uinput_fallback = UnixEnvSnapshot {
            wayland_display: Some("wayland-0".to_string()),
            xdg_session_type: Some("wayland".to_string()),
            portal_libei_available: false,
            uinput_accessible: true,
            ..UnixEnvSnapshot::default()
        };
        assert_eq!(
            select_unix_backend(&wayland_uinput_fallback, "linux"),
            UnixSessionBackend::LinuxEvdevUinput
        );

        // FreeBSD / OpenBSD MUST never choose Linux-only `LinuxEvdevUinput`, even if flags were set.
        assert_eq!(
            select_unix_backend(&wayland_uinput_fallback, "freebsd"),
            UnixSessionBackend::WaylandPortalLibei
        );
        let bsd_x11 = UnixEnvSnapshot {
            x11_display: Some(":0".to_string()),
            xdg_session_type: Some("x11".to_string()),
            uinput_accessible: true,
            ..UnixEnvSnapshot::default()
        };
        assert_eq!(
            select_unix_backend(&bsd_x11, "openbsd"),
            UnixSessionBackend::X11XTest
        );
        let bsd_headless = UnixEnvSnapshot {
            uinput_accessible: true,
            ..UnixEnvSnapshot::default()
        };
        assert_eq!(
            select_unix_backend(&bsd_headless, "freebsd"),
            UnixSessionBackend::HeadlessUnavailable
        );

        // Host probe smoke check must not panic.
        let _ = UnixEnvSnapshot::from_host_env();
    }

    #[test]
    fn unix_host_end_to_end_concealed_clipboard_screen_lock_and_bsd_support() {
        let core = TextExpanderCore::open_in_memory("unix-driver-1".to_string()).unwrap();
        core.upsert_snippet(make_snippet(";lnx", "Unix {{clipboard}}"), 100)
            .unwrap();
        core.upsert_snippet(
            make_snippet(";multi", "First line on Wayland/BSD\nSecond $| line"),
            101,
        )
        .unwrap();

        let sink = UnixPortalSink::new(UnixSessionBackend::WaylandPortalLibei)
            .with_clipboard("UNIX_CLIP", false);
        let probe = UnixSecureProbe::new(false, false, false, false, Some("kitty".to_string()));
        let mut host =
            DesktopTriggerHost::new(core, PlatformKind::Linux, sink, probe.clone()).unwrap();

        // Short expansion interpolates plaintext clipboard on Wayland portal/libei.
        for (idx, ch) in ";lnx ".chars().enumerate() {
            host.handle_event(InputEvent::KeyChar {
                ch,
                now_ms: 200 + idx as u64,
                synthetic_tag: None,
            })
            .unwrap();
        }
        assert!(host.sink().recorded_ops().iter().any(|op| matches!(
            op,
            UnixInjectOp::TypeUnicode {
                text,
                backend: UnixSessionBackend::WaylandPortalLibei,
            } if text == "Unix UNIX_CLIP "
        )));

        // Immediate Backspace undoes cleanly right after expansion.
        assert_eq!(
            host.handle_event(InputEvent::Backspace {
                synthetic_tag: None,
            })
            .unwrap(),
            HostEventOutcome::Undone {
                restore_text: ";lnx ".to_string(),
            }
        );
        host.handle_event(InputEvent::EscapePressed).unwrap();

        // Concealed `x-kde-passwordManagerHint=secret` clipboard must NOT leak into `{{clipboard}}`.
        host.sink_mut().clear_recorded_ops();
        host.sink_mut().set_clipboard(
            Some("SECRET_LINUX_PW".to_string()),
            Some((
                UNIX_CONCEALED_CLIPBOARD_MIME,
                UNIX_CONCEALED_CLIPBOARD_VALUE,
            )),
        );
        for (idx, ch) in ";lnx ".chars().enumerate() {
            host.handle_event(InputEvent::KeyChar {
                ch,
                now_ms: 300 + idx as u64,
                synthetic_tag: None,
            })
            .unwrap();
        }
        assert!(host.sink().recorded_ops().iter().any(|op| matches!(
            op,
            UnixInjectOp::TypeUnicode { text, .. } if text == "Unix  "
        )));

        // Multi-line expansion uses `x-kde-passwordManagerHint=secret`, restores clipboard,
        // and moves caret left past `$|`.
        host.sink_mut().clear_recorded_ops();
        host.sink_mut()
            .set_clipboard(Some("USER_ORIG".to_string()), None);
        for (idx, ch) in ";multi ".chars().enumerate() {
            let outcome = host
                .handle_event(InputEvent::KeyChar {
                    ch,
                    now_ms: 400 + idx as u64,
                    synthetic_tag: None,
                })
                .unwrap();
            if ch == ' ' {
                assert_eq!(
                    outcome,
                    HostEventOutcome::Expanded {
                        trigger: ";multi".to_string(),
                        used_clipboard: true,
                        cursor_back_graphemes: 6,
                    }
                );
            }
        }
        assert!(host.sink().recorded_ops().iter().any(|op| matches!(
            op,
            UnixInjectOp::ConcealedClipboardPaste {
                mime_type: UNIX_CONCEALED_CLIPBOARD_MIME,
                mime_value: UNIX_CONCEALED_CLIPBOARD_VALUE,
                ..
            }
        )));
        assert!(host
            .sink()
            .recorded_ops()
            .iter()
            .any(|op| matches!(op, UnixInjectOp::MoveLeft { graphemes: 6, .. })));
        assert_eq!(host.sink().clipboard_text(), Some("USER_ORIG"));

        // FreeBSD `PlatformKind::Bsd` runs cleanly on `X11XTest` and blocks `org.gnome.seahorse` & `pinentry`.
        let bsd_core = TextExpanderCore::open_in_memory("bsd-driver-1".to_string()).unwrap();
        bsd_core
            .upsert_snippet(make_snippet(";bsd", "FreeBSD XTest OK"), 100)
            .unwrap();
        let bsd_sink = UnixPortalSink::new(UnixSessionBackend::X11XTest);
        let bsd_probe =
            UnixSecureProbe::new(false, false, false, false, Some("alacritty".to_string()));
        let mut bsd_host =
            DesktopTriggerHost::new(bsd_core, PlatformKind::Bsd, bsd_sink, bsd_probe.clone())
                .unwrap();
        for (idx, ch) in ";bsd ".chars().enumerate() {
            bsd_host
                .handle_event(InputEvent::KeyChar {
                    ch,
                    now_ms: 500 + idx as u64,
                    synthetic_tag: None,
                })
                .unwrap();
        }
        assert!(bsd_host.sink().recorded_ops().iter().any(|op| matches!(
            op,
            UnixInjectOp::TypeUnicode {
                text,
                backend: UnixSessionBackend::X11XTest,
            } if text == "FreeBSD XTest OK "
        )));

        // ScreenSaver, logind lock, SteamOS Gaming Mode, `org.gnome.seahorse`, and `pinentry` suppress triggers.
        assert!(FREE_DESKTOP_SCREENSAVER_BUS == "org.freedesktop.ScreenSaver");
        assert!(LOGIND_MANAGER_BUS == "org.freedesktop.login1");
        assert!(PORTAL_REMOTE_DESKTOP_IFACE == "org.freedesktop.portal.RemoteDesktop");

        bsd_probe.set_screensaver_active(true);
        assert_eq!(
            bsd_host
                .handle_event(InputEvent::KeyChar {
                    ch: ';',
                    now_ms: 600,
                    synthetic_tag: None,
                })
                .unwrap(),
            HostEventOutcome::Suppressed
        );
        bsd_probe.set_screensaver_active(false);
        bsd_probe.set_logind_locked(true);
        assert_eq!(
            bsd_host
                .handle_event(InputEvent::KeyChar {
                    ch: ';',
                    now_ms: 610,
                    synthetic_tag: None,
                })
                .unwrap(),
            HostEventOutcome::Suppressed
        );
        bsd_probe.set_logind_locked(false);
        bsd_probe.set_active_app_id(Some("pinentry".to_string()));
        assert_eq!(
            bsd_host
                .handle_event(InputEvent::KeyChar {
                    ch: ';',
                    now_ms: 620,
                    synthetic_tag: None,
                })
                .unwrap(),
            HostEventOutcome::Suppressed
        );
        bsd_probe.set_active_app_id(Some("org.gnome.seahorse".to_string()));
        assert_eq!(
            bsd_host
                .handle_event(InputEvent::KeyChar {
                    ch: ';',
                    now_ms: 630,
                    synthetic_tag: None,
                })
                .unwrap(),
            HostEventOutcome::Suppressed
        );

        // Direct sink injection in SteamOS Gaming Mode returns an explicit driver error.
        let mut blocked_sink = UnixPortalSink::new(UnixSessionBackend::SteamOsGamingModeBlocked);
        assert_eq!(
            blocked_sink.backend(),
            UnixSessionBackend::SteamOsGamingModeBlocked
        );
        let err = blocked_sink.insert_text_keystrokes("x").unwrap_err();
        assert!(err.to_string().contains("SteamOS Gamescope Gaming Mode"));
    }
}
