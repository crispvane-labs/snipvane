# Privacy Policy & Data Handling Notice — Text Expander Extension

**Effective Date:** 4 December 2026  
**Publisher:** *[Injected from store release packaging parameters]*  
**Privacy Contact:** *[Injected from store release packaging parameters]*

## 1. Local-First & Zero-Telemetry Architecture

- All snippet creation, keyword matching, macro evaluation, and text replacement execute **100% locally** inside your browser using compiled WebAssembly (`core/wasm`) or its deterministic local JavaScript fallback.
- Keystrokes typed in editable fields remain inside a **volatile 64-grapheme rolling buffer** in active memory only. They are never saved to disk, never sent to any developer backend, and immediately cleared upon trigger match, tab focus change, `Escape`, pause toggle, or browser shutdown.
- **Zero Analytics / Zero Ads / Zero Tracking:** This extension contains no third-party analytics SDKs, crash reporters, remote scripts, or behavioral advertising trackers.

## 2. Password, Financial, API-Key & Alphabet Ecosystem Safeguards

- Trigger matching and keystroke buffering are **automatically disabled** inside password fields (`<input type="password">`), security/OTP/2FA fields (`autocomplete="one-time-code"`), payment card fields (`cc-*`), API-key/private-key/OAuth-secret/banking/tax-ID fields (including Australian TFN/ABN), cross-origin nested iframes, ad/media containers (`ins.adsbygoogle`, `[data-ad-client]`, `[id^="google_ads_"]`, `ytd-ad-slot-renderer`, `.video-ads`), and any user-excluded hostnames.
- **Alphabet & Web Ecosystem Non-Interference:** This extension never dispatches background `fetch`/`XMLHttpRequest`, `.submit()`, or `.click()` actions on web pages. It never blocks, obscures, injects, clicks, or interferes with **Google AdSense** or **Google Ads**; never downloads media, bypasses ads, scrapes data, or automates engagement on **YouTube** or **YouTube Studio**; never automates spam or publishing on **Blogger.com**; and never scrapes prompts, captures credentials, or circumvents safety rules on **Google Gemini** or **Google Antigravity**.

## 3. Minimal Permissions & Single Purpose

The extension declares strictly minimal Manifest V3 permissions to provide its single purpose (user-triggered text replacement):

- **`storage`:** Stores user-authored snippets, preferences, HLC conflict history, and approved site list locally in `chrome.storage.local` (and volatile OAuth session tokens strictly in `chrome.storage.session`).
- **`activeTab` & `scripting` + `optional_host_permissions`:** Runs text replacement only on active user click (**Insert**) or on specific website origins explicitly enabled by the user. Broad permanent `<all_urls>` host access is never requested.
- **`identity`:** Performs optional OAuth 2.0 PKCE authentication using strictly Non-Sensitive Google Drive `appDataFolder` scope.

## 4. Optional Google Drive `appDataFolder` Sync & Limited Use Disclosure

- Cloud sync is strictly opt-in. If enabled, OAuth 2.0 PKCE requests only **`openid`** and **`drive.appdata`** (never broad Google Drive file-reading scopes).
- **Client-Side End-to-End Encryption (E2EE):** Snippets, preferences, and sync batches are encrypted client-side with **Argon2id + XChaCha20-Poly1305** via compiled Rust Wasm before leaving your device. Weak non-Wasm Drive substitutes are explicitly refused.
- Only a salted SHA-256 hash (`account_sub_hash`) of the OpenID subject identifier appears in cloud sync manifests — no raw names or email addresses are uploaded.
- **Google API Services User Data Policy:** Use and transfer to any other app of information received from Google APIs adheres strictly to the Google API Services User Data Policy, including the **Limited Use** requirements. No user data is sold, shared with advertisers, or readable by developers.

## 5. Australian & International Legal Rights & 1-Click Data Erasure

- In compliance with applicable Australian and international laws — including the **Australian Privacy Act 1988 (Cth) & APPs** (including APP 8 cross-border disclosure for opt-in encrypted Google Drive `appDataFolder` storage, APP 11 security, APPs 12/13 access/erasure, and Part IIIC NDB alignment), the **Australian Consumer Law** (Schedule 2 to the *Competition and Consumer Act 2010 (Cth)*, without excluding, restricting, or modifying any non-excludable statutory consumer guarantee), the **Spam Act 2003 (Cth)**, **Copyright Act 1968 (Cth)**, **Online Safety Act 2021 (Cth)**, **EU/UK GDPR**, **EU DSA**, **CCPA/CPRA**, **COPPA**, **Singapore PDPA**, and **New Zealand Privacy Act 2020** — you retain full control and ownership over your vault.
- Use **Delete Account & Synced Data** in Extension Options to erase all local extension storage, clear session tokens, revoke active Google OAuth tokens, and delete every app file inside Google Drive `appDataFolder` in a single action.
