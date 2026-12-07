# Cross-Platform Text Replacement App — Revised Master Architecture & Execution Plan

**Target GitHub Enterprise Organization:** https://github.com/crispvane-labs (**Crispvane Labs**, paid GitHub Enterprise plan, zero-PII contributor governance via GitHub `users.noreply.github.com` identity)  
**Repository Slug:** `crispvane-labs/snipvane` *(renamed from working engineering slug `crispvane-labs/text-expander` after Phase 1 Step 3 `SnipVane` brand lock)*  
**Core OSes:** ChromeOS, Googlebook (Aluminium OS), HarmonyOS NEXT, Android, iPadOS, macOS, iOS, Windows, and Linux  
**Extended Runtimes, Architectures & Form Factors:** Cross-Browser WebExtensions (Chrome, Edge, Brave, Arc, Firefox, Safari), Universal Snippet Vault Web App / PWA, Windows ARM64 & Linux ARM64, GMS-free Android Forks (GrapheneOS, LineageOS, `/e/OS`) & Fire OS Tablets, Foldables / Samsung DeX / Android E-Ink Tablets (Boox, Bigme), Apple visionOS, Android XR, SteamOS / Linux Gaming Handhelds (Desktop Mode), and FreeBSD / OpenBSD Desktops  
**Cloud Sync:** Optional client-side encrypted **Google Drive (`spaces=appDataFolder`)** for user data, account metadata, preferences, trigger keywords, and replacement phrases  
**Policy, Regulatory & Workflow Baseline Verified:** 5 December 2026 *(aligned to the 5-Phase / 13-Step Best-Practice End-to-End Workflow Blueprint)*

---

## 1. Shared Rust Core + Native OS / WebAssembly Drivers

All business logic lives in a **nine-crate Rust Cargo workspace** (five shared `core/*` crates plus `apps/desktop` and three native OS driver crates) consumed natively per OS or compiled to WebAssembly (`wasm32-unknown-unknown`):

| Crate | Compilation Target | Consumers | Responsibility |
| :--- | :--- | :--- | :--- |
| **`core/engine`** | Native + `wasm32` | All platforms & runtimes | `PlatformKind` (14 concrete platform/runtime targets + `Unknown`, including `SteamOS`/`GrapheneOS`/`FireOS`/`DeX` aliases), `TriggerEngine` + `expand_by_trigger` (1-click picker evaluation), `VolatileKeystrokeBuffer` (`Zeroize` on clear/drop), macro engine (`{{date}}`, `{{time}}`, `{{clipboard}}`, nested `{{snippet:...}}` recursion limit 5, `$|` cursor placement), `HlcTimestamp`. |
| **`core/storage`** | Native (`sqlite` feature) + `wasm32` (`default-features = false`) | All platforms & runtimes | SQLite WAL vault (`snippets`, `account_meta`, `user_prefs`, `sync_outbox`, `sync_state`, `conflict_history`) + `TXPX` read-only `CompactIndex` with per-platform filtering (`encode_for_platform`). |
| **`core/sync`** | Native (plus shared PKCE URL/token contracts) | All platforms & runtimes | Google Drive API v3 `spaces=appDataFolder` sync (`drive.appdata` + `openid` only), `Argon2id` + `XChaCha20-Poly1305` E2EE, immutable delta uploads, `changes.list` pull, HLC LWW merge + local conflict history, `If-Match` compaction, RFC 8252 loopback + custom-scheme + WebExtension (`chromiumapp.org` / `allizom.org` / Safari) + Web PWA PKCE helpers, and full account/cloud deletion. |
| **`core/ffi`** | UniFFI (`cdylib`/`staticlib`) + C-ABI | Android, Googlebook, Android XR, Fire OS, iOS, iPadOS, macOS, visionOS, **HarmonyOS NEXT** | UniFFI Kotlin & Swift bindings (`FfiPlatformKind`, `TextExpanderCore`, `expand_by_trigger`) + `txp_core_*` C-ABI ([text_expander_c_abi.h](../core/ffi/include/text_expander_c_abi.h)) for HarmonyOS NEXT NAPI wrappers (`aarch64-unknown-linux-ohos`, `x86_64-unknown-linux-ohos`). |
| **`core/wasm`** | `wasm32-unknown-unknown` (`wasm-bindgen`) | **ChromeOS**, **Googlebook Chrome**, **Cross-Browser WebExtensions**, **Web Vault PWA** | `WasmTriggerEngine` (`process_char_json`, `expand_by_trigger_json`, `encode_compact_index_for_platform`, `TXPX` loader) and Argon2id + XChaCha20-Poly1305 vault encryption with zero SQLite C dependencies. |

