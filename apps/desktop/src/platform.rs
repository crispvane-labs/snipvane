use serde::Serialize;
use text_expander_engine::PlatformKind;

/// Host platform capabilities detected without mutating OS Accessibility or registry state.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DesktopHostCapabilities {
    pub platform: String,
    pub arch: String,
    pub input_driver_strategy: &'static str,
    pub clipboard_concealment_marker: &'static str,
    pub keychain_backend: &'static str,
    pub steamos_gaming_mode_active: bool,
}

/// Detects the current desktop operating system mapped onto `PlatformKind`.
pub fn detect_host_platform() -> PlatformKind {
    match std::env::consts::OS {
        "macos" => PlatformKind::MacOs,
        "windows" => PlatformKind::Windows,
        "linux" => PlatformKind::Linux,
        "freebsd" | "openbsd" | "netbsd" => PlatformKind::Bsd,
        _ => PlatformKind::Unknown,
    }
}

/// Returns `true` when SteamOS Gamescope Gaming Mode environment variables are active,
/// where third-party virtual keyboards are isolated by the Steam overlay.
pub fn is_steamos_gaming_mode() -> bool {
    let has_gamescope =
        std::env::var_os("GAMESCOPE_WAYLAND_DISPLAY").is_some_and(|v| !v.is_empty());
    let has_gamepad_ui = std::env::var_os("SteamGamepadUI")
        .is_some_and(|v| v == "1" || v.eq_ignore_ascii_case("true"));
    has_gamescope || has_gamepad_ui
}

/// Inspects current desktop host capabilities and recommended native security/driver adapters.
pub fn inspect_host_capabilities() -> DesktopHostCapabilities {
    let platform = detect_host_platform();
    let (strategy, concealment, keychain) = match platform {
        PlatformKind::MacOs => (
            "CGEventTap (kCGSessionEventTap) + IsSecureEventInputEnabled()",
            "org.nspasteboard.ConcealedType",
            "macOS Keychain Services",
        ),
        PlatformKind::Windows => (
            "WH_KEYBOARD_LL + UIA_IsPasswordPropertyId / SendInput",
            "ExcludeClipboardContentFromMonitorProcessing + CanIncludeInClipboardHistory=0",
            "Windows Credential Manager / DPAPI",
        ),
        PlatformKind::Linux => (
            "Wayland portal/libei/zwp_input_method_v2 + Linux evdev/uinput / X11 fallback",
            "x-kde-passwordManagerHint=secret",
            "Secret Service API (libsecret / GNOME Keyring / KWallet)",
        ),
        PlatformKind::Bsd => (
            "Wayland portal / X11 XInput2 + XTest",
            "x-kde-passwordManagerHint=secret",
            "Secret Service API (libsecret)",
        ),
        _ => (
            "Local CLI / IPC host engine",
            "Concealed transient clipboard slot",
            "OS credential store",
        ),
    };

    DesktopHostCapabilities {
        platform: platform_display_name(platform).to_string(),
        arch: std::env::consts::ARCH.to_string(),
        input_driver_strategy: strategy,
        clipboard_concealment_marker: concealment,
        keychain_backend: keychain,
        steamos_gaming_mode_active: is_steamos_gaming_mode(),
    }
}

/// Canonical string label for `PlatformKind`.
pub fn platform_display_name(platform: PlatformKind) -> &'static str {
    match platform {
        PlatformKind::Android => "Android",
        PlatformKind::IPadOs => "IPadOs",
        PlatformKind::MacOs => "MacOs",
        PlatformKind::IOs => "IOs",
        PlatformKind::Windows => "Windows",
        PlatformKind::Linux => "Linux",
        PlatformKind::ChromeOs => "ChromeOs",
        PlatformKind::GoogleBook => "GoogleBook",
        PlatformKind::HarmonyOs => "HarmonyOs",
        PlatformKind::VisionOs => "VisionOs",
        PlatformKind::AndroidXr => "AndroidXr",
        PlatformKind::WebExtension => "WebExtension",
        PlatformKind::WebPwa => "WebPwa",
        PlatformKind::Bsd => "Bsd",
        PlatformKind::Unknown => "Unknown",
    }
}

/// Built-in password manager and OS security dialog identifiers automatically excluded
/// across desktop platforms to prevent accidental capture or injection in credential prompts.
pub fn default_secure_app_blocklist(platform: PlatformKind) -> Vec<&'static str> {
    let mut apps = vec![
        "1password",
        "com.agilebits.onepassword7",
        "com.1password.1password",
        "bitwarden",
        "com.bitwarden.desktop",
        "keepassxc",
        "org.keepassxc.keepassxc",
    ];

    match platform {
        PlatformKind::MacOs => apps.extend([
            "com.apple.keychainaccess",
            "com.apple.systempreferences",
            "com.apple.securityagent",
        ]),
        PlatformKind::Windows => apps.extend([
            "com.microsoft.windows.sechealthui",
            "credentialuibroker.exe",
            "consent.exe",
        ]),
        PlatformKind::Linux | PlatformKind::Bsd => {
            apps.extend(["org.gnome.seahorse", "org.kde.kwalletmanager5", "pinentry"])
        }
        _ => {}
    }

    apps
}

/// Returns `true` when `app_id` matches a protected password manager or OS credential prompt.
pub fn is_blocked_security_app(app_id: &str, platform: PlatformKind) -> bool {
    let normalized = app_id.trim();
    if normalized.is_empty() {
        return false;
    }
    default_secure_app_blocklist(platform)
        .into_iter()
        .any(|blocked| normalized.eq_ignore_ascii_case(blocked))
}
