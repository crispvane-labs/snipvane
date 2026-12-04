# Store Release Kits & Compliance Disclosures (Verified Baseline: 4 December 2026)

> **Zero-PII Tracked Template:** Keep personal developer identifiers, credentials, and EU Digital Services Act (DSA) trader verification fields outside version control. Replace `[PUBLISHER_NAME]`, `[SUPPORT_EMAIL]`, `[PRIVACY_POLICY_URL]`, and `[ACCOUNT_DELETION_URL]` cleanly at store submission time (or via `apps/browser-extension/scripts/package_cws_zip.py` / `apps/chromeos/scripts/package_chromeos_zip.py` for CWS archives).

---

## 1. Chrome Web Store Release Kit (`apps/browser-extension` & `apps/chromeos`)

### Extension Store Summaries (Verified `<= 132` Characters)
- **Cross-Browser MV3 Extension ([manifest.json](../apps/browser-extension/manifest.json)) — 126 chars:**
  `Expand text triggers locally with password-field protection and optional end-to-end encrypted Google Drive appDataFolder sync.`
- **ChromeOS Input Method IME ([manifest.json](../apps/chromeos/manifest.json)) — 119 chars:**
  `ChromeOS input-method text expander with password-field protection and optional end-to-end encrypted Google Drive sync.`

### Single Purpose Statement (Chrome Web Store / Edge Add-ons / Firefox AMO)
> Expands user-defined text shortcuts into replacement phrases locally inside user-approved editable fields or the active ChromeOS input method, with optional client-side end-to-end encrypted sync backed strictly by Google Drive `appDataFolder`.

### Permission Justifications

| Permission / Host Scope | Target Extension(s) | Exact Store Justification |
| :--- | :--- | :--- |
| `storage` | Both MV3 packages | Stores user-authored snippet templates, trigger preferences, HLC conflict logs, and approved origin lists locally in `chrome.storage.local`, and transient OAuth access tokens strictly in volatile `chrome.storage.session`. No keystrokes are persisted. |
| `identity` | Both MV3 packages | Runs user-initiated OAuth 2.0 PKCE (`launchWebAuthFlow`) requesting only Non-Sensitive `openid` and `https://www.googleapis.com/auth/drive.appdata` scopes so encrypted vault files remain isolated inside the hidden application folder. |
| `activeTab` & `scripting` | `apps/browser-extension` | Registers `src/content-script.js` only on sites explicitly approved by the user via popup click or inserts a single chosen phrase on demand, avoiding broad permanent host access across all websites. |
| `optional_host_permissions` (`https://*/*`, `http://localhost/*`) | `apps/browser-extension` | Requested strictly on explicit per-site opt-in ("Enable on This Site") so users can allow automatic trigger expansion on specific web apps or local development servers while leaving all other origins untouched. |
| `input` (`input_components`) | `apps/chromeos` | Registers the ChromeOS keyboard input method (`text_expander_chromeos_ime`) to read committed characters via `chrome.input.ime.onKeyEvent`, skip `password`/`number`/`tel` fields on `onFocus`, and perform replacement via `deleteSurroundingText` + `commitText`. |
| `alarms` | `apps/chromeos` | Schedules periodic lightweight service-worker wakeup checks for MV3 background maintenance without keeping persistent background pages open. |

### Remote Code, Privacy, Security & CWS Asset Checklist
- **Are you using remote code?** Select **No — I am not using remote code.** All JavaScript and compiled Rust `core/wasm` binaries are bundled directly inside the `.zip` archive with `"content_security_policy": { "extension_pages": "script-src 'self' 'wasm-unsafe-eval'; object-src 'self';" }`.
- **Sensitive Input Protection:** Password fields (`type="password"`), OTP/2FA fields (`autocomplete="one-time-code"`), payment card inputs (`autocomplete="cc-*"`), cross-origin nested iframes (including embedded media players and ads), and ChromeOS `password`/`number`/`tel` contexts clear volatile buffers and suppress expansion automatically.
- **Google API Services Limited Use:** Declare adherence to the Google API Services User Data Policy (Limited Use) and link `[PRIVACY_POLICY_URL]` ([PRIVACY.md](../apps/browser-extension/docs/PRIVACY.md) / [ChromeOS PRIVACY.md](../apps/chromeos/docs/PRIVACY.md)).
- **Upload Packaging Limits:**
  - `.zip` archive ceiling: **≤ 2 GB** (`text-expander-mv3.zip`: `~53 KB`; `text-expander-chromeos-mv3.zip`: `~165 KB`).
  - Icons: PNG `128x128`, `48x48`, `16x16` (zero EXIF/text metadata chunks).
  - Screenshots (prepare externally before store upload): **`1280x800` or `640x400`**, 24-bit PNG (no alpha) or JPEG.
- **EU Digital Services Act (DSA):** Enter trader / non-trader contact details directly in the Chrome Web Store Developer Console account fields (never inside source control or extension `.zip` archives).

---

## 2. Google Play Store Release Kit (`apps/android` — Android, Foldables, DeX, E-Ink, Googlebook, Android XR)