---

## 2. Google Drive `appDataFolder` E2EE Sync Protocol (Zero Custom Server)

- **Scope Discipline (Verified 5 Dec 2026):** Request only `https://www.googleapis.com/auth/drive.appdata` (**Non-Sensitive**) and `openid`. This isolates encrypted app data inside the hidden application folder and **avoids restricted-scope verification and annual CASA security audits**.
- **File Layout inside `spaces=appDataFolder`:**
  - `manifest.json` — Non-PII sync header (`schema_version`, SHA-256 `account_sub_hash`, `active_snapshot_id`, `sync_epoch`, `e2ee_enabled`, `kdf_params`).
  - `account_prefs.enc` — Client-side encrypted `AccountSyncMeta` (`device_id`, `device_label`, `platform: PlatformKind`) + `UserPreferences`.
  - `snapshot_<epoch>.enc` — Compacted encrypted full snippet + account/prefs vault.
  - `delta_<device_id>_<wall_ms>_<counter>.enc` — Immutable per-device mutation batches uploaded after a short edit debounce.
- **Conflict Safety:** Offline concurrent edits on different devices resolve deterministically by `HlcTimestamp` while saving the superseded version to local `conflict_history` so no phrase is ever silently lost. Deletions replicate via tombstones.

---

## 3. Complete Expanded Platform, Architecture & Device Matrix

