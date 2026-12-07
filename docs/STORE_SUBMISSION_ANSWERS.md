# SnipVane Store Submission Answer Kit (Copy-Paste Console Reference)

> **Zero-PII Tracked Reference:** This document contains exact, copy-pasteable store console questionnaire answers for **SnipVane** across the **Chrome Web Store**, **Google Play Console**, and **Apple App Store Connect**. Live public HTTPS legal URLs are deployed at `https://snipvane.pages.dev/privacy/` (`[PRIVACY_POLICY_URL]`) and `https://snipvane.pages.dev/account-deletion/` (`[ACCOUNT_DELETION_URL]`). Keep personal publisher details outside version control and substitute `[PUBLISHER_NAME]` and `[SUPPORT_EMAIL]` directly in each store console at submission time.
>
> **Companion Reference:** See [STORE_RELEASE_KITS.md](./STORE_RELEASE_KITS.md) for architecture summaries, legal disclaimers, and HarmonyOS / Desktop / BSD distribution notes.

---

## 1. Chrome Web Store Console (`SnipVane — Snippet Vault` & `SnipVane for ChromeOS`)

### 1.1 Store Listing Metadata
- **Package 1 (`apps/browser-extension`):**
  - **Name:** `SnipVane — Snippet Vault`
  - **Manifest Summary (126 / 132 chars):**
    `Expand text triggers locally with password-field protection and optional end-to-end encrypted Google Drive appDataFolder sync.`
  - **Category:** Productivity
  - **Language:** English
  - **Upload Package (locally staged, publisher-attributed):** `dist/cws-upload/snipvane-mv3-store.zip`
  - **Screenshots (`1280x800`, 24-bit RGB PNG, no alpha):** `apps/browser-extension/dist/store-assets/screenshot-{1,2,3}-*.png`
- **Package 2 (`apps/chromeos`):**
  - **Name:** `SnipVane for ChromeOS`
  - **Manifest Summary (119 / 132 chars):**
    `ChromeOS input-method text expander with password-field protection and optional end-to-end encrypted Google Drive sync.`
  - **Category:** Productivity
  - **Language:** English
  - **Upload Package (locally staged, publisher-attributed):** `dist/cws-upload/snipvane-chromeos-mv3-store.zip`
  - **Screenshots (`1280x800`, 24-bit RGB PNG, no alpha):** `apps/chromeos/dist/store-assets/screenshot-{1,2}-*.png`

### 1.2 Privacy Practices — Single Purpose Statement
Paste verbatim into the **Single purpose description** field:

> Expands user-defined text shortcuts into replacement phrases locally inside user-approved editable fields or the active ChromeOS input method, with optional client-side end-to-end encrypted sync backed strictly by Google Drive `appDataFolder`.

### 1.3 Privacy Practices — Permission Justifications

| Permission / Host Scope | Applies To | Exact Copy-Paste Justification |
| :--- | :--- | :--- |
| `storage` | Both extensions | Stores user-authored snippet templates, trigger preferences, HLC conflict logs, and user-approved origin lists locally in `chrome.storage.local`, and transient OAuth access tokens strictly in volatile `chrome.storage.session`. No keystrokes or browsing history are stored. |
| `identity` | Both extensions | Runs user-initiated OAuth 2.0 PKCE (`chrome.identity.launchWebAuthFlow`) requesting only the Non-Sensitive `openid` and `https://www.googleapis.com/auth/drive.appdata` scopes so encrypted vault files remain isolated inside the user's hidden Google Drive application folder. |
| `activeTab` | `SnipVane — Snippet Vault` | Allows the user to insert a chosen snippet on demand or explicitly opt in the current tab's origin via the toolbar popup without requiring permanent access to all websites. |
| `scripting` | `SnipVane — Snippet Vault` | Registers `src/content-script.js` only on origins explicitly approved by the user ("Enable on This Site") so local trigger expansion runs strictly where permitted, automatically skipping password, OTP/2FA, payment-card, API-key, ad, and cross-origin iframe fields. |
| `optional_host_permissions` (`https://*/*`, `http://localhost/*`) | `SnipVane — Snippet Vault` | Requested only when the user clicks "Enable on This Site" in the popup or Options page, granting per-origin opt-in for automatic text expansion on specific web apps or local development servers while leaving all other origins untouched. |
| `input` (`input_components`: `snipvane_chromeos_ime`) | `SnipVane for ChromeOS` | Registers the ChromeOS keyboard input method (`SnipVane (US)`) to observe committed characters in `chrome.input.ime.onKeyEvent`, suppress expansion in `password`/`number`/`tel` fields on `onFocus`, and perform local replacement via `deleteSurroundingText` + `commitText`. |
| `alarms` | `SnipVane for ChromeOS` | Schedules periodic lightweight MV3 service-worker maintenance checks without maintaining persistent background pages. |

### 1.4 Remote Code, Data Collection, Limited Use & EU DSA
- **Are you using remote code?**
  - Select: **No, I am not using remote code.**
  - Note: All JavaScript and compiled Rust WebAssembly binaries are bundled locally inside the `.zip` archive under strict MV3 CSP (`script-src 'self' 'wasm-unsafe-eval'; object-src 'self';`).
