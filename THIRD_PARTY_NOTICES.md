# Third-Party Open-Source Software Notices

This repository is dual-licensed under `MIT OR Apache-2.0` (see `LICENSE`, `LICENSE-MIT`, and `LICENSE-APACHE`).
The complete machine-readable CycloneDX 1.5 Software Bill of Materials (SBOM) covering all locked dependencies is tracked at [compliance/sbom.cdx.json](compliance/sbom.cdx.json).

- **Internal Workspace Rust Crates:** `9`
- **Locked External Rust Crates (`Cargo.lock`):** `187`
- **Declared Android Maven Artifacts (`apps/android/app/build.gradle.kts`):** `15`
- **JavaScript / Browser Extension / ChromeOS / Web Vault PWA Runtime Dependencies:** `0` external npm packages (100% zero-dependency standard ES modules + local compiled Rust WebAssembly).

---

## 1. Direct Rust Workspace Dependencies

| Crate | Workspace Version Spec | License | Role |
| :--- | :--- | :--- | :--- |
| `argon2` | `0.5` | MIT OR Apache-2.0 | Password-based Argon2id key derivation (RustCrypto) |
| `base64` | `0.22` | MIT OR Apache-2.0 | Base64 / Base64URL encoding for PKCE and sync envelopes |
| `chacha20poly1305` | `0.10` | Apache-2.0 OR MIT | XChaCha20-Poly1305 AEAD client-side vault encryption (RustCrypto) |
| `rand` | `0.8` | MIT OR Apache-2.0 | CSPRNG nonce, salt, and PKCE verifier generation |
| `rusqlite` | `0.32` | MIT (bundled SQLite is Public Domain) | Local SQLite WAL vault persistence with bundled libsqlite3 |
| `serde` | `1.0` | MIT OR Apache-2.0 | Serialization framework for sync payloads and FFI/Wasm JSON |
| `serde_json` | `1.0` | MIT OR Apache-2.0 | JSON parsing and generation |
| `sha2` | `0.10` | MIT OR Apache-2.0 | SHA-256 hashing for PKCE S256 and pseudonymous subject hashes |
| `thiserror` | `1.0` | MIT OR Apache-2.0 | Typed error derivation across workspace crates |
| `unicode-segmentation` | `1.12` | MIT OR Apache-2.0 | Unicode extended grapheme cluster counting for volatile buffer & cursor offsets |
| `uniffi` | `0.29` | MPL-2.0 | Multi-language FFI bindings generator for Kotlin and Swift |
| `ureq` | `2.10` | MIT OR Apache-2.0 | Synchronous HTTPS client for Google Drive appDataFolder REST transport |
| `uuid` | `1.11` | Apache-2.0 OR MIT | UUID v4 snippet and device identifiers |
| `wasm-bindgen` | `0.2` | MIT OR Apache-2.0 | Rust-to-WebAssembly JS interop bindings for browser/ChromeOS/PWA |
| `zeroize` | `1.8` | Apache-2.0 OR MIT | Deterministic memory scrubbing for volatile keystroke buffers and secrets |

> **Note on `rusqlite` / Bundled SQLite:** `rusqlite` is licensed under the MIT License; its bundled `libsqlite3` C source is dedicated to the Public Domain by the SQLite authors.
> **Note on `uniffi` (`MPL-2.0`):** `uniffi` is used as a file-level library/binding generator under the Mozilla Public License 2.0. Any modifications to MPL-2.0 files themselves remain under MPL-2.0 while the wider workspace remains dual-licensed `MIT OR Apache-2.0`.

---

## 2. Android Platform & Jetpack Dependencies (`apps/android`)

| Group | Artifact | Version | License / Election |
| :--- | :--- | :--- | :--- |
| `androidx.activity` | `activity-compose` | `1.13.0` | Apache-2.0 |
| `androidx.compose` | `compose-bom` | `2026.12.00` | Apache-2.0 |
| `androidx.compose.material3` | `material3` | `bom-managed` | Apache-2.0 |
| `androidx.compose.material3` | `material3-window-size-class` | `bom-managed` | Apache-2.0 |
| `androidx.compose.ui` | `ui` | `bom-managed` | Apache-2.0 |
| `androidx.compose.ui` | `ui-graphics` | `bom-managed` | Apache-2.0 |
| `androidx.core` | `core-ktx` | `1.19.1` | Apache-2.0 |
| `androidx.credentials` | `credentials` | `1.6.0` | Apache-2.0 |
| `androidx.credentials` | `credentials-play-services-auth` | `1.6.0` | Apache-2.0 |
| `androidx.lifecycle` | `lifecycle-runtime-ktx` | `2.11.1` | Apache-2.0 |
| `androidx.work` | `work-runtime-ktx` | `2.12.0` | Apache-2.0 |
| `com.google.android.gms` | `play-services-auth` | `22.0.0` | Android Software Development Kit License |
| `com.google.android.libraries.identity.googleid` | `googleid` | `1.2.1` | Apache-2.0 |
| `junit` | `junit` | `4.13.2` | EPL-1.0 (test-only) |
| `net.java.dev.jna` | `jna` | `5.19.1` | Apache-2.0 (elected under dual LGPL-2.1-or-later OR Apache-2.0) |

---

## 3. Regenerating This Inventory & SBOM

Run the deterministic pure-Python stdlib generator whenever `Cargo.lock` or `apps/android/app/build.gradle.kts` changes:

```bash
python3 compliance/scripts/generate_sbom.py
```