| Platform / Runtime | Input Replacement Mechanism | Google OAuth & Secure Token Storage | Store / Packaging & Key Technical Rules (5 Dec 2026) |
| :--- | :--- | :--- | :--- |
| **Android (Mobile, Foldables, DeX, E-Ink)** | Play-safe `InputMethodService` default (`AccessibilityService` omitted); adaptive DeX/foldable layout + zero-animation high-contrast E-Ink theme; hide soft keyboard when Bluetooth keyboard attaches | Credential Manager + `AuthorizationClient` (**Android Keystore**); **auto-fallback to system-browser PKCE** (`build_custom_scheme_auth_url`) on **GMS-free forks (GrapheneOS, LineageOS, `/e/OS`) & Fire OS Tablets** | **Google Play AAB:** `targetSdk 36` (Android 16 mandatory since 31 Aug 2026), **NDK r28+ 16 KB ELF alignment**, `< 25 MB` download (`bundletool`, cap 200 MB base), R8 shrinking, in-app + public web Account Deletion, Play Age Signals API readiness, and **personal-account Closed Testing (`16–20` opted-in active testers for 14 continuous days)** before Production Access. |
| **Googlebook (Aluminium OS)** | Unified bare-metal Android `InputMethodService` (`onEvaluateInputViewShown() == false` with physical keyboard; preserve `Ctrl`/`Alt`/`Meta`/Quick Insert) **+** Chrome MV3 companion | Same as Android + `launchWebAuthFlow` for Chrome companion | **Google Play AAB:** Must ship **both `arm64-v8a` and `x86_64`** 16 KB ELF aligned `.so` binaries + resizable Compose desktop windows. |
| **Android XR** | `InputMethodService` + `InputConnection` inside floating spatial Jetpack XR / SceneCore panels; gaze/pinch & raycast focus | Same as Android (`CredentialManager` + `AuthorizationClient` / Keystore) | Test non-bottom-anchored panel positioning and spatial pointer focus inside Android XR SDK. |
| **ChromeOS** | **MV3 `chrome.input.ime`** (`core/wasm`) **+** Android IME inside **ARCVM** | `chrome.identity.launchWebAuthFlow` (`*.chromiumapp.org` + PKCE) / `chrome.storage.local` | **Chrome Web Store ZIP:** Max `2 GB`, MV3 only, **zero remotely hosted code**, comment-free root `manifest.json`, omitted `"author"`, `description <= 132 chars`, `< 5 MB` script modularity, CWS Unlisted/Trusted Tester staging. |
| **Cross-Browser WebExtensions (Chrome, Edge, Brave, Arc, Firefox, Safari)** | **MV3 content script** (`beforeinput` / `input` / `Range` / `contenteditable` replacement) + popup picker powered by `core/wasm` (works on IT-locked corporate Windows/macOS where native hooks are blocked) | `build_web_extension_auth_url` (`*.chromiumapp.org`, Firefox `*.extensions.allizom.org`, Safari custom scheme + PKCE) | **Chrome Web Store / Edge Add-ons / Firefox AMO / Safari:** Zero remotely hosted code, `'wasm-unsafe-eval'` CSP, `< 200 MB` ZIP and `< 5 MB` per `.js` file (AMO portability), skip password/OTP/payment/ad containers, CWS Unlisted/Trusted Tester staging. |
| **Web App / Universal Snippet Vault PWA** | Zero-backend static PWA running `core/wasm` (`expand_by_trigger_json`) + 1-click Copy for library/university/kiosk/BSD/locked terminals | `build_web_pwa_auth_url` (HTTPS + PKCE, `drive.appdata`), WebCrypto / IndexedDB encrypted cache | Static HTTPS hosting + Service Worker offline vault + Account Deletion button + WCAG 2.2 AA compliance. |
| **HarmonyOS NEXT (5 / 6)** | `@kit.IMEKit` `InputMethodExtensionAbility` + NAPI C++ bridge calling `core/ffi` C-ABI (`aarch64-unknown-linux-ohos` / `x86_64-unknown-linux-ohos`) | **GMS-free OAuth 2.0 + PKCE:** System browser (`ohos.want.action.viewData`) + custom URI scheme; **`@kit.AssetStoreKit` + HUKS** | **Huawei AppGallery `.app`:** Max `4 GB`, per-device `.hap` limits, mandatory pre-OAuth disclosure dialog, TLS 1.3 declarations in `module.json5`. |
| **iOS & iPadOS** | `UIInputViewController` (`< 30 MB` RAM, offline-only with Full Access OFF) + iPadOS Split View Picker (`expand_by_trigger`) | `ASWebAuthenticationSession` + PKCE; **Apple Keychain** | **Apple App Store:** **Xcode 26+ / iOS 26 SDK+** (mandatory since 28 Apr 2026), mandatory signed **`PrivacyInfo.xcprivacy`** privacy manifest, **Guideline 4.8** (Local-First default) & **5.1.1(v)** deletion parity, 2026 Age Rating & **Declared Age Range API** readiness, **TestFlight** staging. |
| **Apple visionOS** | Shared SwiftUI + `core/ffi` floating **Spatial Snippet Picker Window** (`expand_by_trigger`), spatial keyboard scenes | `ASWebAuthenticationSession` + PKCE; **Apple Keychain** | **Apple App Store (visionOS):** Xcode 26+ SDK + signed `PrivacyInfo.xcprivacy` + TestFlight staging. |
| **macOS** | `CGEventTap` + `CGEventPost` + `AXUIElement` + `IsSecureEventInputEnabled()` | System browser RFC 8252 loopback PKCE; **macOS Keychain** | **Developer ID signed + Apple Notarized `.dmg`/`.pkg`** with Hardened Runtime (Mac App Store sandbox blocks `CGEventTap`). |
| **Windows (x64 & ARM64)** | `SetWindowsHookEx(WH_KEYBOARD_LL)` (< 300 ms -> worker thread) + `SendInput` (`KEYEVENTF_UNICODE`, `dwExtraInfo`) + UIA password guard; native **`aarch64-pc-windows-msvc`** binaries/TSF DLLs for Snapdragon X / Copilot+ PCs | System browser RFC 8252 loopback PKCE; **DPAPI / Credential Manager** | **Code-signed MSIX / installer** (both x64 and ARM64) + Microsoft Store + `winget`; document UIPI elevation boundary. |
| **Linux (x64, ARM64 & SteamOS Desktop) + BSD (FreeBSD / OpenBSD)** | Wayland-first (`zwp_input_method_v2` / `libei` / `evdev`+`uinput` gated via `#[cfg(target_os = "linux")]`) + X11 fallback (`XI2`/`XTest`); native **`aarch64-unknown-linux-gnu`**; Steam Deck / Bazzite **Desktop Mode** supported (Gaming Mode Gamescope uses Steam overlay keyboard); BSD runs POSIX X11/Wayland paths | System browser RFC 8252 loopback PKCE; **`libsecret` / Secret Service** | **Flatpak**, **AppImage**, `.deb`, `.rpm`, **AUR**, FreeBSD ports; clear volatile buffer on screen lock. |

