# Universal Snippet Vault Web PWA (`apps/web-pwa`)

Static, zero-backend, zero-CDN Progressive Web App enabling text-expander snippet management, macro expansion sandbox testing, encrypted offline backups, HLC conflict recovery, and client-side encrypted Google Drive `appDataFolder` sync across **Safari / iOS / iPadOS / visionOS, Chrome / ChromeOS / GoogleBook, Windows, macOS, Linux, Android, and HarmonyOS**.

## Architecture & Security Guarantees

- **Strict CSP & Offline Shell:** Enforces `default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; connect-src 'self' https://www.googleapis.com https://oauth2.googleapis.com` with zero inline scripts and zero third-party CDNs.
- **Rust Wasm Engine & E2EE (`core/wasm`):** Loads `./wasm/text_expander_wasm.js` when compiled with `wasm-pack`, exposing `WasmTriggerEngine::new("webpwa")`, `expand_by_trigger_json`, `encode_compact_index_for_platform`, `wasm_hash_account_sub`, `wasm_derive_key_argon2id`, `wasm_encrypt_xchacha20`, and `wasm_decrypt_xchacha20` wire-compatible with `core/sync`. If `./wasm` is not compiled yet, a deterministic pure-JS fallback handles local trigger matching, and Google Drive E2EE explicitly refuses weak substitutes until the Rust Wasm module is built.
- **Minimal OAuth 2.0 PKCE Scopes:** Uses `buildWebPwaAuthUrl` requesting strictly Non-Sensitive scopes (`openid` and `https://www.googleapis.com/auth/drive.appdata`) with S256 PKCE + CSRF state validation and zero embedded client secrets.
- **Service Worker Hygiene (`sw.js`):** Caches static same-origin shell assets for offline use while never intercepting non-`GET` requests, OAuth callback query URLs, or cross-origin Google API traffic.
- **Compliance & Erasure:** 1-click **Delete Account & Synced Data** deletes all objects in `appDataFolder`, revokes the active OAuth token, clears volatile passphrase inputs, and wipes local IndexedDB storage.

## Optional: Compile Rust Wasm Package for Full Drive E2EE

```bash
wasm-pack build core/wasm --target web --out-dir ../../apps/web-pwa/wasm
```

## Local Static Preview & Automated Tests

Because browser ES modules, CSP headers, and Service Workers require an HTTP(S) origin rather than `file://`, serve `apps/web-pwa` from any static server:

```bash
python3 -m http.server --directory apps/web-pwa 4173
```

Run the automated test suite (requires Node >= 20):

```bash
node --test apps/web-pwa/tests/pwa.test.mjs
```

## Clean Rollback

This PWA lives strictly inside `apps/web-pwa/`. To remove it without affecting any native driver or core crate other than reverting the CI test step, delete `apps/web-pwa/` cleanly.
