# Cross-Platform Text Replacement App — Expanded Master Architecture & Plan

**Core OSes:** ChromeOS, Googlebook (Aluminium OS), HarmonyOS NEXT, Android, iPadOS, macOS, iOS, Windows, and Linux  
**Extended Runtimes, Architectures & Form Factors:** Cross-Browser WebExtensions (Chrome, Edge, Brave, Arc, Firefox, Safari), Universal Snippet Vault Web App / PWA, Windows ARM64 & Linux ARM64, GMS-free Android Forks (GrapheneOS, LineageOS, `/e/OS`) & Fire OS Tablets, Foldables / Samsung DeX / Android E-Ink Tablets (Boox, Bigme), Apple visionOS, Android XR, SteamOS / Linux Gaming Handhelds (Desktop Mode), and FreeBSD / OpenBSD Desktops  
**Cloud Sync:** Client-side encrypted **Google Drive (`spaces=appDataFolder`)** for user data, account metadata, preferences, trigger keywords, and replacement phrases  
**Policy & Platform Baseline Verified:** 4 December 2026

---

## 1. Shared Rust Core + Native OS / WebAssembly Drivers

All business logic lives in a **nine-crate Rust Cargo workspace** (five shared `core/*` crates plus `apps/desktop` and three native OS driver crates) consumed natively per OS or compiled to WebAssembly (`wasm32-unknown-unknown`):

| Crate | Compilation Target | Consumers | Responsibility |
| :--- | :--- | :--- | :--- |
| **`core/engine`** | Native + `wasm32` | All platforms & runtimes | `PlatformKind` (14 concrete platform/runtime targets + `Unknown`, including `SteamOS`/`GrapheneOS`/`FireOS`/`DeX` aliases), `TriggerEngine` + `expand_by_trigger` (1-click picker evaluation), `VolatileKeystrokeBuffer` (`Zeroize` on clear/drop), macro engine (`{{date}}`, `{{time}}`, `{{clipboard}}`, nested `{{snippet:...}}` recursion limit 5, `$|` cursor placement), `HlcTimestamp`. |
| **`core/storage`** | Native (`sqlite` feature) + `wasm32` (`default-features = false`) | All platforms & runtimes | SQLite WAL vault (`snippets`, `account_meta`, `user_prefs`, `sync_outbox`, `sync_state`, `conflict_history`) + `TXPX` read-only `CompactIndex` with per-platform filtering (`encode_for_platform`). |
| **`core/sync`** | Native (plus shared PKCE URL/token contracts) | All platforms & runtimes | Google Drive API v3 `spaces=appDataFolder` sync (`drive.appdata` + `openid` only), `Argon2id` + `XChaCha20-Poly1305` E2EE, immutable delta uploads, `changes.list` pull, HLC LWW merge + local conflict history, `If-Match` compaction, RFC 8252 loopback + custom-scheme + WebExtension (`chromiumapp.org` / `allizom.org` / Safari) + Web PWA PKCE helpers, and full account/cloud deletion. |
| **`core/ffi`** | UniFFI (`cdylib`/`staticlib`) + C-ABI | Android, Googlebook, Android XR, Fire OS, iOS, iPadOS, macOS, visionOS, **HarmonyOS NEXT** | UniFFI Kotlin & Swift bindings (`FfiPlatformKind`, `TextExpanderCore`, `expand_by_trigger`) + `txp_core_*` C-ABI ([text_expander_c_abi.h](../core/ffi/include/text_expander_c_abi.h)) for HarmonyOS NEXT NAPI wrappers (`aarch64-unknown-linux-ohos`, `x86_64-unknown-linux-ohos`). |
| **`core/wasm`** | `wasm32-unknown-unknown` (`wasm-bindgen`) | **ChromeOS**, **Googlebook Chrome**, **Cross-Browser WebExtensions**, **Web Vault PWA** | `WasmTriggerEngine` (`process_char_json`, `expand_by_trigger_json`, `encode_compact_index_for_platform`, `TXPX` loader) with zero SQLite C dependencies. |