---

## 4. Deliberately Out-of-Scope Platforms (Skipped)

These categories are intentionally excluded because of OS security blocks, absent public third-party IME APIs, safety restrictions, or minimal typing utility (users on unsupported devices can still view/copy snippets via the **Web Vault PWA** where a browser exists):

- **Smart TVs & Streaming Boxes (`tvOS`, `Android TV / Google TV`, `Amazon Vega OS / Fire TV`, `Tizen`, `webOS`):** D-pad remote typing; systems such as **Amazon Vega OS** (`inputd`) and unrooted **Fire TV** restrict or block third-party system-wide IMEs without privileged system signatures.
- **Smartwatches (`watchOS`, `Wear OS`):** Minimal freeform typing (dominated by voice dictation/preset replies) and strict extension/background ceilings.
- **Automotive (`CarPlay`, `Android Auto`):** Driver-distraction safety rules strictly prohibit custom keyboards and manual typing utilities.
- **Closed E-Ink Notebooks (`reMarkable`, `Kindle Scribe`) & Legacy Mobile OSes (`KaiOS`, `Sailfish OS`, `Ubuntu Touch`):** Closed input ecosystems lacking public third-party IME APIs or negligible market demand.

---

## 5. Feasibility, Pros/Cons & Threat Model (5 December 2026 Gate)

### Architectural Pros & Cost Neutrality
- **Single Memory-Safe Core:** Sharing one Rust + Wasm engine (`core/*`) across 14 concrete platform/runtime targets eliminates trigger, macro, HLC conflict, and E2EE wire-format drift.
- **Zero Custom Server & Near-Zero Breach Surface:** Local-first execution with zero telemetry, zero analytics, and zero custom backend eliminates server hosting bills and central PII databases. Optional cloud sync uses Non-Sensitive Google Drive `spaces=appDataFolder` (`drive.appdata` + `openid`), avoiding annual CASA Tier 2/3 verification fees.
- **GitHub Enterprise Governance (`https://github.com/crispvane-labs`):** Paid GitHub Enterprise unlocks private Repository Rulesets (`deletion`, `non_fast_forward`, `pull_request`, `required_status_checks`), organization-wide `.github` governance templates and hooks, 50,000 Actions minutes/month, and SLSA Artifact Attestation provenance prior to any public release.

### Candid Cons & Platform Constraints
- **Google Play Personal Account Soak Time:** Personal Google Play developer accounts created on or after 13 November 2023 require **Closed Testing** with at least 12 opted-in testers continuously for 14 days (target **16–20 testers** as a drop-off buffer) before Production Access unlocks.
- **Desktop OS Sandboxing & Signing Overhead:** Global macOS `CGEventTap` cannot run inside the Mac App Store sandbox (requires external Developer ID signing + Apple Notarization); Windows medium-integrity `WH_KEYBOARD_LL` hooks respect UIPI and cannot inject into elevated Admin windows; iOS `UIInputViewController` enforces a strict `< 30 MB` RAM ceiling.
- **Multi-Store Review Coordination:** Submitting Android, Apple, ChromeOS, Cross-Browser MV3, and HarmonyOS packages in parallel multiplies screenshot, privacy-form, and DSA disclosure upkeep unless automated from one unified source of truth.

