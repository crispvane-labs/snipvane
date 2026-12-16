# SnipVane — Cross-Platform Text Replacement App

A privacy-first, offline-capable cross-platform text replacement and snippet expansion suite targeting **ChromeOS, Googlebook (Aluminium OS), HarmonyOS NEXT, macOS, iPadOS, iOS, visionOS, Android (mobile, Foldables, Samsung DeX, E-Ink tablets, GrapheneOS/LineageOS/`/e/OS`, Fire OS, Android XR), Windows (x64 & ARM64), Linux (x64, ARM64 & SteamOS Desktop), FreeBSD/OpenBSD, Cross-Browser MV3 WebExtensions (Chrome, Edge, Brave, Arc, Firefox, Safari), and a static Web Vault PWA**, powered by a shared **Rust core** and **client-side encrypted Google Drive (`appDataFolder`) sync**.

See [MATCH_MODES_GUIDE.md](docs/MATCH_MODES_GUIDE.md) for a plain-English guide to SnipVane's three trigger match modes (**Word Boundary**, **Delimiter**, and **Immediate**) with everyday examples, [ARCHITECTURE_PLAN.md](docs/ARCHITECTURE_PLAN.md) for the complete architecture, compatibility matrix, out-of-scope boundaries, and release roadmap, [STORE_RELEASE_KITS.md](docs/STORE_RELEASE_KITS.md) and [STORE_SUBMISSION_ANSWERS.md](docs/STORE_SUBMISSION_ANSWERS.md) for store-ready permission justifications and Data Safety / App Privacy copy, and [COMPLIANCE_CHECKLIST.md](compliance/COMPLIANCE_CHECKLIST.md) for verification status.

## Rust Workspace Crates

- **`core/engine`** (`text-expander-engine`): Pure Rust `TriggerEngine` + `expand_by_trigger` picker evaluator, `PlatformKind` (14 concrete platform/runtime targets + OS aliases), bounded 64-grapheme `VolatileKeystrokeBuffer` (`Zeroize` on drop), macro evaluation (`{{date}}`, `{{time}}`, `{{clipboard}}`, nested `{{snippet:...}}` recursion limit, `$|` cursor placement), and `HlcTimestamp`.
- **`core/storage`** (`text-expander-storage`): SQLite WAL local vault (gated behind default `sqlite` feature) + `TXPX` read-only `CompactIndex` with per-platform filtering (`encode_for_platform`, compatible with `wasm32-unknown-unknown` under `--no-default-features`).
- **`core/sync`** (`text-expander-sync`): Custom-server-free sync over Google Drive API v3 `spaces=appDataFolder` (**Non-Sensitive** `drive.appdata` + `openid` scopes only). Supports **Argon2id + XChaCha20-Poly1305** E2EE, HLC conflict history, `If-Match` compaction, RFC 8252 loopback PKCE, custom-scheme PKCE, WebExtension PKCE, Web Vault PWA PKCE, and full account/cloud deletion.
- **`core/ffi`** (`text-expander-ffi`): UniFFI (`0.29`) proc-macro bindings plus C-ABI exports ([c_abi.rs](core/ffi/src/c_abi.rs), [text_expander_c_abi.h](core/ffi/include/text_expander_c_abi.h)) used by HarmonyOS NEXT NAPI wrappers and desktop/Apple targets.
- **`core/wasm`** (`text-expander-wasm`): WebAssembly bindings (`wasm-bindgen 0.2`) for `wasm32-unknown-unknown` targeting ChromeOS, Cross-Browser MV3 WebExtensions, and the Web Vault PWA.
- **`apps/desktop`** (`text-expander-desktop`): Cross-platform desktop host core (`DesktopTriggerHost<S, P>`, authenticated local IPC server, RFC 8252 loopback OAuth session, `--status` / `--ipc-selftest` diagnostics).
- **`drivers/macos-daemon`** (`text-expander-macos-daemon`): Read-only Carbon/AX probes (`IsSecureEventInputEnabled()`, `AXIsProcessTrusted()`), UTF-16 `CGEvent` chunker (≤20 units), `SYNTHETIC_EVENT_TAG` anti-loop filter, and concealed `NSPasteboard` handling.
- **`drivers/windows-daemon`** (`text-expander-windows-daemon`): Non-blocking `WH_KEYBOARD_LL` bounded hook offloader, Win32 `SendInput` (`KEYEVENTF_UNICODE`) encoder, UIA password & UIPI elevation probes, and Windows Clipboard History exclusion markers.
- **`drivers/linux-daemon`** (`text-expander-linux-daemon`): Portal-first Unix backend selection (`WaylandPortalLibei`, `X11XTest`, `SteamOsGamingModeBlocked`, Linux-only `#[cfg(target_os = "linux")]` `evdev`/`uinput`), screen-lock probes, BSD portability, and hardened systemd/udev packaging templates.

## Implemented Platform Targets & Apps

- **Desktop & Native Input Drivers:** [apps/desktop](apps/desktop/README.md), [macos-daemon](drivers/macos-daemon/README.md), [windows-daemon](drivers/windows-daemon/README.md), [linux-daemon](drivers/linux-daemon/README.md)
- **Browser, ChromeOS & Web:** [apps/chromeos](apps/chromeos/README.md), [chromeos-ime](drivers/chromeos-ime/README.md), [apps/browser-extension](apps/browser-extension/README.md), [apps/web-pwa](apps/web-pwa/README.md), [privacy-policy](web/privacy/index.html), [account-deletion](web/account-deletion/index.html)
- **Mobile, Tablet, Laptop & Spatial:** [apps/android](apps/android/README.md), [apps/googlebook](apps/googlebook/README.md) (shared `apps/android` `arm64-v8a` + `x86_64` AAB + Chrome extension companion), [apps/apple](apps/apple/README.md), [apps/harmonyos](apps/harmonyos/README.md), [harmonyos-ime](drivers/harmonyos-ime/README.md)

