# ChromeOS MV3 `chrome.input.ime` Extension (`apps/chromeos`)

## Architecture & Implemented Primitives
- **Manifest V3 Keyboard IME ([manifest.json](manifest.json)):** Declares `"permissions": ["input", "storage", "identity", "alarms"]`, `"input_components"` (`text_expander_chromeos_ime`), `'wasm-unsafe-eval'` CSP, and `"incognito": "split"` with zero remotely hosted code.
- **`chrome.input.ime` Background Driver ([src/ime-driver.js](src/ime-driver.js), [src/background.js](src/background.js)):** Shares the exact driver logic verified in `drivers/chromeos-ime` (`onFocus` password/number/tel suppression, `deleteSurroundingText` + `commitText` replacement, `Ctrl`/`Alt`/`Meta` passthrough, and immediate `Backspace` undo).
- **OAuth 2.0 PKCE & Erasure ([src/chromeos-oauth.js](src/chromeos-oauth.js)):** Restricts redirects to `https://<extension-id>.chromiumapp.org/...` with Non-Sensitive `openid` and `drive.appdata` scopes only, plus one-click vault wipe and OAuth token revocation.
- **Packaging & Compliance ([scripts/package_chromeos_zip.py](scripts/package_chromeos_zip.py)):** Emits gitignored `apps/chromeos/dist/text-expander-chromeos-mv3.zip` and `apps/chromeos/dist/unpacked/` with compiled `wasm/text_expander_wasm.wasm` and store attribution while keeping tracked repository source strictly zero-PII.
- **ARCVM Companion:** Pair with `apps/android` (`InputMethodService`) for Android apps running inside ChromeOS ARCVM.