### Threat Model, Abuse & Store-Rejection Mitigations
- **Keystroke & Credential Leakage:** Mitigated by bounded 64-grapheme `VolatileKeystrokeBuffer` (`Zeroize` on clear/drop), automatic secure/password/OTP/payment/API-key/TFN/ABN input suppression, concealed clipboard tags, and screen-lock buffer resets.
- **Macro Recursion / Prompt-Injection & Abuse Vectors:** Deterministic user-authored snippet engine only (no autonomous LLM execution or untrusted remote prompt execution); nested `{{snippet:...}}` macros are capped at `MAX_MACRO_DEPTH = 5`.
- **Store Rejection Triggers:**
  - *Trademark / Passing-Off:* Working slug *"Text Expander"* collides with Smile's registered `TextExpander` trademark in Nice Class 9 & Class 42; mitigated by mandatory **Phase 1 Step 3 coined brand clearance & rename** before store submission or public GitHub flip.
  - *Manifest V3 Remote Code / Ad Interference:* Mitigated by zero `eval`/`new Function`/remote `<script>` tags, bundled local Wasm binary, zero background `fetch`/`XMLHttpRequest` calls in content scripts, and runtime DOM exclusions for AdSense/Google Ads/YouTube ad containers.
  - *Dual-Target PII Boundary:* Git-tracked code, docs, assets, and commit history remain **100% zero-PII** (`Crispvane Labs Contributors` via GitHub `users.noreply.github.com`); store-required publisher contact details are injected strictly into untracked `dist/` release artifacts at build time.

---

## 6. Legal, Regulatory & Alphabet Ecosystem Compliance Matrix (5 December 2026)

### Australian Statutory Compliance
- **Privacy Act 1988 (Cth) & APPs — Automated Decision-Making (`APP 1.7–1.9`, commencing 10 December 2026, zero transition period):** Root `PRIVACY.md` and `web/privacy/index.html` explicitly disclose that this local-first utility collects zero personal information on publisher servers and does **not** use personal information in any computer program to make or substantially assist automated decisions significantly affecting individual rights or interests.
- **Statutory Tort for Serious Invasions of Privacy (active 10 June 2025):** Enforced via zero silent telemetry, zero unauthorized clipboard/camera/microphone/location scraping, and strict user-initiated opt-in for optional Drive sync.
- **Australian Consumer Law (ACL — Competition and Consumer Act 2010):** Never exclude, restrict, or modify non-excludable statutory consumer guarantees; eliminate brand passing-off risk (ACL s 18) through formal IP Australia Nice Class 9 & Class 42 clearance in Step 3.
- **Copyright Act 1968, Spam Act 2003 & Online Safety Act 2021:** Clean dual OSS licensing (`MIT OR Apache-2.0`) with third-party attribution (`THIRD_PARTY_NOTICES.md`), zero unsolicited electronic messaging, and zero UGC/social feed surface.

### International Regulatory Compliance
- **EU AI Act Article 50 (active 2 Aug 2026; legacy grace ended 2 Dec 2026):** App performs deterministic user-authored text replacement only (zero undisclosed AI chatbot interaction and zero synthetic media output); documented explicitly in `PRIVACY.md`.
- **EU Cyber Resilience Act (CRA, Art. 14 — vulnerability reporting active 11 Sept 2026; full CRA 11 Dec 2027):** Maintain a machine-readable **CycloneDX/SPDX SBOM** (`compliance/sbom.cdx.json`), root `SECURITY.md` pointing to GitHub Private Vulnerability Reporting, and operational readiness for **24-hour early warning / 72-hour notification to ENISA** on actively exploited vulnerabilities.
- **European Accessibility Act (EAA) / WCAG 2.2 AA (EN 301 549):** Enforce semantic labels (TalkBack/VoiceOver), full keyboard focus navigation, `>= 4.5:1` contrast, `2.4.11 Focus Not Obscured`, and **`2.5.8 Target Size (Minimum) >= 24x24 CSS px`** across extension, ChromeOS, PWA, and static web UIs.
- **GDPR / UK GDPR / EU DSA / CCPA-CPRA / COPPA / US State OS Age Laws:** Complete store EU DSA Trader/Non-Trader status, preserve verifiable in-app + static HTTPS account/sync deletion, and support OS age-bracket signals (**Apple Declared Age Range API** & **Google Play Age Signals API** for Texas SB 2420 active 4 June 2026 and California AB 1043 effective 1 Jan 2027) instead of collecting raw DOB or government ID PII if age-gated functionality is ever introduced.