## Build & Verification Commands

```bash
# Rust Workspace (Core, Storage, Sync, FFI, Wasm, Desktop Host, Desktop OS Drivers)
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo check -p text-expander-wasm --target wasm32-unknown-unknown
cargo test --workspace
cargo test -p text-expander-storage --no-default-features

# WebAssembly Release Binary (ChromeOS / WebExtensions / PWA)
cargo build -p text-expander-wasm --target wasm32-unknown-unknown --release

# ChromeOS IME Driver & MV3 Extension Verification
node --test drivers/chromeos-ime/tests/*.test.mjs
node --test apps/chromeos/tests/*.test.mjs
python3 apps/chromeos/scripts/package_chromeos_zip.py --dry-run
python3 apps/chromeos/scripts/package_chromeos_zip.py \
  --wasm-binary target/wasm32-unknown-unknown/release/text_expander_wasm.wasm \
  --unpacked-dir apps/chromeos/dist/unpacked
./compliance/scripts/verify_ohos_and_wasm.sh apps/chromeos/dist/unpacked

# Cross-Browser MV3 Extension & Web Vault PWA
for f in apps/browser-extension/src/*.js; do node --check "$f"; done
node --test apps/browser-extension/tests/*.test.mjs
python3 apps/browser-extension/scripts/package_cws_zip.py --dry-run
node --test apps/web-pwa/tests/*.test.mjs

# Apple SwiftPM Suite & Native macOS App / DMG (macOS / iOS / visionOS targets)
swift test --package-path apps/apple --scratch-path /tmp/txp-apple-build
./apps/apple/scripts/package_macos_dmg.sh
# Official Developer ID notarized macOS release (see docs/MACOS_NOTARIZATION_GUIDE.md):
# SNIPVANE_CODESIGN_IDENTITY="Developer ID Application: ..." SNIPVANE_NOTARY_PROFILE="..." ./apps/apple/scripts/notarize_release.sh

# Android 16 KB & HarmonyOS NEXT Static + C++17 C-ABI Checks
bash -n apps/android/scripts/build_rust_android_16kb.sh
python3 apps/android/scripts/verify_android_project.py
bash -n drivers/harmonyos-ime/scripts/build_rust_ohos.sh
python3 apps/harmonyos/scripts/verify_harmonyos_project.py
cargo build -p text-expander-ffi
clang++ -std=c++17 -Wall -Wextra -Werror \
  -Icore/ffi/include -Idrivers/harmonyos-ime/cpp \
  drivers/harmonyos-ime/cpp/txp_core_bridge.cpp \
  drivers/harmonyos-ime/cpp/test_c_abi_bridge.cpp \
  -Ltarget/debug -ltext_expander_ffi -Wl,-rpath,"$PWD/target/debug" \
  -o /tmp/txp_c_abi_test && /tmp/txp_c_abi_test

# Repository Zero-PII, OAuth Scope, MV3, WCAG 2.2 AA & File-Size Audits
python3 compliance/scripts/audit_pii_and_size.py
python3 compliance/scripts/verify_wcag22_ui.py
```

## Configuration Placeholders

Configure environment-specific identifiers strictly outside tracked repository source:
- `[APP_NAME]`, `[SUPPORT_EMAIL]`, `[PRIVACY_POLICY_URL]`
- `[GOOGLE_DESKTOP_CLIENT_ID]`, `[GOOGLE_ANDROID_CLIENT_ID]`, `[GOOGLE_IOS_CLIENT_ID]`, `[GOOGLE_CHROME_EXT_CLIENT_ID]`, `[GOOGLE_WEB_EXT_CLIENT_ID]`, `[GOOGLE_PWA_CLIENT_ID]`, `[GOOGLE_HARMONYOS_CLIENT_ID]`

## License & Legal Compliance

Dual-licensed under either of [LICENSE-MIT](LICENSE-MIT) or [LICENSE-APACHE](LICENSE-APACHE) at your option (see [LICENSE](LICENSE), [TRADEMARK_NOTICE.md](TRADEMARK_NOTICE.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), [PRIVACY.md](PRIVACY.md), and [SECURITY.md](SECURITY.md)). Warranty and liability disclaimers apply only to the maximum extent permitted by applicable law and never exclude, restrict, or modify any non-excludable statutory consumer guarantee, right, or remedy under the **Australian Consumer Law** (Schedule 2 to the *Competition and Consumer Act 2010 (Cth)*) or equivalent mandatory international consumer protection statutes. All third-party product names and trademarks (including Alphabet Inc. and Google LLC products) belong to their respective owners; see [STORE_RELEASE_KITS.md](docs/STORE_RELEASE_KITS.md) and [COMPLIANCE_CHECKLIST.md](compliance/COMPLIANCE_CHECKLIST.md).

## Official Website & Legal Documentation

- **Official Website:** [https://www.crispvanelabs.com/](https://www.crispvanelabs.com/)
- **Privacy Policy:** [https://www.crispvanelabs.com/snipvane-privacy](https://www.crispvanelabs.com/snipvane-privacy)
