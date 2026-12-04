# Cross-Browser Manifest V3 Extension (`apps/browser-extension`)

Self-contained, zero-CDN **Manifest V3** browser extension supporting **Google Chrome, ChromeOS, Googlebook, Microsoft Edge, Brave, Arc, Mozilla Firefox, and Apple Safari Web Extension wrappers**, sharing `WasmTriggerEngine::new("webextension")` and wire-compatible Google Drive `appDataFolder` E2EE with the Rust workspace (`core/wasm` and `core/sync`).

## Architecture & Security Highlights

- **Minimal Permissions & Single Purpose:** Declares only `storage`, `identity`, `activeTab`, and `scripting`, with `optional_host_permissions` (`https://*/*` and `http://localhost/*`). Sites only receive auto-expand scripts after explicit user opt-in via the popup's **Enable on This Site** toggle, while 1-click **Insert** works via `activeTab` without granting permanent host access.
- **Zero-PII Tracked Source + Isolated Release Attribution:** Public repository files contain zero personal names, emails, paths, or credentials. `scripts/package_cws_zip.py` assembles a clean store `.zip` inside gitignored `dist/` and stamps authorized publisher attribution only into packaged output when `--publisher-name` and `--publisher-email` are provided.
- **Password & Frame Safety:** `src/content-script.js` skips non-top frames (`window.top !== window.self`) and automatically ignores `<input type="password">`, `one-time-code`, payment `cc-*`, PIN, OTP, and secret inputs.
- **Drive E2EE Integrity:** Uses `identity.launchWebAuthFlow` + S256 PKCE requesting strictly Non-Sensitive scopes (`openid` and `drive.appdata`), with wire-compatible `Argon2id + XChaCha20-Poly1305` encryption via compiled Rust Wasm (`wasm-unsafe-eval` CSP, zero remote scripts).

## Optional: Compile Rust Wasm Package for Full Drive E2EE

```bash
wasm-pack build core/wasm --target web --out-dir ../../apps/browser-extension/wasm
```

## Load Unpacked Locally (Developer Mode)

1. Open **Extensions** in Chrome/Edge/Brave/ChromeOS (`chrome://extensions`) or **Debugging** in Firefox (`about:debugging#/runtime/this-firefox`).
2. Enable **Developer mode**, choose **Load unpacked** (or **Load Temporary Add-on** -> select `manifest.json`), and point to `apps/browser-extension/`.

## Package Store `.zip` & Run Tests

```bash
# Validate archive contents without writing a zip
python3 apps/browser-extension/scripts/package_cws_zip.py --dry-run

# Run extension unit tests (requires Node >= 20)
node --test apps/browser-extension/tests/extension.test.mjs
```

## Clean Rollback

This extension lives completely inside `apps/browser-extension/`. Delete `apps/browser-extension/` (and revert the single CI line if desired) to roll back with zero impact on native targets.