### Alphabet & Google Ecosystem Compliance
- **Alphabet / Google Brand Guidelines:** Explicit independent non-affiliation disclaimers in root `TRADEMARK_NOTICE.md`, store release kits, and static Privacy Policy.
- **Gemini API Free-vs-Paid Data Boundary:** App bundles zero Gemini API keys and makes zero runtime calls to cloud AI endpoints (100% deterministic local engine); development workflows prioritize free/local models and never transmit end-user PII to unpaid external endpoints.
- **Google Play, Chrome Web Store, AdSense/AdMob, Blogger.com, Google Ads & YouTube:** Strict adherence to Play API 36 / 16 KB / Data Safety, CWS MV3 Single Purpose & Limited Use, zero ad SDKs (no IAB TCF CMP required while ad-free; runtime content-script guards avoid AdSense/Google Ads/YouTube ad containers), zero unauthorized YouTube/Blogger scraping, and mandatory **YouTube Studio Altered or Synthetic Content** disclosure if any AI-assisted demo media is ever published.

---

## 7. Revised Master Execution Plan (5 Phases / 13 Steps — 5 December 2026 Blueprint & GitHub Enterprise)

> **Status Legend:** `[x]` Completed & Verified | `[~]` Partially Completed (Specific Gaps Listed) | `[ ]` Outstanding

### Phase 1 — Discovery, Regulatory Architecture & Early Brand Clearance
- `[x]` **Step 1 — Problem Framing & Zero-PII Local-First Architecture:** Defined local-first cross-platform text replacement across 14 `PlatformKind` targets with zero backend servers, volatile `Zeroize` keystroke buffers, and optional client-side Argon2id + XChaCha20-Poly1305 Drive `appDataFolder` sync.
- `[x]` **Step 2 — Feasibility Plan, Pros/Cons/Threat Model & `5 December 2026` Policy Gate:** Documented in Sections 3, 5, and 6 above covering 2026 platform baselines, Australian/international statutes, and Alphabet ecosystem policies.
- `[~]` **Step 3 — Multi-Jurisdiction Trademark, Common-Law & Namespace Clearance:** Brand locked as **`SnipVane`** (Rank 1 in [BRAND_CLEARANCE_DOSSIER.md](BRAND_CLEARANCE_DOSSIER.md)). Direct IP Australia ATMS (`0` hits across 5 word/part/boolean queries, `0` in Nice Class 9/42) and TM Checker (`SnipVane`, Class 9 `software`, `0` identical marks, `20` broad partial-prefix/suffix similarity flags) verification completed on 7 December 2026. Codebase renamed: Android/Googlebook/Android XR namespace + `applicationId` `com.crispvane.snipvane`, OAuth custom schemes `com.crispvane.snipvane.oauth` (Android) / `com.crispvane.snipvane` (Apple, HarmonyOS), Apple Keychain `com.crispvane.snipvane.vault` + App Group `group.com.crispvane.snipvane`, HarmonyOS `bundleName` `com.crispvane.snipvane`, ChromeOS IME engine `snipvane_chromeos_ime`, and all user-facing display names. Deliberately unchanged (non-user-facing): Rust crate names `text-expander-*`, FFI type `TextExpanderCore`, `txp_core_*` C-ABI symbols, release artifact filenames, and the brand-neutral Firefox Gecko UUID. Remaining: production domain registration, optional IP Australia TM Headstart, and registering production OAuth clients with the new redirect schemes.

