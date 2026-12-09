#!/usr/bin/env bash
set -euo pipefail

# Builds the native macOS SwiftUI SnipVane.app (with AppIcon.icns made from the app's own icon set,
# PrivacyInfo.xcprivacy, and the root legal and governance documents), signs it with the hardened runtime,
# and packages a compressed UDZO drag-and-drop macOS .dmg installer. By default the app is a universal
# binary for Apple silicon and Intel Macs.
#
# Usage:
#   ./apps/apple/scripts/package_macos_dmg.sh [OUTPUT_DMG_PATH]
#
# Optional environment variables:
#   APP_VERSION      (default: MARKETING_VERSION of SnipVane.xcodeproj)
#   BUILD_NUMBER     (default: CURRENT_PROJECT_VERSION of SnipVane.xcodeproj)
#   ARCHS            (default: "arm64 x86_64")
#   SIGN_IDENTITY    (default: "-" for local ad-hoc signing; set to a "Developer ID Application" identity to distribute)
#   NOTARY_PROFILE   (optional: a notarytool keychain profile; with a Developer ID the DMG is then notarized and stapled)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${APPLE_DIR}/../.." && pwd)"
PBXPROJ="${APPLE_DIR}/SnipVane.xcodeproj/project.pbxproj"

project_setting() {
  sed -n "s/^[[:space:]]*$1 = \([^;]*\);/\1/p" "${PBXPROJ}" | head -1
}

APP_VERSION="${APP_VERSION:-$(project_setting MARKETING_VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(project_setting CURRENT_PROJECT_VERSION)}"
if [[ -z "${APP_VERSION}" || -z "${BUILD_NUMBER}" ]]; then
  echo "Set APP_VERSION and BUILD_NUMBER: they could not be read from ${PBXPROJ}" >&2
  exit 1
fi
ARCHS="${ARCHS:-arm64 x86_64}"
read -r -a ARCH_LIST <<< "${ARCHS}"
if [[ ${#ARCH_LIST[@]} -gt 1 ]]; then
  ARCH_LABEL="universal"
else
  ARCH_LABEL="${ARCH_LIST[0]}"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT_DMG="${1:-${REPO_ROOT}/dist/SnipVane-${APP_VERSION}-macOS-${ARCH_LABEL}.dmg}"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/snipvane-dmg-build.XXXXXX")"
trap 'rm -rf "${TMP_ROOT}"' EXIT

SWIFT_SCRATCH="${TMP_ROOT}/swift-release"
STAGE="${TMP_ROOT}/stage"
APP="${STAGE}/SnipVane.app"

echo "1/3 Building release SnipVane ${APP_VERSION} (${BUILD_NUMBER}) for ${ARCHS}..."
SWIFT_ARGS=(build --disable-sandbox -c release --package-path "${APPLE_DIR}" --scratch-path "${SWIFT_SCRATCH}")
for arch in "${ARCH_LIST[@]}"; do
  SWIFT_ARGS+=(--arch "${arch}")
done
swift "${SWIFT_ARGS[@]}" --product SnipVane
BIN_DIR="$(swift "${SWIFT_ARGS[@]}" --show-bin-path)"

echo "2/3 Assembling and signing SnipVane.app..."
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources/Legal"
cp "${BIN_DIR}/SnipVane" "${APP}/Contents/MacOS/SnipVane"
chmod +x "${APP}/Contents/MacOS/SnipVane"
for arch in "${ARCH_LIST[@]}"; do
  lipo "${APP}/Contents/MacOS/SnipVane" -verify_arch "${arch}"
done
# The debug symbols name the folders the app was built in. They go into a .dSYM beside the DMG, which
# symbolicates crash reports, and are taken out of the app.
DSYM="${OUT_DMG%.dmg}.dSYM"
mkdir -p "$(dirname "${OUT_DMG}")"
rm -rf "${DSYM}"
dsymutil "${APP}/Contents/MacOS/SnipVane" -o "${DSYM}"
strip -S -x "${APP}/Contents/MacOS/SnipVane"
cp "${APPLE_DIR}/Sources/TextExpanderAppleCore/Resources/PrivacyInfo.xcprivacy" \
  "${APP}/Contents/Resources/PrivacyInfo.xcprivacy"

for doc in LICENSE PRIVACY.md SECURITY.md TRADEMARK_NOTICE.md THIRD_PARTY_NOTICES.md; do
  if [[ -f "${REPO_ROOT}/${doc}" ]]; then
    cp "${REPO_ROOT}/${doc}" "${APP}/Contents/Resources/Legal/${doc}"
  fi
done

# The icon is made from the app's own icon set, which has every size up to 1024 px.
ICONSET="${TMP_ROOT}/AppIcon.iconset"
mkdir -p "${ICONSET}"
for png in "${APPLE_DIR}/Assets.xcassets/AppIcon.appiconset/"icon_*.png; do
  name="$(basename "${png}")"
  cp "${png}" "${ICONSET}/${name/_2x.png/@2x.png}"
done
iconutil -c icns "${ICONSET}" -o "${APP}/Contents/Resources/AppIcon.icns"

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
  <string>${BUILD_NUMBER}</string>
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
# The hardened runtime is required for notarization and stops other code from being loaded into the app.
CODESIGN_ARGS=(--force --options runtime --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
  CODESIGN_ARGS+=(--timestamp)
fi
codesign "${CODESIGN_ARGS[@]}" "${APP}"
codesign --verify --strict --verbose=2 "${APP}"

echo "3/3 Creating and verifying DMG at ${OUT_DMG}..."
mkdir -p "$(dirname "${OUT_DMG}")"
hdiutil create -volname "SnipVane" -srcfolder "${STAGE}" -ov -format UDZO "${OUT_DMG}"
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
  codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${OUT_DMG}"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "${OUT_DMG}" --keychain-profile "${NOTARY_PROFILE}" --wait
    xcrun stapler staple "${OUT_DMG}"
  fi
fi
hdiutil verify "${OUT_DMG}"
shasum -a 256 "${OUT_DMG}"
