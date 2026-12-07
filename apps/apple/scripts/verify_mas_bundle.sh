#!/usr/bin/env bash
set -euo pipefail

# Read-only pre-submission verification for a Mac App Store SnipVane .app (or .xcarchive).
# Checks:
#   1. com.apple.quarantine extended attributes (must be absent)
#   2. Universal Binary / architecture slices (lipo -archs)
#   3. Code signature & App Sandbox entitlement presence
#   4. Info.plist required keys (CFBundleIdentifier, LSApplicationCategoryType, ITSAppUsesNonExemptEncryption)
#   5. PrivacyInfo.xcprivacy presence
#
# Usage:
#   ./apps/apple/scripts/verify_mas_bundle.sh /path/to/SnipVane.app

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 /path/to/SnipVane.app" >&2
  exit 2
fi

TARGET="$1"
if [[ "${TARGET}" == *.xcarchive ]]; then
  APP_PATH="$(find "${TARGET}/Products/Applications" -maxdepth 1 -name '*.app' -print -quit)"
  if [[ -z "${APP_PATH}" ]]; then
    echo "ERROR: No .app found inside ${TARGET}/Products/Applications" >&2
    exit 1
  fi
else
  APP_PATH="${TARGET}"
fi

if [[ ! -d "${APP_PATH}" ]]; then
  echo "ERROR: App bundle not found at ${APP_PATH}" >&2
  exit 1
fi

FAIL=0
pass() { echo "[PASS] $1"; }
warn() { echo "[WARN] $1"; }
fail() { echo "[FAIL] $1"; FAIL=1; }

echo "Verifying Mac App Store bundle: ${APP_PATH}"

# 1. Quarantine attribute check
if xattr -lr "${APP_PATH}" 2>/dev/null | grep -q "com.apple.quarantine"; then
  fail "Found com.apple.quarantine attribute (run: xattr -cr \"${APP_PATH}\" before archiving)"
else
  pass "No com.apple.quarantine extended attributes found"
fi

# 2. Architecture check
EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${APP_PATH}/Contents/Info.plist" 2>/dev/null || true)"
EXEC_PATH="${APP_PATH}/Contents/MacOS/${EXEC_NAME}"
if [[ -n "${EXEC_NAME}" && -f "${EXEC_PATH}" ]]; then
  ARCHS="$(lipo -archs "${EXEC_PATH}" 2>/dev/null || true)"
  if [[ "${ARCHS}" == *"arm64"* && "${ARCHS}" == *"x86_64"* ]]; then
    pass "Universal Binary architectures: ${ARCHS}"
  elif [[ "${ARCHS}" == *"arm64"* ]]; then
    warn "Single-architecture build (${ARCHS}); Universal (arm64 x86_64) is recommended for Mac App Store"
  else
    fail "Unexpected architectures: ${ARCHS:-unknown}"
  fi
else
  fail "Main executable missing at ${EXEC_PATH}"
fi

# 3. Code signature & App Sandbox entitlement check
if codesign --verify --deep --strict "${APP_PATH}" >/dev/null 2>&1; then
  pass "codesign --verify --deep --strict passed"
else
  fail "codesign verification failed"
fi

ENTITLEMENTS="$(codesign -d --entitlements - --xml "${APP_PATH}" 2>/dev/null || true)"
if echo "${ENTITLEMENTS}" | grep -q "com.apple.security.app-sandbox"; then
  pass "com.apple.security.app-sandbox entitlement present"
else
  fail "com.apple.security.app-sandbox entitlement missing"
fi

# 4. Info.plist key checks
PLIST="${APP_PATH}/Contents/Info.plist"
for key in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion LSApplicationCategoryType ITSAppUsesNonExemptEncryption; do
  if /usr/libexec/PlistBuddy -c "Print :${key}" "${PLIST}" >/dev/null 2>&1; then
    pass "Info.plist contains ${key}"
  else
    fail "Info.plist missing ${key}"
  fi
done

# 5. PrivacyInfo.xcprivacy check
if [[ -f "${APP_PATH}/Contents/Resources/PrivacyInfo.xcprivacy" ]] || find "${APP_PATH}/Contents" -name "PrivacyInfo.xcprivacy" | grep -q .; then
  pass "PrivacyInfo.xcprivacy found in bundle"
else
  fail "PrivacyInfo.xcprivacy missing from bundle"
fi

if [[ "${FAIL}" -ne 0 ]]; then
  echo "Mac App Store verification FAILED." >&2
  exit 1
fi

echo "Mac App Store verification PASSED."