- **What user data do you plan to collect from users now or in the future?**
  - Leave **all 9 categories unchecked** (Personally identifiable information, Health information, Financial and payment information, Authentication information, Personal communications, Location, Web history, User activity, Website content).
  - Rationale: Zero developer-operated servers exist. Snippets remain local by default, and optional Google Drive `appDataFolder` sync encrypts vault blobs client-side (`Argon2id + XChaCha20-Poly1305`) directly between the user's browser and the user's own Google Drive account.
- **Data Usage Certifications (check all 3):**
  - [x] I do not sell or transfer user data to third parties, outside of the approved use cases.
  - [x] I do not use or transfer user data for purposes that are unrelated to the item's single purpose.
  - [x] I do not use or transfer user data to determine creditworthiness or for lending purposes.
- **Privacy Policy URL:** `[PRIVACY_POLICY_URL]`
- **Google API Services User Data Policy (Limited Use):** Confirm strict adherence (`openid` + `drive.appdata` only; zero third-party sharing; zero AI/ML training on user snippets).
- **EU Digital Services Act (DSA) Account Disclosure:**
  - Complete the **Trader / Non-Trader** declaration directly in the Chrome Web Store Developer Console **Account** tab (never embed personal address/phone details in source control or `.zip` packages). If distributing free without commercial monetization, select **Non-trader** (or **Trader** if operating as a registered business/monetized publisher, entering required DSA contact details only in the console).

---

## 2. Google Play Console (`com.crispvane.snipvane`)

### 2.1 App Identity & Store Listing
- **Application ID:** `com.crispvane.snipvane`
- **App Name:** `SnipVane`
- **Category:** Productivity
- **Privacy Policy URL:** `[PRIVACY_POLICY_URL]`
- **Account & Synced Data Deletion URL:** `[ACCOUNT_DELETION_URL]`
- **Support Contact:** `[SUPPORT_EMAIL]`

### 2.2 Data Safety Form Matrix
- **Does your app collect or share any of the required user data types?**
  - Select: **No**
  - *Review rationale:* SnipVane operates zero developer-operated backend servers, zero analytics/crash SDKs, and zero ad SDKs. Snippets are stored locally in Android Keystore-protected storage (`allowBackup="false"`, `usesCleartextTraffic="false"`). Optional Google Drive `appDataFolder` sync encrypts vault files client-side (`Argon2id + XChaCha20-Poly1305`) directly to the user's own Google Drive account; the developer never receives, processes, or accesses user data or encryption keys.
