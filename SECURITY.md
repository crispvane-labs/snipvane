# Security Policy — Crispvane Labs Text Replacement Suite

## Supported Versions

Security updates and dependency patches are provided for the latest published store releases and the current protected `main` branch in https://github.com/crispvane-labs.

| Release Track | Supported |
| :--- | :--- |
| Latest release / `main` | Yes |
| Older pre-release snapshots | No |

---

## Reporting a Vulnerability (Coordinated Disclosure)

Please **do not** disclose unpatched security vulnerabilities in public GitHub issues, pull requests, discussions, or public app store reviews.

1. Submit a confidential report via **GitHub Private Vulnerability Reporting** (`Security` -> `Advisories` -> `Report a vulnerability`) at https://github.com/crispvane-labs/text-expander/security/advisories/new *(and the corresponding repository URL after final brand-slug lock)*.
2. Include the affected platform/runtime (Android, iOS/macOS/visionOS, ChromeOS, Cross-Browser MV3 WebExtension, Web Vault PWA, Windows, Linux/BSD, or HarmonyOS NEXT), version/commit SHA, minimal reproduction steps, and security impact.

---

## Response & EU Cyber Resilience Act (CRA, Art. 14) Incident Timelines

To support coordinated vulnerability handling and **EU Cyber Resilience Act (CRA) Article 14** obligations (effective 11 September 2026):

- **Actively Exploited or Critical Vulnerabilities:** Acknowledgement within **24 hours**, supporting EU CRA 24-hour early-warning and 72-hour notification workflows to ENISA and affected users where applicable.
- **Standard Vulnerability Reports:** Initial triage acknowledgement within **72 hours**.
- **Remediation & Provenance Verification:** Confirmed vulnerabilities are patched on an isolated branch, verified against automated Rust/Swift/Node test suites, zero-PII checks (`compliance/scripts/audit_pii_and_size.py`), and CycloneDX SBOM regeneration (`compliance/scripts/generate_sbom.py`), and distributed with updated signed packages and provenance attestations.

---

## Security Architecture Highlights

- Memory-safe shared Rust + WebAssembly core (`core/*`) with bounded 64-grapheme `VolatileKeystrokeBuffer` (`Zeroize` on drop/clear).
- Strict Manifest V3 CSP with zero `eval`, zero `new Function`, and zero remotely hosted executable scripts.
- Client-side **Argon2id + XChaCha20-Poly1305** E2EE over Non-Sensitive Google Drive `spaces=appDataFolder` (`drive.appdata` + `openid` only).
- Automatic secure-field suppression (password, OTP/2FA, payment card, API key, private key, TFN/ABN, screen lock, and elevated UIPI contexts).
