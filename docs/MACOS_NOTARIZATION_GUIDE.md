# macOS Developer ID Signing & Notarization Guide (Zero Secrets in Git)

This guide explains how to build, Developer-ID sign, notarize, staple, and Gatekeeper-verify direct-download macOS Universal `.dmg` releases of **SnipVane** using `apps/apple/scripts/notarize_release.sh` while keeping all Apple IDs, Team IDs, certificates, and credentials strictly outside Git in your local macOS Keychain.

---

## Why Use Direct Developer ID Notarization?

SnipVane's full macOS edition uses system-wide `CGEventTap` + Accessibility expansion, which is not permitted inside the Mac App Store App Sandbox. Distributing the Universal `.dmg` directly via GitHub Releases with **Developer ID Application** signing + **Apple Notarization** ensures macOS Gatekeeper accepts SnipVane cleanly on any Mac without "unidentified developer" warnings.

---

## One-Time Local Setup (Outside Git)

### 1. Create a `Developer ID Application` Certificate in Xcode
1. Open **Xcode → Settings (`⌘,`) → Accounts** and select your paid Apple Developer account.
2. Click **Manage Certificates…** → click **`+`** → choose **Developer ID Application**.
3. Verify the certificate is installed in your local macOS Keychain:
   ```bash
   /usr/bin/security find-identity -v -p codesigning
   ```
   Confirm an entry matching `"Developer ID Application: <Your Name> (<TEAMID>)"` appears.

### 2. Store a Local `notarytool` Keychain Profile
1. Sign in to your Apple Account web portal and generate an **App-Specific Password** (label it e.g. `notarytool`).
2. Save your notarization profile once into your local macOS Keychain (never commit this command or its values to Git):
   ```bash
   xcrun notarytool store-credentials "snipvane-notary" \
     --apple-id "<your-apple-id>" \
     --team-id "<your-team-id>" \
     --password "<app-specific-password>"
   ```
   *Tip:* You can reuse the same local Keychain profile and `Developer ID Application` certificate across multiple macOS apps under the same Apple Developer team.

---

## Building & Notarizing a Release DMG

Run the fail-fast helper script from the repository root, passing your local signing identity and Keychain profile as environment variables (optionally specifying an off-repo output path so release binaries stay out of the Git working tree):

```bash
SNIPVANE_CODESIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)" \
SNIPVANE_NOTARY_PROFILE="snipvane-notary" \
./apps/apple/scripts/notarize_release.sh /path/to/release-artifacts/SnipVane-1.0.6-macOS-universal.dmg
```

### What `notarize_release.sh` Enforces Automatically
1. **Fail-Fast Guards:** Refuses to run if `SNIPVANE_CODESIGN_IDENTITY` is empty, ad-hoc (`-`), not a `Developer ID Application` certificate, missing from the local macOS Keychain, or if `SNIPVANE_NOTARY_PROFILE` is unset.
2. **Pre-Sign Audits & Tests:** Runs `compliance/scripts/audit_pii_and_size.py` and `swift test --package-path apps/apple` *(pass `SKIP_TESTS=1` only if tests were just executed on the identical commit)*.
3. **Universal Build, Sign, Notarize & Staple:** Invokes `apps/apple/scripts/package_macos_dmg.sh` to build `arm64` + `x86_64`, strip debug symbols into an external `.dSYM`, sign with Hardened Runtime (`--options runtime`) + secure `--timestamp`, package a compressed UDZO `.dmg`, submit via `xcrun notarytool submit --wait`, and staple the ticket (`xcrun stapler staple`).
4. **Post-Staple Verification:** Runs `xcrun stapler validate`, `hdiutil verify`, and Gatekeeper assessment (`spctl -a -vv -t open --context context:primary-signature`).
5. **Post-Staple Checksum:** Writes a fresh `SHA256SUMS.txt` alongside the stapled `.dmg` (stapling updates the `.dmg` bytes, so always publish the post-staple SHA-256).

---

## Troubleshooting

- **Checking a notarization rejection log:**
  ```bash
  xcrun notarytool log "<submission-id>" --keychain-profile "snipvane-notary"
  ```
- **Clean local rollback:** `notarize_release.sh` never commits, pushes, or modifies tracked source files. To remove generated artifacts, delete the output directory you passed (or `dist/`).
