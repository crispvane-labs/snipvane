#!/usr/bin/env bash
set -euo pipefail

# Builds the native macOS SwiftUI SnipVane.app bundle (with bundled text-expander-desktop helper,
# AppIcon.icns, PrivacyInfo.xcprivacy, and root legal/governance docs), ad-hoc signs it (or uses
# SIGN_IDENTITY when provided), and packages a compressed UDZO drag-and-drop macOS .dmg installer.
#
# Usage:
#   ./apps/apple/scripts/package_macos_dmg.sh [OUTPUT_DMG_PATH]
#
# Optional environment variables:
#   APP_VERSION      (default: 0.1.0)
#   SIGN_IDENTITY    (default: "-" for local ad-hoc signing; set to Developer ID for notarization)
#   CARGO_OFFLINE    (default: "0"; set to "1" to pass --offline to cargo)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${APPLE_DIR}/../.." && pwd)"

APP_VERSION="${APP_VERSION:-0.1.0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ARCH="$(uname -m)"
OUT_DMG="${1:-${REPO_ROOT}/dist/SnipVane-${APP_VERSION}-macOS-${ARCH}.dmg}"

TMP_ROOT="$(mktemp -d /tmp/snipvane-dmg-build.XXXXXX)"
trap 'rm -rf "${TMP_ROOT}"' EXIT

SWIFT_SCRATCH="${TMP_ROOT}/swift-release"
RUST_TARGET="${TMP_ROOT}/rust-release"
STAGE="${TMP_ROOT}/stage"
APP="${STAGE}/SnipVane.app"

echo "1/4 Building release SnipVane macOS SwiftUI binary..."
swift build --disable-sandbox -c release \
  --package-path "${APPLE_DIR}" \
  --scratch-path "${SWIFT_SCRATCH}" \
  --product SnipVane

echo "2/4 Building release text-expander-desktop Rust helper..."
CARGO_ARGS=(build --release -p text-expander-desktop)
if [[ "${CARGO_OFFLINE:-0}" == "1" ]]; then
  CARGO_ARGS+=(--offline)
fi
(cd "${REPO_ROOT}" && CARGO_TARGET_DIR="${RUST_TARGET}" cargo "${CARGO_ARGS[@]}")

echo "3/4 Assembling and signing SnipVane.app..."
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources/Legal" "${APP}/Contents/Helpers"
cp "${SWIFT_SCRATCH}/release/SnipVane" "${APP}/Contents/MacOS/SnipVane"
chmod +x "${APP}/Contents/MacOS/SnipVane"
cp "${RUST_TARGET}/release/text-expander-desktop" "${APP}/Contents/Helpers/text-expander-desktop"
chmod +x "${APP}/Contents/Helpers/text-expander-desktop"
cp "${APPLE_DIR}/Sources/TextExpanderAppleCore/Resources/PrivacyInfo.xcprivacy" \
  "${APP}/Contents/Resources/PrivacyInfo.xcprivacy"

for doc in LICENSE PRIVACY.md SECURITY.md TRADEMARK_NOTICE.md THIRD_PARTY_NOTICES.md; do
  if [[ -f "${REPO_ROOT}/${doc}" ]]; then
    cp "${REPO_ROOT}/${doc}" "${APP}/Contents/Resources/Legal/${doc}"
  fi
done

ICON_SRC="${REPO_ROOT}/apps/browser-extension/icons/icon-128.png"
ICON_OUT="${APP}/Contents/Resources/AppIcon.icns"
python3 - "${ICON_SRC}" "${ICON_OUT}" <<'PY'
import pathlib, struct, subprocess, sys, tempfile
src, out_path = sys.argv[1], pathlib.Path(sys.argv[2])
chunks = []
with tempfile.TemporaryDirectory() as td:
    for tag, sz in [(b"icp4",16),(b"icp5",32),(b"icp6",64),(b"ic07",128),(b"ic08",256),(b"ic09",512),(b"ic10",1024)]:
        p = pathlib.Path(td) / f"{sz}.png"
        subprocess.run(["sips","-s","format","png","-z",str(sz),str(sz),src,"--out",str(p)],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        data = p.read_bytes()
        chunks.append(tag + struct.pack(">I", len(data) + 8) + data)
body = b"".join(chunks)
out_path.write_bytes(b"icns" + struct.pack(">I", len(body) + 8) + body)
PY

cat > "${APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>SnipVane</string>
  <key>CFBundleExecutable</key>
  <string>SnipVane</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.crispvane.snipvane</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>SnipVane</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>ITSAppUsesNonExemptEncryption</key>
  <false/>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>SnipVane creates and watches your SnipVane folder in Documents to save each snippet as an individual Markdown (.md) file and auto-sync newly added files.</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Crispvane Labs Contributors. Dual-licensed under MIT OR Apache-2.0.</string>
</dict>
</plist>
EOF

ln -s /Applications "${STAGE}/Applications"
codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP}"
codesign --verify --deep --strict "${APP}"

echo "4/4 Creating and verifying DMG at ${OUT_DMG}..."
mkdir -p "$(dirname "${OUT_DMG}")"
hdiutil create -volname "SnipVane" -srcfolder "${STAGE}" -ov -format UDZO "${OUT_DMG}"
hdiutil verify "${OUT_DMG}"
shasum -a 256 "${OUT_DMG}"
