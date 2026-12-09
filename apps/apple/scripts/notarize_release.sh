#!/usr/bin/env bash
# Copyright 2026 Crispvane Labs Contributors
# SPDX-License-Identifier: MIT OR Apache-2.0
#
# Off-repo Apple Developer ID signing, notarization, stapling, and Gatekeeper
# verification helper for SnipVane macOS Universal DMG releases.
#
# Keeps all Apple IDs, Team IDs, signing certificates, and notarytool credentials
# strictly outside Git in the local macOS Keychain.
#
# One-time local Keychain profile setup (run outside Git):
#   xcrun notarytool store-credentials "snipvane-notary" \
#     --apple-id "<your-apple-id>" \
#     --team-id "<your-team-id>" \
#     --password "<app-specific-password>"
#
# Usage:
#   SNIPVANE_CODESIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)" \
#   SNIPVANE_NOTARY_PROFILE="snipvane-notary" \
#   ./apps/apple/scripts/notarize_release.sh [OUTPUT_DMG_PATH]
#
# Optional environment variables:
#   APP_VERSION      (default: MARKETING_VERSION of SnipVane.xcodeproj)
#   BUILD_NUMBER     (default: CURRENT_PROJECT_VERSION of SnipVane.xcodeproj)
#   ARCHS            (default: "arm64 x86_64")
#   SKIP_TESTS       (default: "0"; set to "1" to skip pre-sign swift test)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${APPLE_DIR}/../.." && pwd)"
PBXPROJ="${APPLE_DIR}/SnipVane.xcodeproj/project.pbxproj"

project_setting() {
  sed -n "s/^[[:space:]]*$1 = \([^;]*\);/\1/p" "${PBXPROJ}" | head -1
}

if [[ -z "${SNIPVANE_CODESIGN_IDENTITY:-}" || "${SNIPVANE_CODESIGN_IDENTITY}" == "-" ]]; then
  echo "ERROR: Set SNIPVANE_CODESIGN_IDENTITY to a valid local 'Developer ID Application: ...' identity." >&2
  echo "       List available identities with: /usr/bin/security find-identity -v -p codesigning" >&2
  exit 1
fi

if [[ "${SNIPVANE_CODESIGN_IDENTITY}" != *"Developer ID Application"* ]]; then
  echo "ERROR: SNIPVANE_CODESIGN_IDENTITY must be a 'Developer ID Application' certificate for direct DMG notarization." >&2
  echo "       Current value: ${SNIPVANE_CODESIGN_IDENTITY}" >&2
  echo "       List available identities with: /usr/bin/security find-identity -v -p codesigning" >&2
  exit 1
fi

if [[ -z "${SNIPVANE_NOTARY_PROFILE:-}" ]]; then
  echo "ERROR: Set SNIPVANE_NOTARY_PROFILE to a local Keychain profile created via 'xcrun notarytool store-credentials'." >&2
  exit 1
fi

if ! /usr/bin/security find-identity -v -p codesigning | grep -Fq "${SNIPVANE_CODESIGN_IDENTITY}"; then
  echo "ERROR: Signing identity not found in local macOS Keychain: ${SNIPVANE_CODESIGN_IDENTITY}" >&2
  echo "       Create/install a 'Developer ID Application' certificate in Xcode -> Settings -> Accounts -> Manage Certificates." >&2
  exit 1
fi

APP_VERSION="${APP_VERSION:-$(project_setting MARKETING_VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(project_setting CURRENT_PROJECT_VERSION)}"
if [[ -z "${APP_VERSION}" || -z "${BUILD_NUMBER}" ]]; then
  echo "ERROR: Could not read MARKETING_VERSION or CURRENT_PROJECT_VERSION from ${PBXPROJ}" >&2
  exit 1
fi

ARCHS="${ARCHS:-arm64 x86_64}"
read -r -a ARCH_LIST <<< "${ARCHS}"
if [[ ${#ARCH_LIST[@]} -gt 1 ]]; then
  ARCH_LABEL="universal"
else
  ARCH_LABEL="${ARCH_LIST[0]}"
fi

OUT_DMG="${1:-${REPO_ROOT}/dist/SnipVane-${APP_VERSION}-macOS-${ARCH_LABEL}.dmg}"
OUT_DIR="$(dirname "${OUT_DMG}")"

echo "==> [1/5] Running repository Zero-PII & size compliance audit..."
python3 "${REPO_ROOT}/compliance/scripts/audit_pii_and_size.py"

if [[ "${SKIP_TESTS:-0}" != "1" ]]; then
  echo "==> [2/5] Running Apple Swift test suite..."
  swift test --package-path "${APPLE_DIR}" --scratch-path /tmp/txp-apple-build
else
  echo "==> [2/5] Skipping Apple Swift test suite (SKIP_TESTS=1)."
fi

echo "==> [3/5] Building, Developer-ID signing, notarizing, and stapling SnipVane ${APP_VERSION} (${BUILD_NUMBER})..."
APP_VERSION="${APP_VERSION}" \
BUILD_NUMBER="${BUILD_NUMBER}" \
ARCHS="${ARCHS}" \
SIGN_IDENTITY="${SNIPVANE_CODESIGN_IDENTITY}" \
NOTARY_PROFILE="${SNIPVANE_NOTARY_PROFILE}" \
  "${SCRIPT_DIR}/package_macos_dmg.sh" "${OUT_DMG}"

if [[ ! -f "${OUT_DMG}" ]]; then
  echo "ERROR: Expected notarized DMG not found at ${OUT_DMG}" >&2
  exit 1
fi

echo "==> [4/5] Validating stapled notarization ticket & Gatekeeper assessment..."
/usr/bin/xcrun stapler validate "${OUT_DMG}"
/usr/bin/hdiutil verify "${OUT_DMG}" >/dev/null
/usr/sbin/spctl -a -vv -t open --context context:primary-signature "${OUT_DMG}"

echo "==> [5/5] Refreshing post-staple SHA256SUMS.txt..."
(
  cd "${OUT_DIR}"
  /usr/bin/shasum -a 256 "$(basename "${OUT_DMG}")" > "SHA256SUMS.txt"
)

echo "==> PASS: Notarized, stapled, Gatekeeper-verified DMG ready at: ${OUT_DMG}"
echo "==> Checksum recorded in: ${OUT_DIR}/SHA256SUMS.txt"
