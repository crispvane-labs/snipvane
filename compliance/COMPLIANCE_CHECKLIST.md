# Compliance & Release Gate Checklist (Verified 4 December 2026)

> Keep this checklist current at the start of every new release or platform sub-process.
> Never commit personal developer PII, local paths, or secret credentials to public version control.
> `[x]` indicates requirements implemented and verified locally inside this workspace; `[ ]` indicates external cloud, native SDK packaging, or store-review actions still pending before publication.

## 1. Google Drive OAuth & API Compliance
- [x] Request **only Non-Sensitive scopes**: `https://www.googleapis.com/auth/drive.appdata` and `openid` (never `auth/drive` or `auth/drive.readonly`, enforced across Rust `core/sync`, WebExtension, ChromeOS, Web PWA, Apple, Android, and HarmonyOS OAuth checks).
- [x] Use **native OS / platform OAuth flows only** with PKCE S256 & CSRF `state` validation (never embedded WebViews):
  - Android (GMS) & Googlebook & Android XR: Credential Manager + `AuthorizationClient` with automatic system-browser PKCE fallback on GMS-free forks (`apps/android`)
  - ChromeOS & Cross-Browser WebExtensions: `launchWebAuthFlow` + PKCE (`apps/chromeos`, `apps/browser-extension`)
  - Web Vault PWA: HTTPS OAuth 2.0 + PKCE (`apps/web-pwa`)
  - HarmonyOS NEXT: System browser (`ohos.want.action.viewData`) + custom URI scheme PKCE + Prominent Disclosure (`apps/harmonyos`)
  - iOS / iPadOS / visionOS: `ASWebAuthenticationSession` + PKCE (`apps/apple`)
  - macOS / Windows / Linux / BSD: System browser + RFC 8252 loopback `127.0.0.1:<port>` PKCE (`apps/desktop`)
- [x] Encrypt user triggers, replacement phrases, preferences, and account sync metadata client-side (**Argon2id + XChaCha20-Poly1305**) before upload (`core/sync`, `core/wasm`, Apple/Web clients refuse weak Drive encryption without verified Wasm/Crypto).
- [ ] Complete Google Cloud OAuth Consent Screen branding verification, register per-platform production OAuth Client IDs, and verify **Limited Use** disclosures live.

## 2. Android, Googlebook (Aluminium OS), Fire OS & Android XR (Verified 4 Dec 2026)
- [x] `compileSdk = 36` and `targetSdk = 36` declared (`apps/android/app/build.gradle.kts`, verified via `verify_android_project.py`).
- [x] Dual-ABI (`arm64-v8a` + `x86_64`), AGP `useLegacyPackaging = false`, R8 full mode, and NDK 16 KB ELF alignment script configured (`apps/android/scripts/build_rust_android_16kb.sh`).
- [ ] Compile Android Rust `.so` binaries and release `.aab` with **JDK 17+** & **Android NDK r28+**, then run `compliance/scripts/verify_android_16kb_and_size.sh` (`< 25 MB` target via `bundletool`, `16384` `readelf` check, and 16 KB emulator verification).
- [x] Physical keyboard suppression (`onEvaluateInputViewShown()`), OS/Quick Insert shortcut preservation, Foldables/DeX freeform window support, zero-animation high-contrast E-Ink theme, and Android XR spatial panel UI implemented (`apps/android`).
- [x] Play-safe `InputMethodService` default implemented (`apps/android` omits `AccessibilityService` declarations and explicitly sets `android:allowBackup="false"` and `android:usesCleartextTraffic="false"`, enforced by `verify_android_project.py`).
- [x] In-app **Delete Account & Synced Data** flow and static public no-login deletion page ([index.html](../web/account-deletion/index.html)) implemented.
- [ ] Host [index.html](../web/account-deletion/index.html) over production HTTPS and declare the URL in Google Play Console Data Safety.

