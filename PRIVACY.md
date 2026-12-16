# Privacy Policy — Cross-Platform Text Replacement Suite

**Effective Date:** 5 December 2026  
**Publisher:** Crispvane Labs Contributors  
**Repository & Governance Organization:** https://github.com/crispvane-labs

---

## 1. Zero-PII Local-First Architecture & Zero Keystroke Logging

This software is engineered to run **100% locally** on your device or inside your browser without collecting, storing, selling, or transmitting Personal Identifying Information (PII), browsing history, keystroke logs, crash telemetry, analytics, or advertising identifiers.

- **Bounded Volatile Keystroke Buffer:** Live typed characters remain strictly inside a volatile 64-grapheme in-memory buffer (`Zeroize` on clear or drop). Keystrokes are never written to disk, never uploaded to Google Drive, and never transmitted to any developer server.
- **Zero Publisher Backend:** Crispvane Labs Contributors operates zero backend servers storing user snippets, account profiles, usage telemetry, or analytics.
- **Zero Ads or Remote Executable Code:** No advertising SDKs, behavioral trackers, or remotely hosted executable scripts are bundled on any platform.

---

## 2. Password, Financial, Tax ID & Ecosystem Container Exclusions

- **Desktop & OS Guards:** Expansion pauses automatically during macOS `IsSecureEventInputEnabled()`, Windows UI Automation `UIA_IsPasswordPropertyId` and elevated UIPI windows, OS screen locks (`org.freedesktop.ScreenSaver`, `org.freedesktop.login1`, Windows session lock), SteamOS Gaming Mode, and password-manager prompts.
- **Browser, ChromeOS & Mobile Guards:** Password fields (`type="password"`), OTP/2FA fields (`autocomplete="one-time-code"`), payment card inputs (`autocomplete="cc-*"`), API key, private key, OAuth secret, bank account, and tax identifier fields (including Australian TFN and ABN contexts), nested cross-origin iframes, and ad/media containers (`ins.adsbygoogle`, `[data-ad-client]`, `[id^="google_ads_"]`, `ytd-ad-slot-renderer`, `.video-ads`) are automatically skipped with volatile buffer erasure.
- **Concealed Clipboard Hygiene:** Transient clipboard writes for long phrases set OS concealed/transient markers (`org.nspasteboard.ConcealedType`, `CanIncludeInClipboardHistory = 0`, `x-kde-passwordManagerHint=secret`), and concealed password-manager clipboard payloads are ignored during `{{clipboard}}` macro evaluation.

---

## 3. Optional Google Drive `appDataFolder` Sync & Limited Use

All platforms launch directly into offline local mode without requiring an account login. Cross-device cloud synchronization is strictly opt-in:

- **Non-Sensitive Scopes Only:** Native OS OAuth 2.0 PKCE flows request solely `openid` and `https://www.googleapis.com/auth/drive.appdata`, isolating encrypted sync files inside your own private hidden Application Data folder. Broad Google Drive read or metadata scopes are never requested.
- **Client-Side End-to-End Encryption (E2EE):** Synced triggers, replacement phrases, preferences, and sync metadata are encrypted locally with **Argon2id + XChaCha20-Poly1305** before upload. Browser and PWA sync explicitly refuses weak fallback encryption when verified WebAssembly cryptography is unavailable.
- **Google API Services & Chrome Web Store Limited Use:** Use and transfer to any other app of information received from Google APIs strictly adhere to the **Google API Services User Data Policy** and the **Chrome Web Store User Data Policy**, including all **Limited Use** requirements. Permissions are requested exclusively to deliver the single user-facing purpose of local text expansion and optional user-initiated encrypted sync, never for profiling, tracking, or advertising.

---

## 4. Automated Decision-Making & AI Transparency (Australia APP 1.7–1.9, EU AI Act Art. 50 & Gemini Data Boundary)

- **Australian Privacy Act 1988 (`APP 1.7–1.9`, commencing 10 December 2026):** This software does **not** collect personal information on publisher servers and does **not** arrange for any computer program to use personal information to make, or do a thing substantially and directly related to making, an automated decision that could reasonably be expected to significantly affect individual rights or interests.
- **Australian Statutory Tort for Serious Invasions of Privacy (active 10 June 2025):** The application performs zero silent telemetry, zero unauthorized clipboard, microphone, camera, or location access, and zero background scraping.
- **EU AI Act Article 50 (active 2 August 2026; legacy grace ended 2 December 2026):** This software performs purely deterministic, user-authored text replacement. It does not operate an undisclosed conversational AI system (`Art. 50(1)`) and does not generate or output synthetic media (`Art. 50(2)`).
- **Gemini API Free-vs-Paid Data Boundary:** No Gemini API keys or cloud AI runtime endpoints are bundled in the software; end-user personal or confidential text is never routed to external AI endpoints.

---

## 5. International Privacy, Accessibility, Cybersecurity, Age Signals & Consumer Guarantees

- **GDPR / UK GDPR / CCPA-CPRA / COPPA / EU DSA / APAC Privacy Laws:** Because no remote publisher profile or telemetry database exists, personal data is never sold, shared for cross-context behavioral advertising, or knowingly collected from children. Users retain full local export, reset, and immediate cloud deletion rights.
- **EU Cyber Resilience Act (CRA, Art. 14):** Maintained with a deterministic CycloneDX Software Bill of Materials (`compliance/sbom.cdx.json`) and coordinated 24-hour/72-hour vulnerability response procedures in `SECURITY.md`.
- **European Accessibility Act (EAA) / WCAG 2.2 AA (EN 301 549):** Web, extension, and ChromeOS interfaces target WCAG 2.2 AA compliance including accessible contrast, visible unobstructed keyboard focus, and minimum `24x24` CSS pixel interactive targets.
- **US State App Store Age-Assurance Readiness (Texas SB 2420 & California AB 1043):** This offline productivity utility collects zero raw dates of birth or government IDs. Where any store or jurisdiction requires age-bracket verification, native builds are designed to consume OS-provided signals (**Apple Declared Age Range API** and **Google Play Age Signals API**) rather than collecting personal identity documents.
- **Australian Consumer Law (ACL):** Nothing in this Privacy Policy or the dual open-source license excludes, restricts, or modifies any non-excludable statutory consumer guarantee, right, or remedy under Schedule 2 to the *Competition and Consumer Act 2010 (Cth)* or equivalent mandatory consumer protection statutes.

---

## 6. Deletion Controls & Official Support Channels

- **In-App Deletion:** Select **Settings -> Account & Google Drive Sync -> Delete Account & Synced Data** inside any client to delete every Google Drive `appDataFolder` sync file, revoke the Google OAuth token, and wipe local vault/keychain storage.
- **Standalone Web Deletion:** Follow the no-login instructions in [web/account-deletion/index.html](web/account-deletion/index.html) (or Google Drive Settings -> Manage Apps -> Delete hidden app data).
- **Support & Privacy Inquiries:** Use the official support contact listed on the relevant App Store, Google Play, or Chrome Web Store listing, or open a channel via https://github.com/crispvane-labs.

## Official Website & Legal Documentation

- **Official Website:** [https://www.crispvanelabs.com/](https://www.crispvanelabs.com/)
- **Privacy Policy:** [https://www.crispvanelabs.com/snipvane-privacy](https://www.crispvanelabs.com/snipvane-privacy)
