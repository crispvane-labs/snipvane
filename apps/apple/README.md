# Apple Universal App & Keyboard Extension (`apps/apple` — iOS, iPadOS, macOS, visionOS)

Swift 6 package (`TextExpanderApple`) providing the wire-compatible binary `TXPX` codec, low-RAM offline `CompactKeyboardEngine`, Keychain + App Group container store, PKCE OAuth coordinator, SwiftUI vault/spatial views, native macOS `SnipVaneMacApp`, and iOS/iPadOS/visionOS `UIInputViewController` keyboard extension.

## App Store Review & Compliance Alignment (Verified 4 December 2026)

- **Guideline 4.8 (Login Services):** Launches into full **Local-First mode** (`AppleVaultViewModel`) with zero forced onboarding login wall. Optional Google Drive sync lives in Settings using `ASWebAuthenticationSession` (S256 PKCE, `openid` + `drive.appdata` only) on iOS/iPadOS/visionOS or RFC 8252 `127.0.0.1:<port>` loopback on macOS.
- **Guideline 5.1.1(v) (Account Deletion):** Includes 1-tap confirmed **Delete Account & Synced Data** clearing Keychain tokens (`AppleKeychainBacking`), erasing the shared App Group `TXPX` index, and pairing with `../../web/account-deletion/index.html`.
- **Keyboard Extension `< 30 MB` RAM Ceiling (`Allow Full Access OFF`):** `KeyboardExtensionController` operates completely offline reading only `compact_index.txpx`, checks `textDocumentProxy.isSecureTextEntry == true` to skip password fields, and overrides `didReceiveMemoryWarning()` to call `CompactKeyboardEngine.handleMemoryWarning()`.
- **iPadOS & visionOS Quick Picker:** Includes `SpatialSnippetPickerView` for 1-tap snippet expansion and copy/paste alongside Split View and spatial window support.
- **Built-In Plain-English Match Modes Guide:** The macOS **Help & Macros** window (`HelpAndLegalView.swift`, `⌘?`) and the inline hint beside the **Match** dropdown explain **Word Boundary (Space)**, **Delimiter (After Space)**, and **Immediate (Anywhere)** with everyday examples for non-technical users. See also [../../docs/MATCH_MODES_GUIDE.md](../../docs/MATCH_MODES_GUIDE.md).
- **App Sandbox Pre-Flight Verification:** See [../../docs/MACOS_SANDBOX_PREFLIGHT_CHECKLIST.md](../../docs/MACOS_SANDBOX_PREFLIGHT_CHECKLIST.md) for the $0 clean-user macOS App Sandbox checklist, minimal entitlements check (`SandboxPreflightTests`), and `-DMAC_APP_STORE` XCTest verification.
- **Xcode SDK & macOS Distribution:** Built and tested with Swift 6.4.2 / Xcode 27.2 (`>= Xcode 26` App Store Connect baseline). Global `CGEventTap` macOS builds are distributed directly as Universal Hardened-Runtime DMGs using the zero-secrets off-repo notarization helper `scripts/notarize_release.sh` (see [../../docs/MACOS_NOTARIZATION_GUIDE.md](../../docs/MACOS_NOTARIZATION_GUIDE.md)).

## Swift Package Verification, Local DMG & Developer ID Notarization

```bash
swift test --package-path apps/apple --scratch-path /tmp/txp-apple-build
bash -n apps/apple/scripts/build_rust_apple_xcframework.sh
bash -n apps/apple/scripts/package_macos_dmg.sh
bash -n apps/apple/scripts/notarize_release.sh
# Optional local ad-hoc DMG build:
./apps/apple/scripts/package_macos_dmg.sh
# Official Developer ID signed + notarized + Gatekeeper-verified DMG (credentials in local Keychain only):
SNIPVANE_CODESIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)" \
SNIPVANE_NOTARY_PROFILE="snipvane-notary" \
./apps/apple/scripts/notarize_release.sh
```

## Clean Rollback

This Swift package lives completely inside `apps/apple/`. Delete `Package.swift`, `Sources/`, `Tests/`, and `scripts/` under `apps/apple/` (keeping `README.md` if desired) and revert the Apple CI lines in `.github/workflows/ci.yml` and `".build"` / `".swiftpm"` exclusions if no longer needed.
