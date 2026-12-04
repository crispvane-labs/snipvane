# Privacy Policy & Data Handling Notice — Text Expander for ChromeOS

**Effective Date:** 4 December 2026  
**Publisher:** *[Injected from store release packaging parameters]*  
**Privacy Contact:** *[Injected from store release packaging parameters]*

## 1. Local-First & Volatile Keystroke Buffer

- Text expansion runs **100% locally** on your Chromebook via `chrome.input.ime` and compiled Rust WebAssembly (`core/wasm`) or its deterministic local JavaScript fallback.
- Keystrokes typed while the ChromeOS IME is active remain strictly inside a **volatile 64-grapheme memory buffer**. They are never written to disk, never persisted inside `chrome.storage.local`, and immediately wiped upon snippet expansion, `Escape`/arrow navigation, focus loss, pause toggle, or sign-out.
- **Zero Telemetry / Zero Analytics / Zero Remotely Hosted Code:** No analytics SDKs, telemetry pings, or remote scripts exist anywhere in this package.

## 2. Password, PIN & Numeric Field Protection

- Whenever `chrome.input.ime.onFocus` signals `password`, `number`, or `tel` input context types (`shouldDoLearning === false` or sensitive field metadata), the IME immediately clears its transient buffer and bypasses expansion.

## 3. Minimal Manifest V3 Permissions & Optional Google Drive Sync

- **`input` & `input_components`:** Registers the ChromeOS keyboard input method (`onActivate`, `onFocus`, `onKeyEvent`, `deleteSurroundingText`, `commitText`).
- **`storage`:** Stores user-authored snippets and preferences locally in `chrome.storage.local` (and volatile OAuth session tokens strictly in `chrome.storage.session`).
- **`alarms`:** Schedules optional periodic local background maintenance without persistent telemetry.
- **`identity` (Optional Sync):** Uses `chrome.identity.launchWebAuthFlow` with PKCE requesting strictly Non-Sensitive **`openid`** and **`https://www.googleapis.com/auth/drive.appdata`** scopes. Use and transfer of information received from Google APIs adheres strictly to the **Google API Services User Data Policy (Limited Use)**.

## 4. Ecosystem Non-Interference, Legal Rights & One-Click Data Erasure

- **Alphabet Ecosystem Non-Interference:** This IME never blocks, overlays, clicks, or modifies **Google AdSense** or **Google Ads** placements, never downloads media or automates engagement on **YouTube** or **YouTube Studio**, never automates spam on **Blogger.com**, and never scrapes prompts or bypasses safety controls on **Google Gemini** or **Google Antigravity**.
- **Australian & International Legal Compliance:** Consistent with applicable laws — including the **Australian Privacy Act 1988 (Cth) & APPs** (APPs 1–13 & Part IIIC NDB alignment), the **Australian Consumer Law** (Schedule 2 to the *Competition and Consumer Act 2010 (Cth)*, without excluding, restricting, or modifying any non-excludable statutory consumer guarantee), the **Spam Act 2003 (Cth)**, **Copyright Act 1968 (Cth)**, **Online Safety Act 2021 (Cth)**, **EU/UK GDPR**, **EU DSA**, **CCPA/CPRA**, **COPPA**, **Singapore PDPA**, and **New Zealand Privacy Act 2020** — click **Delete Account & Synced Data** in Options to immediately wipe local extension storage and revoke any active Google OAuth session.