### Phase 2 — Zero-PII Scaffolding, Iterative Secure Build & Accessibility
- `[x]` **Step 4 — Isolated Workspace, Zero-PII Local Git & Dual-Target Build Split:**
  - `[x]` Private GitHub Enterprise repo https://github.com/crispvane-labs/snipvane (originally initialized as `crispvane-labs/text-expander` with clean zero-PII history authored by `Crispvane Labs Contributors` via GitHub `users.noreply.github.com`), `.github/CODEOWNERS`, `.github/dependabot.yml`, and `.github/workflows/zero-pii-audit.yml`; Dual-Target untracked `dist/` store packaging implemented.
  - `[x]` Local workspace re-pointed to https://github.com/crispvane-labs/snipvane (retired personal repository archived and local `legacy` remote removed), repo-local identity `Crispvane Labs Contributors`, and org `.githooks/pre-commit` enabled via `scripts/setup-zero-pii-git.sh`.
- `[x]` **Step 5 — Iterative Modular Development & WCAG 2.2 AA Accessibility:**
  - `[x]` 9-crate Rust workspace (`33` unit tests, `-D warnings`), `wasm-pack` (`270 KB`) Argon2id + XChaCha20-Poly1305 browser verification, ChromeOS & Cross-Browser MV3 extensions, Web Vault PWA, Apple SwiftPM (`5` tests), Android API 36 / 16 KB scaffolds, and HarmonyOS NEXT C++17 C-ABI bridge complete.
  - `[x]` Automated **WCAG 2.2 AA** hardening & static verification (`compliance/scripts/verify_wcag22_ui.py`: `2.5.8` `>= 24x24` CSS px minimum target sizes, `2.4.7`/`2.4.11` Focus Visible & Not Obscured, `1.4.11` `>= 3:1` focus contrast, dark-mode parity, and `1.4.3` `>= 4.5:1` contrast) verified across extension, ChromeOS, PWA, and static web pages.

### Phase 3 — OWASP Hardening, Supply-Chain Provenance & Unified RC Audit
- `[x]` **Step 6 — OWASP Hardening, SBOM, Metadata Stripping & Root Governance Pack:**
  - `[x]` OWASP MASVS / MV3 Strict CSP hardening, EXIF/PNG chunk stripping (`IHDR`/`IDAT`/`IEND` only), `Cargo.lock` pinning, and binary size discipline verified.
  - `[x]` Added all 6 governance/compliance artifacts: `apps/apple/Sources/TextExpanderAppleCore/Resources/PrivacyInfo.xcprivacy` (wired into `apps/apple/Package.swift`), root `LICENSE`, root `PRIVACY.md` (+ mirrored `web/privacy/index.html` with 10 Dec 2026 `APP 1.7–1.9` ADM, statutory privacy tort, EU AI Act Art. 50, CWS Limited Use, and ACL guarantees), root `SECURITY.md` (EU CRA Art. 14 24h/72h intake), root `TRADEMARK_NOTICE.md`, `THIRD_PARTY_NOTICES.md`, and deterministic CycloneDX 1.5 `compliance/sbom.cdx.json` (`compliance/scripts/generate_sbom.py`).