## 3. ChromeOS, Cross-Browser WebExtensions & Web Vault PWA (Verified 4 Dec 2026)
- [x] **Manifest V3** root `manifest.json` (`manifest_version: 3`, comment-free JSON, omitted `"author"`, `"description"` `<= 132` chars, metadata-free PNG icons `16x16` / `48x48` / `128x128`) verified for both `apps/chromeos` and `apps/browser-extension`.
- [ ] Capture Chrome Web Store promotional screenshots (`1280x800` or `640x400`, 24-bit PNG without alpha or JPEG) externally prior to CWS upload.
- [x] **Zero Remotely Hosted Code** & `'wasm-unsafe-eval'` CSP enforced; real `core/wasm` binary built (`wasm32-unknown-unknown` release, `375,231` bytes) and packaged into `apps/chromeos/dist/`.
- [ ] Bundle `wasm-pack` JS glue (`pkg/`) into `apps/browser-extension/wasm/`, `apps/web-pwa/wasm/`, and `apps/chromeos/wasm/` when activating live encrypted Drive sync in browsers.
- [x] ChromeOS MV3 + Wasm package verified with `compliance/scripts/verify_ohos_and_wasm.sh`; Single Purpose, minimal permissions, and package size (`text-expander-chromeos-mv3.zip` `165,220` bytes, `text-expander-mv3.zip` `52,956` bytes) verified well under `2 GB`.
- [x] **Web Vault PWA** (`apps/web-pwa`): Offline Service Worker, zero-server keystroke isolation, client-side crypto guards, and account/vault wipe unit-tested (`pwa.test.mjs`).
- [ ] Deploy `apps/web-pwa` to production HTTPS hosting and configure PWA OAuth Client ID.
- [x] **Attribution vs. Public Repo Boundary:** Tracked GitHub source remains 100% zero-PII (`audit_pii_and_size.py` 0 findings); store attribution injected only into gitignored `dist/` release artifacts via packaging scripts.

## 4. HarmonyOS NEXT & Huawei AppGallery (Verified 4 Dec 2026)
- [x] C++17 RAII bridge (`drivers/harmonyos-ime/cpp/txp_core_bridge.{hpp,cpp}`) compiled and verified against `core/ffi` C-ABI (`libtext_expander_ffi`), plus StageModel `.json5`, NAPI module, and `build_rust_ohos.sh` script verified (`verify_harmonyos_project.py`).
- [ ] Cross-compile Rust `core/ffi` for `aarch64-unknown-linux-ohos` and `x86_64-unknown-linux-ohos` using `OHOS_NDK_HOME` and package signed `.hap`/`.app` in DevEco Studio.
- [x] `@kit.AssetStoreKit` + HUKS key storage, pre-OAuth Prominent Disclosure dialog (`ohos.want.action.viewData`), TLS/HTTPS transport, and minimal `ohos.permission.INTERNET` declared (zero AOSP/GMS imports).
- [ ] Verify packaged `.app` `<= 4 GB` with `compliance/scripts/verify_ohos_and_wasm.sh`.

## 5. Apple App Store (iOS, iPadOS, macOS, visionOS) (Verified 4 Dec 2026)
- [x] **Guideline 4.8 & 5.1.1(v):** Local-First launch mode, optional Drive sync in Settings, one-tap in-app **Delete Account & Synced Data**, `TXPX` `< 30 MB` `CompactKeyboardEngine` (`didReceiveMemoryWarning()`), `.plist` export, and visionOS `SpatialSnippetPickerView` verified (`swift test`, `5` tests passing in `apps/apple`).
- [ ] Add `x86_64-apple-darwin`, `aarch64-apple-ios`, and `aarch64-apple-ios-sim` Rust targets, build universal `XCFramework` (`build_rust_apple_xcframework.sh`), archive with Xcode 26+ SDK, profile keyboard extension RAM `< 30 MB` in Xcode Instruments, and Developer ID sign + Apple Notarize macOS `.dmg`/`.pkg`.