### Data Safety Questionnaire Summary
- **Does your app collect or share any required user data types?** **No** *(if measuring developer-operated backend servers: zero developer backend servers exist; snippets remain local in Android Keystore-protected storage and, only if the user opts into Google Drive sync, upload encrypted via Argon2id + XChaCha20-Poly1305 directly to the user's own hidden Google Drive `appDataFolder`)*.
- **Account / Synced Data Deletion:** Both in-app **Delete Account & Synced Data** and the public no-login deletion page ([index.html](../web/account-deletion/index.html) → `[ACCOUNT_DELETION_URL]`) permanently remove cloud `appDataFolder` objects, revoke OAuth tokens, and wipe local SQLite/Keystore state.
- **Security Practices:** Data encrypted client-side before upload (`Argon2id + XChaCha20-Poly1305`), HTTPS/TLS in transit (`usesCleartextTraffic="false"`), zero ad/analytics SDKs.

### Play Technical & Policy Checklist
- **Target API & 16 KB Page Alignment:** `compileSdk = 36`, `targetSdk = 36`, dual ABI (`arm64-v8a` for phones/tablets/Foldables/XR + `x86_64` for Googlebook/Aluminium OS laptops), `useLegacyPackaging = false`, R8 full mode enabled, and NDK r28+ 16 KB ELF verification via [verify_android_16kb_and_size.sh](../compliance/scripts/verify_android_16kb_and_size.sh) (`< 25 MB` target `.aab` download size).
- **Play-Safe Input Method Architecture:** Uses standard `android.permission.BIND_INPUT_METHOD` on `TextExpanderImeService` with **zero `AccessibilityService`** declaration, **zero `REQUEST_INSTALL_PACKAGES`**, and `android:allowBackup="false"`.
- **OAuth & Non-GMS Compatibility:** Uses Google Credential Manager / `AuthorizationClient` with `openid` + `drive.appdata` on GMS/Googlebook devices and automatically falls back to system-browser PKCE on GrapheneOS, LineageOS, `/e/OS`, and Amazon Fire OS.

---

## 3. Apple App Store & macOS Notarization Kit (`apps/apple`, `drivers/macos-daemon`)

### App Store Connect Privacy Nutrition Label
- **Data Collection Status:** **Data Not Collected** (by developer servers; zero third-party telemetry, zero advertising identifiers, and zero cross-app tracking).
- **App Review Notes Checklist:**
  - **Guideline 4.8 (Login Services):** App launches into full **Local-First mode** without an upfront login wall; Google Drive `appDataFolder` sync (`ASWebAuthenticationSession` + PKCE) is optional inside Settings.
  - **Guideline 5.1.1(v) (Account Deletion):** Users can wipe local Keychain/App Group state, revoke OAuth tokens, and delete Drive `appDataFolder` sync objects via one-tap in-app deletion or `[ACCOUNT_DELETION_URL]`.
  - **iOS/iPadOS Keyboard Extension (`UIInputViewController`):** Operates 100% offline with **Allow Full Access = OFF**, reading only compact `TXPX` read-only indexes (`< 30 MB` target resident RAM; handles `didReceiveMemoryWarning()` cleanly). Profile resident allocations in Xcode Instruments before submission.
  - **visionOS:** Provides floating `SpatialSnippetPickerView` window alongside hardware keyboard `.plist` export.
- **Outside Mac App Store (`drivers/macos-daemon`):** Global `CGEventTap` + `CGEventPost` builds are signed with a **Developer ID Application** certificate, hardened runtime enabled, and **Apple Notarized** (`.dmg` / `.pkg`). Reads `IsSecureEventInputEnabled()` and `AXIsProcessTrusted()` passively without spawning unexpected TCC prompts.

---

## 4. Huawei AppGallery Release Kit (`apps/harmonyos`, `drivers/harmonyos-ime`)

- **Permissions Declared (`module.json5`):** Only `ohos.permission.INTERNET` (zero AOSP, `com.google.*`, or GMS dependencies).
- **Pre-OAuth Prominent Disclosure:** Before invoking `ohos.want.action.viewData` in the system browser, displays an explicit disclosure stating that sign-in requests strictly `openid` and Google Drive `appDataFolder` for client-side E2EE vault backup.
- **Credential Protection:** OAuth tokens and KDF secrets stored inside `@kit.AssetStoreKit` backed by **HUKS** (never plaintext preferences).
- **Package Limits:** `.app` archive **≤ 4 GB** verified via [verify_ohos_and_wasm.sh](../compliance/scripts/verify_ohos_and_wasm.sh); C++17 NAPI wrapper links `aarch64-unknown-linux-ohos` and `x86_64-unknown-linux-ohos` native libraries.

---

## 5. Desktop Distribution Notes (`apps/desktop`, `drivers/{windows,linux}-daemon`)

- **Windows (`x86_64-pc-windows-msvc` & `aarch64-pc-windows-msvc`):** Code-sign all binaries/MSIX installers for both x64 and native Windows ARM64 (Snapdragon X / Copilot+ PCs). Document that **UIPI** blocks medium-integrity `SendInput` into elevated Administrator windows, and confirm transient clipboard writes set `ExcludeClipboardContentFromMonitorProcessing`, `CanIncludeInClipboardHistory`, and `CanUploadToCloudClipboard`.
- **Linux (`x86_64` & `aarch64`), SteamOS & BSD (`FreeBSD` / `OpenBSD`):** Wayland portal/`libei` (`org.freedesktop.portal.RemoteDesktop`) prioritized over `X11XTest`; `/dev/uinput` (`evdev_linux`) isolated strictly behind `#[cfg(target_os = "linux")]`. Document that **SteamOS Desktop Mode** is supported while **Gamescope Gaming Mode** is intentionally excluded, and screen lock (`org.freedesktop.ScreenSaver` / `logind`) pauses and clears volatile buffers automatically.

---

## 6. Legal, Consumer Law & Trademark Notices (All Stores)

- **Privacy & Consumer Protection Disclosure (`[PRIVACY_POLICY_URL]`):**
  > Use and transfer of information received from Google APIs strictly adhere to the Google API Services User Data Policy, including Limited Use requirements. Subject to applicable laws — including the Australian Privacy Act 1988 (Cth) & APPs, the Australian Consumer Law (without excluding, restricting, or modifying any non-excludable statutory consumer guarantees), EU/UK GDPR, California CCPA/CPRA, and Singapore PDPA — all user data remains client-owned and erasable at any time via `[ACCOUNT_DELETION_URL]`.
- **Non-Affiliation Trademark Attribution:**
  > `[APP_NAME]` is an independent software project published by `[PUBLISHER_NAME]` (`[SUPPORT_EMAIL]`) and is not affiliated with, endorsed by, sponsored by, or officially connected with Alphabet Inc., Google LLC (including Google, Google Antigravity, Google Gemini, Google AdSense, Google Ads, Blogger / Blogger.com, YouTube, YouTube Studio, Google Chrome, Chrome Web Store, ChromeOS, Chromebook, Googlebook / Aluminium OS, Android, Android XR, Google Play, Google Drive, Google Cloud, and Google Workspace), Apple Inc., Microsoft Corporation, Mozilla Foundation, Huawei Device Co., Valve Corporation, Samsung Electronics, Onyx International, or the FreeBSD Foundation. All product names and platform trademarks remain the property of their respective owners.

---

## 7. Alphabet Full-Ecosystem & Australian / International Legal Compliance Summary

- **Alphabet Inc. & Google LLC:** Independent software attribution, zero implied endorsement, adherence to Google Terms of Service, Google Brand Guidelines, and the Google API Services User Data Policy (Limited Use).
- **Google Antigravity & Google Gemini:** Zero hardcoded API keys, zero automated prompt scraping or safety-filter circumvention, automatic suppression of API-key/private-key/OAuth-secret fields in `content-logic.js` and `content-script.js`, and zero PII across workspace/repository artifacts.
- **Google AdSense & Google Ads:** Zero ad blocking, ad hiding, ad injection, click-fraud/invalid traffic, or billing-field capture; `content-script.js` explicitly excludes `ins.adsbygoogle`, `[data-ad-client]`, `[data-ad-slot]`, and `[id^="google_ads_"]` containers and never executes `fetch()`, `XMLHttpRequest`, `.submit()`, or `.click()`.
- **Blogger (`Blogger.com`), YouTube & YouTube Studio:** Zero automated blog-post spam, zero media stream downloading, zero ad-playback circumvention (`.video-ads`, `.ytp-ad-module`, `ytd-ad-slot-renderer`, and `ytd-promoted-sparkles-web-renderer` explicitly excluded), zero artificial engagement (no scripted likes, comments, views, subscribes, or bulk YouTube Studio mutations), and zero unauthorized API scraping.
- **Chrome Web Store, ChromeOS, Googlebook, Android / Google Play, Android XR, Google Drive, Google Cloud & Google Workspace:** Manifest V3 with zero remotely hosted code, narrowest Non-Sensitive scopes (`openid` + `drive.appdata`), Android `compileSdk = 36` / `targetSdk = 36` / 16 KB ELF alignment / `allowBackup="false"` / `usesCleartextTraffic="false"`, and zero broad Drive/Workspace/Gmail scopes.
- **Australian & International Statutes:** Aligned with the Australian *Privacy Act 1988 (Cth)* & APPs (including APP 8 opt-in cross-border E2EE disclosure, APP 11, APPs 12/13, Part IIIC NDB), *Australian Consumer Law* (Schedule 2 to the *Competition and Consumer Act 2010 (Cth)* without excluding non-excludable consumer guarantees), *Spam Act 2003 (Cth)*, *Copyright Act 1968 (Cth)* (root `LICENSE-MIT` and `LICENSE-APACHE`), *Online Safety Act 2021 (Cth)*, *Disability Discrimination Act 1992 (Cth)*, EU/UK GDPR, EU Digital Services Act (DSA), US COPPA & California CCPA/CPRA, Singapore PDPA, New Zealand Privacy Act 2020, Canada PIPEDA, Brazil LGPD, Japan APPI, and WCAG 2.1 AA / EN 301 549 accessibility standards.
