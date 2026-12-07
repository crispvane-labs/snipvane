# Desktop Core Crate & Trigger Service (`apps/desktop`)

Cross-platform Rust host crate (`text-expander-desktop`) targeting **macOS, Windows (x64 & ARM64), Linux (x64, ARM64 & SteamOS Desktop), and BSD**, linking cleanly to `core/engine`, `core/storage`, `core/sync`, and `core/ffi` (`TextExpanderCore`).

## Module Layout

- `src/platform.rs`: Host OS capability reporting (`inspect_host_capabilities`), SteamOS Gamescope Gaming Mode guard (`GAMESCOPE_WAYLAND_DISPLAY` / `SteamGamepadUI`), and built-in password-manager/security dialog blocklists (`1password`, `bitwarden`, `keepassxc`, `com.apple.keychainaccess`, `org.gnome.seahorse`, `credentialuibroker.exe`).
- `src/driver.rs`: `DesktopTriggerHost<S, P>` unifying `TextExpanderCore` with `DesktopInputSink` and `SecureContextProbe`, stamping `SYNTHETIC_EVENT_TAG` to drop self-injected keystrokes, pausing inside secure fields / locked screens, selecting concealed clipboard paste for multi-line or `> 25`-grapheme snippets while restoring user clipboards safely, handling `$|` cursor movement, and supporting single-step Backspace undo.
- `src/oauth_loopback.rs`: RFC 8252 `127.0.0.1:<port>` loopback PKCE (`LoopbackOAuthSession`) strictly scoped to `openid` and `drive.appdata`, CSRF state enforcement, zero embedded `client_secret`, and local OpenID JWT `sub` extraction.
- `src/ipc.rs`: `DesktopIpcServer` authenticated via a random 256-bit zeroized bearer token (`constant_time_eq`) for Tauri UI <-> OS daemon communication.

## CLI Diagnostics & Offline Tests

```bash
cargo run -p text-expander-desktop -- --status
cargo run -p text-expander-desktop -- --ipc-selftest
cargo test -p text-expander-desktop
```

## Platform Distribution & Safety Notes

- **macOS (`drivers/macos-daemon`):** Global `CGEventTap` builds must be distributed outside the Mac App Store as **Developer ID signed + Apple Notarized** packages with Hardened Runtime.
- **Windows (`drivers/windows-daemon`):** Compile both `x86_64-pc-windows-msvc` and `aarch64-pc-windows-msvc` (ARM64) binaries, code-sign executables/MSIX/TSF modules, keep `WH_KEYBOARD_LL` non-blocking, and document UIPI boundaries for elevated Admin windows.
- **Linux / SteamOS / BSD (`drivers/linux-daemon`):** Prioritize Wayland portals (`zwp_input_method_v2` / `libei`), isolate Linux-specific `evdev` / `uinput` / `systemd` integrations behind `#[cfg(target_os = "linux")]`, and support KDE Plasma Desktop Mode on SteamOS.

## Clean Rollback

Remove `"apps/desktop"` from `[workspace].members` in root `Cargo.toml` and delete `apps/desktop/`.