---

## 2. Google Drive `appDataFolder` E2EE Sync Protocol (Zero Custom Server)

- **Scope Discipline (Verified 4 Dec 2026):** Request only `https://www.googleapis.com/auth/drive.appdata` (**Non-Sensitive**) and `openid` (`email` optional if displaying account indicator in UI). This isolates data in the hidden application folder and **avoids restricted-scope verification and annual CASA security audits**.
- **File Layout inside `spaces=appDataFolder`:**
  - `manifest.json` — Non-PII sync header (`schema_version`, SHA-256 `account_sub_hash`, `active_snapshot_id`, `sync_epoch`, `e2ee_enabled`, `kdf_params`).
  - `account_prefs.enc` — Client-side encrypted `AccountSyncMeta` (`device_id`, `device_label`, `platform: PlatformKind`) + `UserPreferences`.
  - `snapshot_<epoch>.enc` — Compacted encrypted full snippet + account/prefs vault.
  - `delta_<device_id>_<wall_ms>_<counter>.enc` — Immutable per-device mutation batches uploaded after a short edit debounce.
- **Conflict Safety:** Offline concurrent edits on different devices resolve deterministically by `HlcTimestamp` while saving the superseded version to local `conflict_history` so no phrase is ever silently lost. Deletions replicate via tombstones.

---

## 3. Complete Expanded Platform, Architecture & Device Matrix