- **Account Creation & Deletion Disclosure:**
  - Does your app allow users to create an account? **No** (the app uses local-first storage by default; optional sync authenticates with the user's existing Google account via Google Credential Manager / `AuthorizationClient` or system-browser PKCE).
  - Deletion path provided anyway for full transparency: Both in-app **Delete Account & Synced Data** and the public no-login deletion page at `[ACCOUNT_DELETION_URL]` permanently delete Drive `appDataFolder` objects, revoke OAuth tokens, and wipe local SQLite/Keystore state.

### 2.3 IARC 2026 Age Rating & Regional Age Signals
- **Target Audience & Content:** General Productivity / Utility (select **18+, 16–17, 13–15** or **Everyone / 3+** as appropriate; **not** designed primarily for children under 13 -> **Families Policy: No**).
- **IARC Content Questionnaire Answers:**
  - Violence / Fear / Sexuality / Gambling / Controlled Substances / Profanity: **No**
  - Users interact / share content publicly: **No**
  - Shares user physical location: **No**
  - Digital purchases / in-app purchases: **No** (update if monetization is later added)
  - Unrestricted web browsing / AI-generated content: **No** (deterministic local text replacement; zero generative AI)
- **Play Age Signals API (Texas SB 2420 / California AB 1043 / Regional Age Assurance):**
  - SnipVane is a general-purpose local-first productivity utility with no social feed, no user-to-user messaging, no in-app purchases, and no age-restricted content. If future builds introduce paid subscriptions or age-gated features in applicable US states, integrate the official Google Play Age Signals API prior to enabling those features.

### 2.4 Permissions, App Access & Reviewer Notes
Paste into **App content -> App access** and **Release notes / Reviewer instructions**:

> **App Access:** All core text-expansion, snippet vault, and local keyboard (`InputMethodService`) features work immediately offline without signing in.
>
> **IME Architecture (`BIND_INPUT_METHOD`):** SnipVane registers `TextExpanderImeService` as a standard Android Input Method (`android.permission.BIND_INPUT_METHOD`). It does **not** request or declare `AccessibilityService`, `QUERY_ALL_PACKAGES`, or `REQUEST_INSTALL_PACKAGES`. Password, PIN, OTP, and sensitive input types (`InputType.TYPE_TEXT_VARIATION_PASSWORD`, `TYPE_TEXT_VARIATION_VISIBLE_PASSWORD`, `TYPE_TEXT_VARIATION_WEB_PASSWORD`, `TYPE_NUMBER_VARIATION_PASSWORD`) automatically clear the volatile matching buffer and suppress expansion.
>
> **Optional Cloud Sync:** Google Drive `appDataFolder` sync is optional inside Settings and requests only `openid` and `https://www.googleapis.com/auth/drive.appdata`. All vault data is encrypted client-side before upload.

### 2.5 Personal-Account Closed Testing Readiness Tracker (Play Policy Requirement)
For personal Google Play developer accounts created after November 2023, Google Play requires **at least 12 opted-in testers continuously for 14 days** before applying for Production access (target **16–20 testers** to preserve safety margin against opt-outs):

- [ ] Upload signed `arm64-v8a` + `x86_64` `.aab` (`compileSdk = 36`, `targetSdk = 36`, 16 KB ELF verified) to **Closed testing** track.
- [ ] Enrol `16–20` real testers (email list or Google Group) and confirm opt-in via Play testing link.
- [ ] Track `14` continuous calendar days of active opted-in testing with feedback notes logged.
- [ ] Submit **Apply for production access** questionnaire (describe tester recruitment, feedback incorporated, and production readiness checks).

---

## 3. Apple App Store Connect (`iOS / iPadOS / visionOS` & macOS Notarization)

### 3.1 App Identity & Privacy Manifest Alignment
- **Bundle Identifier:** `com.crispvane.snipvane`
- **App Group:** `group.com.crispvane.snipvane`
- **Keychain Service:** `com.crispvane.snipvane.vault`
- **Privacy Manifest (`PrivacyInfo.xcprivacy` verified in repo):**
  - `NSPrivacyTracking`: `false`
  - `NSPrivacyTrackingDomains`: `[]`
  - `NSPrivacyCollectedDataTypes`: `[]`
  - `NSPrivacyAccessedAPITypes`:
    - `NSPrivacyAccessedAPICategoryFileTimestamp` -> Reason `C617.1` (accessing timestamps of files inside the app container / App Group)
    - `NSPrivacyAccessedAPICategorySystemBootTime` -> Reason `35F9.1` (measuring monotonic elapsed intervals for local trigger timing)

### 3.2 App Privacy Nutrition Label Answers
- **Do you or your third-party partners collect data from this app?**
  - Select: **No, we do not collect data from this app.**
  - Displays on store listing as: **Data Not Collected**.
- **Privacy Policy URL:** `[PRIVACY_POLICY_URL]`
- **Support URL:** `[SUPPORT_URL]`

### 3.3 2026 Age Rating & Declared Age Range API
- **Apple 2026 Age Rating Questionnaire:**
  - All violence, sexual/nudity, profanity, horror, gambling, substance, medical/wellness, unrestricted web access, and user-generated content sharing items: **None / No**.
  - Expected Rating: **4+**.
- **Declared Age Range API (Apple iOS 26 / regional age-assurance readiness):**
  - SnipVane contains no age-restricted content, no social networking, no ad tracking, and no in-app purchases. No age-gating restriction is required for core local-first snippet expansion; monitor regional mandates if paid tiers are introduced later.

### 3.4 App Review Notes (Guideline 4.8, Guideline 5.1.1(v), Keyboard Extension & visionOS)
Paste into **App Review Information -> Notes**:

> **Local-First Mode (Guideline 4.8):** SnipVane launches directly into full Local-First mode with no login wall and no account creation required. All snippet authoring, search, and keyboard expansion work 100% offline. Optional Google Drive `appDataFolder` sync (`ASWebAuthenticationSession` + OAuth 2.0 PKCE) is available inside Settings strictly for users who choose to sync an end-to-end encrypted vault backup to their own Google Drive.
>
> **Data & Sync Deletion (Guideline 5.1.1(v)):** Users who enable optional Google Drive sync can disconnect, revoke OAuth tokens, permanently delete all `appDataFolder` backup objects, and wipe local Keychain/App Group vault state in one tap via Settings -> Delete Account & Synced Data, or via `[ACCOUNT_DELETION_URL]`.
>
> **Custom Keyboard Extension (`UIInputViewController`):** The keyboard extension runs 100% offline with **Allow Full Access = OFF**. It reads only compact read-only `TXPX` indexes from App Group `group.com.crispvane.snipvane`, automatically suppresses expansion in secure text fields (`isSecureTextEntry == true`), and handles `didReceiveMemoryWarning()` cleanly within iOS keyboard memory limits.
>
> **visionOS:** Includes the floating `SpatialSnippetPickerView` window for quick snippet insertion.

### 3.5 TestFlight & macOS Notarization Pre-Submission Checklist
- [ ] Profile iOS Keyboard Extension resident memory in Xcode Instruments (`< 30 MB` target peak RSS) with **Allow Full Access = OFF**.
- [ ] Archive with Xcode 26+ (iOS 26+ SDK) and upload to **TestFlight** internal/external testing.
- [ ] For standalone macOS (`drivers/macos-daemon` global `CGEventTap` build distributed outside the Mac App Store): sign with **Developer ID Application**, enable **Hardened Runtime**, and verify **Apple Notarization** (`xcrun notarytool submit --wait` + `xcrun stapler staple`) before shipping `.dmg` / `.pkg`.
