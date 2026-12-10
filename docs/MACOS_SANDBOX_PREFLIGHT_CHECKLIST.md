# macOS App Sandbox Pre-Flight Checklist ($0 Local Verification)

Run this zero-cost pre-flight checklist before any Mac App Store submission or major macOS release to catch missing defaults/caches, permission prompts, security-scoped bookmark failures, unused entitlements, and kernel sandbox denials on a clean user profile.

---

## 1. Automated Pre-Flight Verification (Entitlements, Audits & Both XCTest Variants)

Run all four checks from the repository root:

```bash
# 1. Zero-PII, secret, size & WCAG 2.2 AA audits
python3 compliance/scripts/audit_pii_and_size.py
python3 compliance/scripts/verify_wcag22_ui.py

# 2. Full Apple XCTest suite (direct/notarized macOS configuration, including GlobalMacExpander & SandboxPreflightTests)
swift test --package-path apps/apple --scratch-path /tmp/txp-apple-build

# 3. Mac App Store App Sandbox compile-flag XCTest suite (-DMAC_APP_STORE)
swift test --package-path apps/apple --scratch-path /tmp/txp-apple-build-mas -Xswiftc -DMAC_APP_STORE
```

### Minimal Entitlements Verification (`SnipVane-AppStore.entitlements`)
`SandboxPreflightTests.testMacAppStoreEntitlementsContainOnlyMinimalRequiredKeys()` enforces that `apps/apple/SnipVane-AppStore.entitlements` contains **only** these 3 required keys (zero unused keys):
- `com.apple.security.app-sandbox = true`
- `com.apple.security.files.user-selected.read-write = true`
- `com.apple.security.files.bookmarks.app-scope = true`

Verify the compiled archive matches before testing:

```bash
xcodebuild -project apps/apple/SnipVane.xcodeproj \
  -scheme SnipVane \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -archivePath /tmp/SnipVane-Preflight.xcarchive \
  archive

./apps/apple/scripts/verify_mas_bundle.sh /tmp/SnipVane-Preflight.xcarchive
codesign -d --entitlements - --xml /tmp/SnipVane-Preflight.xcarchive/Products/Applications/SnipVane.app
```

---

## 2. Brand-New Clean macOS Standard User Test Protocol

Never rely solely on running inside Xcode (`⌘R`), which injects debugger privileges and reuses developer containers.

1. **Stage the Release `.app` for a clean account:**
   ```bash
   cp -R /tmp/SnipVane-Preflight.xcarchive/Products/Applications/SnipVane.app /Applications/SnipVane.app
   ```
2. **Create a clean Standard user:**
   - Open **System Settings → Users & Groups → Add User…** → choose **Standard** (not Administrator) → create e.g. `SnipVane QA`.
   - Sign into `SnipVane QA` and launch `/Applications/SnipVane.app` by double-clicking it in Finder.
3. **Confirm App Sandbox & stream kernel denials:**
   - In **Activity Monitor** (**View → Columns → Sandbox**), verify `SnipVane` shows **`Yes`**.
   - In Terminal (inside the clean user session), monitor live sandbox denials while testing:
     ```bash
     log stream --style compact --predicate '(eventMessage CONTAINS[c] "SnipVane") OR (subsystem == "com.apple.sandbox" AND eventMessage CONTAINS[c] "deny")'
     ```
4. **Verify all 8 critical user journeys:**
   - **Cold first launch:** Opens cleanly with no login wall and seeds `;date` and `;meet` inside the sandbox container.
   - **Create, edit, copy & macros:** Create `ty` → `Thank you! {{date}} {{time}}`, copy, and paste into TextEdit.
   - **Live Test Pad:** Verify **Word Boundary**, **Delimiter** (`party` untouched, `hello ty` expands), **Immediate**, and **Backspace** undo.
   - **Security-Scoped Bookmark relaunch:** Click **Change Folder…**, choose a folder outside the container (e.g. `~/Documents/SnipVane-Test`), save a snippet, **Quit (`⌘Q`)**, and relaunch — confirm snippets reload immediately with zero permission errors.
   - **External `.md` watch & file open:** Drop a `.md` file into the folder via Finder/TextEdit, verify auto-sync, click **Open `.md` file** and **Reveal in Finder**.
   - **Trash & two-step delete:** Trash one snippet, then run **Delete All Local Snippets & Cache** (typing `Delete`).
   - **Menu Bar & Launch at Login:** Toggle **Launch SnipVane at Login** and copy a snippet from the Menu Bar extra.
   - **Help, Privacy & Legal (`⌘?`):** Verify Match Modes guide, `PRIVACY.md`, `SECURITY.md`, `LICENSE`, `TRADEMARK_NOTICE.md`, and **About** (`Mac App Store (App Sandbox)`).
5. **Clean up:**
   - Confirm zero unexpected `Sandbox: SnipVane(...) deny(...)` lines appeared in `log stream`.
   - Switch back to your main account, delete the temporary `SnipVane QA` user (and its home folder), and remove `/tmp/SnipVane-Preflight.xcarchive`.