## 6. Windows (x64 & ARM64), Linux (x64, ARM64 & SteamOS) & BSD
- [x] Native desktop host (`apps/desktop`) and OS drivers (`drivers/macos-daemon`, `drivers/windows-daemon`, `drivers/linux-daemon`) implemented and unit-tested (`33` workspace tests passing with `-D warnings`), including `< 300 ms` `WH_KEYBOARD_LL` bounded offloader, UIPI/UIA guards, `#[cfg(target_os = "linux")]` `evdev`/`uinput` isolation, SteamOS Gamescope Gaming Mode block, BSD X11/Wayland support, and hardened systemd/udev packaging units.
- [x] Run `.github/workflows/ci.yml` across `ubuntu-latest`, `macos-latest`, and `windows-latest` with zero warnings/failures (using Node 24 `@v7` actions).
- [ ] Compile/code-sign Windows ARM64/x64 MSIX installers and publish Flatpak/AppImage/`.deb`/`.rpm`/AUR/BSD ports.

## 7. Deliberately Out-of-Scope Record
- Smart TVs & Streaming Boxes (tvOS, Android TV / Google TV, Amazon Vega OS / Fire TV, Tizen, webOS), Smartwatches (watchOS, Wear OS), Automotive (CarPlay, Android Auto), Closed E-Ink Notebooks (reMarkable, Kindle Scribe), and Legacy Mobile OSes (KaiOS, Sailfish OS, Ubuntu Touch) are excluded by design due to missing third-party IME APIs, system signature locks, or safety restrictions.

## 8. Legal, Privacy, Alphabet Ecosystem, Trademark & Zero-PII Gates
- [x] Root dual open-source license files (`LICENSE-MIT`, `LICENSE-APACHE`) present and matched to `Cargo.toml` (`MIT OR Apache-2.0`) with explicit Australian Consumer Law statutory guarantee preservation notice.
- [x] Privacy Policy templates (`PRIVACY.md`), static HTTPS Privacy Policy (`web/privacy/index.html`), and cross-linked static Account Deletion page (`web/account-deletion/index.html`) drafted in compliance with Australian *Privacy Act 1988 (Cth)* & APPs (including APP 8/11/12/13 & Part IIIC NDB), *Australian Consumer Law* (without excluding non-excludable guarantees), *Spam Act 2003 (Cth)*, *Copyright Act 1968 (Cth)*, *Online Safety Act 2021 (Cth)*, EU/UK GDPR, EU DSA, US COPPA, California CCPA/CPRA, Singapore PDPA, NZ Privacy Act 2020, Canada PIPEDA, Brazil LGPD, and Japan APPI.
- [x] Full Alphabet/Google ecosystem compliance enforced in code and documentation across Alphabet, Google, Google Antigravity, Google Gemini, Google AdSense, Blogger (`Blogger.com`), Google Ads, YouTube, YouTube Studio, Chrome Web Store, ChromeOS, Googlebook, Android/Play, Android XR, Google Drive (`appDataFolder`), Google Cloud, and Google Workspace — including runtime ad/media container exclusions (`ins.adsbygoogle`, `[data-ad-client]`, `[id^="google_ads_"]`, `ytd-ad-slot-renderer`, `.video-ads`), API-key/billing/TFN/ABN input guards, and verified zero background `fetch`/`XMLHttpRequest`/`.submit()`/`.click()` calls in `content-script.js`.
- [x] Live keystrokes held strictly in volatile in-memory buffers (`Zeroize` on drop/clear) with automatic password/secure-field suppression across all platforms.
- [x] Explicit non-affiliation trademark notices (`TRADEMARK_AND_IP_NOTICE.md`, `web/privacy/index.html`, `docs/STORE_RELEASE_KITS.md`) included for all Alphabet, Google, and third-party marks.
- [x] `python3 compliance/scripts/audit_pii_and_size.py` upgraded and verified clean (`0` findings) across all tracked source/config/doc extensions, binary PNG metadata chunks, and local `dist/` unpacked directories and `.zip` archives.