- `[x]` **Step 7 — Unified Release-Candidate (RC) Audit, E2E Verification & Trademark Delta Check:**
  - `[x]` `audit_project.py --strict` passes `0` errors / `0` warnings on `--target cws` (zero-PII and publisher-stamped store archives), `--target android`, and `--target ios`; `audit_pii_and_size.py --skip-dist` reports `0` findings; CI (`6/6`) and Cross-OS Release Artifacts (`7/7`) workflows pass green.
  - `[x]` Cleaned untracked local Rust `target/` debug cache and completed live IP Australia ATMS & TM Checker pre-submission trademark delta check on 7 December 2026 *(note: export clean locally authored zero-PII Git history prior to Phase 5 Step 12 Public flip to resolve PR #2 GitHub squash-committer entry)*.

### Phase 4 — Private GitHub Enterprise Backup, Staged Store Review & Phased Public Launch
- `[x]` **Step 8 — Private GitHub Enterprise Backup, CI Provenance & Security Verification `[Touch ID required]`:**
  - `[x]` Private repository https://github.com/crispvane-labs/snipvane provisioned on paid GitHub Enterprise with active `main` Repository Rulesets (`deletion`, `non_fast_forward`, `pull_request`, `required_status_checks`), SHA-pinned Actions, `.github/CODEOWNERS`, `.github/dependabot.yml`, and `.github/workflows/zero-pii-audit.yml`.
  - `[x]` Added SHA-pinned **`actions/attest-build-provenance`** v4.2.2 to `.github/workflows/release-artifacts.yml` with job-scoped `id-token: write` + `attestations: write` (top-level stays `contents: read`) and verified live `refs/heads/main`-anchored SLSA v1 provenance (`release-artifacts.yml` run `47694377282` via `gh attestation verify`).
  - `[x]` Enabled GitHub Enterprise **Secret Scanning & Push Protection** on the repository and archived the retired personal repository.
- `[~]` **Step 9 — Hosted Privacy Policy, Store Readiness Kit & Staged Track Submission `[Touch ID required]`:**
  - `[x]` Copy-paste store console questionnaire kit finalized in [STORE_SUBMISSION_ANSWERS.md](STORE_SUBMISSION_ANSWERS.md), live HTTPS Privacy Policy (`https://snipvane.pages.dev/privacy/`) and Account Deletion (`https://snipvane.pages.dev/account-deletion/`) pages deployed on Cloudflare Pages, branded `SnipVane` `1280x800` 24-bit no-alpha PNG screenshots + publisher-stamped CWS `.zip` bundles staged in gitignored `dist/`, native macOS `SnipVaneMacApp` (Markdown folder auto-sync, Help/Privacy/Legal/About UI, two-step `Delete` failsafe, reproducible `package_macos_dmg.sh`) verified, and local native mobile cross-compile toolchains verified (`Xcode 27.2` + universal `TextExpanderFFI.xcframework`; Android NDK r28c `28.2.13676358` + `bundletool 1.18.3` + 16 KB ELF `.so` verified).
  - `[ ]` Register custom brand domain (optional upgrade from `snipvane.pages.dev`) and production Google Cloud OAuth Client IDs (`drive.appdata` + `openid`).
  - `[ ]` Compile & sign off-repo release binaries (Android `.aab` verified via `bundletool`; Xcode `.ipa` + Developer ID notarized macOS `.dmg`; code-signed Windows x64/ARM64 MSIX; DevEco `.app`), complete store forms, and submit to staged tracks: **Google Play Closed Testing (`16–20` active opted-in testers for 14 continuous days -> Production Access)**, **Apple TestFlight**, and **Chrome Web Store Unlisted / Trusted Tester**.
- `[ ]` **Step 10 — Store Reviewer Approval & Zero-Regression Remediation Loop:** Apply any reviewer-requested edits on a tracked PR branch in `crispvane-labs`, re-run Step 7 automated tests and `audit_project.py --strict`, sync the private RC tag, and resubmit until formal approval.
- `[ ]` **Step 11 — Phased Public Store Rollout & Live Smoke Test `[Touch ID required]`:** Promote approved listings via phased percentage rollout (`10% -> 25% -> 50% -> 100%` where supported on Play, App Store, and Chrome Web Store) and install live store builds to verify production integrity and instant halt/rollback readiness.

### Phase 5 — Public GitHub Release & Day-2 Compliance Operations
- `[ ]` **Step 12 — Zero-PII History Audit, Brand Reservation & Public GitHub Flip `[Touch ID required]`:** Sync final store-approved commits to private GitHub Enterprise, verify `git log -p` and `audit_project.py --target github --strict` (`0` errors, `0` warnings), confirm `TRADEMARK_NOTICE.md` excludes brand name/logos/icons/store assets from `MIT OR Apache-2.0`, verify Repository Rulesets + Secret Scanning + Push Protection + `SECURITY.md` Private Vulnerability Reporting, and flip visibility to **Public** under `https://github.com/crispvane-labs` after fresh Touch ID authorisation.
- `[ ]` **Step 13 — Day-2 Live Health, EU CRA Vulnerability Readiness & Policy Drift Cadence:** Monitor telemetry-free store vitals (Android Vitals, Xcode Organizer, Chrome Web Store dashboard), maintain **EU CRA Art. 14** 24h/72h security patch and ENISA notification readiness via `SECURITY.md`, and re-verify date-stamped store SDKs, size caps, and Australian/international/Alphabet rules at the start of every future release cycle.