| Platform / Runtime | Input Replacement Mechanism | Google OAuth & Secure Token Storage | Store / Packaging & Key Technical Rules (4 Dec 2026) |
| :--- | :--- | :--- | :--- |
| **Android (Mobile, Foldables, DeX, E-Ink)** | Play-safe `InputMethodService` default + optional `AccessibilityService` (`isAccessibilityTool="false"`); adaptive DeX/foldable layout + zero-animation high-contrast E-Ink theme; hide soft keyboard when Bluetooth keyboard attaches | Credential Manager + `AuthorizationClient` (**Android Keystore**); **auto-fallback to system-browser PKCE** (`build_custom_scheme_auth_url`) on **GMS-free forks (GrapheneOS, LineageOS, `/e/OS`) & Fire OS Tablets** | **Google Play AAB:** `targetSdk 36`, **NDK r28+ 16 KB ELF alignment**, `< 25 MB` download (`bundletool`), in-app + public web Account Deletion. |
| **Googlebook (Aluminium OS)** | Unified bare-metal Android `InputMethodService` (`onEvaluateInputViewShown() == false` with physical keyboard; preserve `Ctrl`/`Alt`/`Meta`/Quick Insert) **+** Chrome MV3 companion | Same as Android + `launchWebAuthFlow` for Chrome companion | **Google Play AAB:** Must ship **both `arm64-v8a` and `x86_64`** 16 KB ELF aligned `.so` binaries + resizable Compose desktop windows. |
| **Android XR** | `InputMethodService` + `InputConnection` inside floating spatial Jetpack XR / SceneCore panels; gaze/pinch & raycast focus | Same as Android (`CredentialManager` + `AuthorizationClient` / Keystore) | Test non-bottom-anchored panel positioning and spatial pointer focus inside Android XR SDK. |
| **ChromeOS** | **MV3 `chrome.input.ime`** (`core/wasm`) **+** Android IME inside **ARCVM** | `chrome.identity.launchWebAuthFlow` (`*.chromiumapp.org` + PKCE) / `chrome.storage.local` | **Chrome Web Store ZIP:** Max `2 GB`, MV3 only, **zero remotely hosted code**, comment-free `manifest.json`, `description <= 132 chars`. |
| **Cross-Browser WebExtensions (Chrome, Edge, Brave, Arc, Firefox, Safari)** | **MV3 content script** (`beforeinput` / `input` / `Range` / `contenteditable` replacement) + popup picker powered by `core/wasm` (works on IT-locked corporate Windows/macOS where native hooks are blocked) | `build_web_extension_auth_url` (`*.chromiumapp.org`, Firefox `*.extensions.allizom.org`, Safari custom scheme + PKCE) | **Chrome Web Store / Edge Add-ons / Firefox AMO / Safari:** Zero remotely hosted code, `wasm-unsafe-eval` CSP, skip password fields. |
| **Web App / Universal Snippet Vault PWA** | Zero-backend static PWA running `core/wasm` (`expand_by_trigger_json`) + 1-click Copy for library/university/kiosk/BSD/locked terminals | `build_web_pwa_auth_url` (HTTPS + PKCE, `drive.appdata`), WebCrypto / IndexedDB encrypted cache | Static HTTPS hosting + Service Worker offline vault + Account Deletion button. |
| **HarmonyOS NEXT (5 / 6)** | `@kit.IMEKit` `InputMethodExtensionAbility` + NAPI C++ bridge calling `core/ffi` C-ABI (`aarch64-unknown-linux-ohos` / `x86_64-unknown-linux-ohos`) | **GMS-free OAuth 2.0 + PKCE:** System browser (`ohos.want.action.viewData`) + custom URI scheme; **`@kit.AssetStoreKit` + HUKS** | **Huawei AppGallery `.app`:** Max `4 GB`, per-device `.hap` limits, mandatory pre-OAuth disclosure dialog, TLS 1.3 declarations in `module.json5`. |
| **iOS & iPadOS** | `UIInputViewController` (`< 30 MB` RAM, offline-only with Full Access OFF) + iPadOS Split View Picker (`expand_by_trigger`) & `.plist` export | `ASWebAuthenticationSession` + PKCE; **Apple Keychain** | **Apple App Store:** **Xcode 26+ SDK**, **Guideline 4.8** (Local-First default or Sign in with Apple parity), **5.1.1(v)** deletion parity. |
| **Apple visionOS** | Shared SwiftUI + `core/ffi` floating **Spatial Snippet Picker Window** (`expand_by_trigger`), Bluetooth keyboards + `.plist` sync, spatial keyboard scenes | `ASWebAuthenticationSession` + PKCE; **Apple Keychain** | **Apple App Store (visionOS):** Xcode 26+ SDK; reduces virtual typing fatigue. |
| **macOS** | `CGEventTap` + `CGEventPost` + `AXUIElement` + `IsSecureEventInputEnabled()` | System browser RFC 8252 loopback PKCE; **macOS Keychain** | **Developer ID signed + Apple Notarized `.dmg`/`.pkg`** (MAS sandbox blocks `CGEventTap`). |
| **Windows (x64 & ARM64)** | `SetWindowsHookEx(WH_KEYBOARD_LL)` (< 300 ms -> worker thread) + `SendInput` (`KEYEVENTF_UNICODE`, `dwExtraInfo`) + UIA password guard; native **`aarch64-pc-windows-msvc`** binaries/TSF DLLs for Snapdragon X / Copilot+ PCs | System browser RFC 8252 loopback PKCE; **DPAPI / Credential Manager** | **Code-signed MSIX / installer** (both x64 and ARM64) + Microsoft Store + `winget`; document UIPI boundary. |
| **Linux (x64, ARM64 & SteamOS Desktop) + BSD (FreeBSD / OpenBSD)** | Wayland-first (`zwp_input_method_v2` / `libei` / `evdev`+`uinput` gated via `#[cfg(target_os = "linux")]`) + X11 fallback (`XI2`/`XTest`); native **`aarch64-unknown-linux-gnu`**; Steam Deck / Bazzite **Desktop Mode** supported (Gaming Mode Gamescope uses Steam overlay keyboard); BSD runs POSIX X11/Wayland paths | System browser RFC 8252 loopback PKCE; **`libsecret` / Secret Service** | **Flatpak**, **AppImage**, `.deb`, `.rpm`, **AUR**, FreeBSD ports; clear buffer on screen lock. |

