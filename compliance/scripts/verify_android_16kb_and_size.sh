#!/usr/bin/env bash
set -euo pipefail

# Verifies Android shared libraries for devices with 16 KB memory pages, and measures AAB download size.
# For a directory, verify_android_16kb_elf.py checks every .so file under it: each ELF LOAD segment must be
# aligned to a multiple of 16 KB (0x4000), and the RELRO region must not share a 16 KB page with writable data
# or code, which Android would make read-only along with it. The check fails when it finds no .so file.
# Usage:
#   ./compliance/scripts/verify_android_16kb_and_size.sh <path-to-so-dir-or-aab> [bundletool.jar]

TARGET_PATH="${1:-}"
BUNDLETOOL_JAR="${2:-}"

if [[ -z "${TARGET_PATH}" ]]; then
  echo "Usage: $0 <so-directory-or-app.aab> [bundletool.jar]" >&2
  exit 2
fi

if [[ -d "${TARGET_PATH}" ]]; then
  PYTHON_BIN="$(command -v python3 || true)"
  if [[ -z "${PYTHON_BIN}" ]]; then
    echo "Error: python3 not found on PATH." >&2
    exit 1
  fi
  exec "${PYTHON_BIN}" "$(dirname "${BASH_SOURCE[0]}")/verify_android_16kb_elf.py" "${TARGET_PATH}"
fi

if [[ -f "${TARGET_PATH}" && "${TARGET_PATH}" == *.aab ]]; then
  if [[ -z "${BUNDLETOOL_JAR}" || ! -f "${BUNDLETOOL_JAR}" ]]; then
    echo "Provide path to bundletool.jar as the 2nd argument to inspect ${TARGET_PATH}." >&2
    exit 2
  fi
  tmp_apks="$(mktemp -t app_size_check.XXXXXX.apks)"
  trap 'rm -f "${tmp_apks}"' EXIT
  java -jar "${BUNDLETOOL_JAR}" build-apks \
    --bundle="${TARGET_PATH}" \
    --output="${tmp_apks}" \
    --overwrite
  echo "Compressed download size breakdown (target < 25 MB; mobile-data warning at 200 MB):"
  java -jar "${BUNDLETOOL_JAR}" get-size total --apks="${tmp_apks}"
  exit 0
fi

echo "Unsupported target: ${TARGET_PATH}" >&2
exit 2
