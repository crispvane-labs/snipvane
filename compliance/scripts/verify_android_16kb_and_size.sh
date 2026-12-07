#!/usr/bin/env bash
set -euo pipefail

# Verifies Android shared libraries for 16 KB ELF alignment and measures AAB download size.
# Usage:
#   ./compliance/scripts/verify_android_16kb_and_size.sh <path-to-so-dir-or-aab> [bundletool.jar]

TARGET_PATH="${1:-}"
BUNDLETOOL_JAR="${2:-}"

if [[ -z "${TARGET_PATH}" ]]; then
  echo "Usage: $0 <so-directory-or-app.aab> [bundletool.jar]" >&2
  exit 2
fi

if [[ -d "${TARGET_PATH}" ]]; then
  READELF_BIN="$(command -v llvm-readelf || command -v readelf || true)"
  if [[ -z "${READELF_BIN}" ]]; then
    echo "Error: llvm-readelf or readelf not found on PATH." >&2
    exit 1
  fi
  echo "Checking 16 KB (2**14 / 0x4000) ELF LOAD segment alignment under ${TARGET_PATH}..."
  while IFS= read -r -d '' so_file; do
    align_output="$("${READELF_BIN}" -l "${so_file}" | grep -E "LOAD" || true)"
    if ! grep -Eq "(0x4000|2\*\*14|16384)" <<< "${align_output}"; then
      echo "FAILED 16 KB alignment check: ${so_file}" >&2
      exit 1
    fi
    echo "OK: ${so_file}"
  done < <(find "${TARGET_PATH}" -type f -name "*.so" -print0)
  exit 0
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
