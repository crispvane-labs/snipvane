# SnipVane — Mac App Store Listing & Submission Copy

Copy-paste-ready metadata for **App Store Connect (macOS)** aligned with the sandboxed `-DMAC_APP_STORE` build (`com.crispvane.snipvane`).

---

## 1. App Information

- **Platform:** macOS
- **App Name (30 chars max):** `SnipVane`
- **Subtitle (30 chars max):** `Local-First Snippet Vault` *(25 chars)*
- **Bundle ID:** `com.crispvane.snipvane`
- **SKU:** `snipvane-macos-001`
- **Primary Category:** `Productivity` (`public.app-category.productivity`)
- **Secondary Category:** `Utilities`
- **Age Rating:** `4+` (No objectionable content, no user-generated public feeds, no ads)

---

## 2. Version Metadata (1.0.10)

### Promotional Text (170 chars max)
> Organize, search, and expand your Markdown text snippets offline with dynamic date, time, and clipboard macros—stored privately on your Mac.

### Keywords (100 chars max, comma-separated, no spaces after commas)
```text
snippet,snippets,text expander,markdown,macros,templates,clipboard,productivity,notes,vault
```
*(89 characters)*

### Description
```text
SnipVane is a fast, privacy-first snippet vault and text expansion workspace for macOS. Keep your reusable replies, code templates, signatures, and Markdown notes organized locally on your Mac—with zero tracking, zero ads, and no mandatory cloud account.

KEY FEATURES
• Local-First Markdown Vault: Each snippet is stored as a clean, human-readable Markdown (.md) file in your chosen folder, making backup and portability effortless.
• Instant Folder Sync: Automatically detects new, renamed, or edited .md files in your snippet folder so your vault stays up to date.
• Flexible Match Modes & Built-In Help Guide: Choose Word Boundary (Space), Delimiter (After Space), or Immediate (Anywhere) per snippet, backed by a plain-English Match Modes guide in Help & Macros and an offline Live Test Pad.
• Dynamic Macros: Expand snippets with live {{date}}, {{time}}, {{clipboard}}, and nested {{snippet:...}} placeholders.
• One-Click Copy & Search: Quickly filter snippets by trigger or keyword and copy expanded output straight to your clipboard.
• Optional End-to-End Encrypted Sync: Keep snippets in sync across devices using client-side encryption via your own Google Drive appDataFolder (never readable by third parties).
• Privacy by Design: SnipVane runs offline by default, collects no analytics or telemetry, and keeps all snippet data under your control.
```

---

## 3. URLs & Contact Placeholders

Replace the domain placeholders below with your live hosted pages from `web/privacy/index.html` and your support page before submitting:

- **Privacy Policy URL:** `https://<your-domain>/privacy`
- **Support URL:** `https://<your-domain>/support`
- **Marketing URL (optional):** `https://<your-domain>/`

---

## 4. App Privacy ("Nutrition Labels")

When completing **App Privacy** in App Store Connect:
- **Does this app collect data?** Select **No, we do not collect data from this app** *(assuming optional Google Drive sync is user-initiated OAuth directly between the user's device and their own Google Drive `appDataFolder`, with zero developer-operated servers or telemetry)*.
- **Tracking:** **No** (`NSPrivacyTracking = false` in `PrivacyInfo.xcprivacy`).

---

## 5. Export Compliance

- **Does your app use encryption?**
  - Set `ITSAppUsesNonExemptEncryption` to `false` in `Info.plist` (already added to `package_macos_dmg.sh` template) if your Mac App Store build only uses standard Apple OS HTTPS/TLS (`URLSession`) and/or standard exempt authentication/data-at-rest APIs.
  - *Note:* If your Mac App Store build enables custom end-to-end encryption (`Argon2id` + `XChaCha20-Poly1305`) for Google Drive sync, verify whether Apple's annual self-classification / French encryption declaration applies before answering **Yes** or **No** in App Store Connect.

---

## 6. App Review Information (Reviewer Notes)

Paste this into **App Store Connect → App Review Information → Notes**:

```text
SnipVane is a sandboxed macOS Markdown snippet vault and text-expansion workspace.

How to test core functionality:
1. Launch SnipVane. On first launch, choose or confirm a local folder for your Markdown (.md) snippets (via the standard macOS file picker) or use the default sandboxed vault.
2. Create a new snippet with a trigger (e.g., ";sig") and body text (you can include macros such as {{date}} or {{time}}).
3. Use the search bar or snippet list to preview the expanded output and copy it to the clipboard.
4. No login or external account is required to use all core features offline. (Optional Google Drive sync uses standard OAuth PKCE to the user's own private appDataFolder.)

Sandbox note:
This Mac App Store build is compiled with -DMAC_APP_STORE and runs strictly within App Sandbox without Accessibility or global CGEventTap keystroke monitoring.
```

## Official Website & Legal Documentation

- **Official Website:** [https://www.crispvanelabs.com/](https://www.crispvanelabs.com/)