---

## 4. Deliberately Out-of-Scope Platforms (Skipped)

These categories are intentionally excluded because of OS security blocks, absent public third-party IME APIs, safety restrictions, or minimal typing utility (users on unsupported devices can still view/copy snippets via the **Web Vault PWA** where a browser exists):

- **Smart TVs & Streaming Boxes (`tvOS`, `Android TV / Google TV`, `Amazon Vega OS / Fire TV`, `Tizen`, `webOS`):** D-pad remote typing; systems such as **Amazon Vega OS** (`inputd`) and unrooted **Fire TV** restrict or block third-party system-wide IMEs without privileged system signatures.
- **Smartwatches (`watchOS`, `Wear OS`):** Minimal freeform typing (dominated by voice dictation/preset replies) and strict extension/background ceilings.
- **Automotive (`CarPlay`, `Android Auto`):** Driver-distraction safety rules strictly prohibit custom keyboards and manual typing utilities.
- **Closed E-Ink Notebooks (`reMarkable`, `Kindle Scribe`) & Legacy Mobile OSes (`KaiOS`, `Sailfish OS`, `Ubuntu Touch`):** Closed input ecosystems lacking public third-party IME APIs or negligible market demand.

---

## 5. Phased Implementation Roadmap

1. **Phase 1 — Shared Rust Core, Storage, Drive Sync, FFI, C-ABI & Wasm (`core/*`)** *(Scaffolded & Unit-Tested)*
   - `core/engine` (14 concrete `PlatformKind` variants + aliases, `expand_by_trigger`), `core/storage` (SQLite + `wasm32` `CompactIndex`), `core/sync` (Drive `appDataFolder` + loopback, custom-scheme, WebExtension, and PWA PKCE helpers), `core/ffi` (UniFFI + 10-function C-ABI), `core/wasm` (`WasmTriggerEngine`).
2. **Phase 2 — Google Cloud OAuth, Web Vault PWA, Cross-Browser MV3 & Desktop MVP**
   - Register platform OAuth Client IDs, publish `web/account-deletion/index.html` + Privacy Policy, ship the static Web Vault PWA (`apps/web-pwa`), Cross-Browser & ChromeOS MV3 extensions (`apps/chromeos`, `apps/browser-extension`), and native desktop daemons (`macOS`, `Windows x64/ARM64`, `Linux x64/ARM64/SteamOS Desktop`, `FreeBSD`).
3. **Phase 3 — Android, Googlebook, Fire OS, Android XR, iOS, iPadOS & visionOS Native Apps**
   - Build unified Kotlin/Compose app (`targetSdk 36`, NDK r28+ `arm64-v8a` + `x86_64`, physical keyboard suppression, E-Ink theme, Android XR spatial panel layout, Credential Manager + automatic GMS-free PKCE fallback).
   - Build SwiftUI Apple universal app (Xcode 26+, `ASWebAuthenticationSession`, `< 30 MB` offline `UIInputViewController`, iPadOS Picker + `.plist`, visionOS floating Snippet Picker window).
4. **Phase 4 — HarmonyOS NEXT App & `InputMethodExtensionAbility`**
   - Cross-compile `core/ffi` for `aarch64-unknown-linux-ohos` and `x86_64-unknown-linux-ohos`, build NAPI bridge + `@kit.IMEKit` extension + GMS-free system browser PKCE + `@kit.AssetStoreKit`/HUKS + AppGallery disclosures.
5. **Phase 5 — Multi-Device Soak Tests, Verification Scripts & Store Submissions**
   - Run cross-OS CI matrix (`ubuntu-latest`, `macos-latest`, `windows-latest`, `wasm32`), run `audit_pii_and_size.py`, `verify_android_16kb_and_size.sh`, and `verify_ohos_and_wasm.sh`, sign/notarize binaries, and submit across stores.
