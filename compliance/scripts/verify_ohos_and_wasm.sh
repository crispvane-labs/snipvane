#!/usr/bin/env bash
set -euo pipefail

# Verifies ChromeOS MV3 + WebAssembly extension packages and HarmonyOS NEXT (.so / .app) artifacts.
# Usage:
#   ./compliance/scripts/verify_ohos_and_wasm.sh <chrome-ext-dir-or-ohos-dir-or-app>

TARGET_PATH="${1:-}"
MAX_APPGALLERY_APP_BYTES=4294967296  # 4 GiB HarmonyOS AppGallery .app hard cap

if [[ -z "${TARGET_PATH}" ]]; then
  echo "Usage: $0 <chrome-extension-dir | ohos-so-dir | harmony-package.app>" >&2
  exit 2
fi

if [[ -d "${TARGET_PATH}" && -f "${TARGET_PATH}/manifest.json" ]]; then
  echo "Validating ChromeOS Manifest V3 extension directory: ${TARGET_PATH}"
  python3 - "${TARGET_PATH}" <<'PY'
import json, pathlib, sys

ext_dir = pathlib.Path(sys.argv[1])
manifest_path = ext_dir / "manifest.json"
data = json.loads(manifest_path.read_text(encoding="utf-8"))

if data.get("manifest_version") != 3:
    raise SystemExit("FAILED: manifest_version must be 3")

desc = data.get("description", "")
if not isinstance(desc, str) or len(desc) > 132:
    raise SystemExit(f"FAILED: description must be <= 132 chars (got {len(desc)})")

csp = data.get("content_security_policy", {}).get("extension_pages", "")
if "wasm-unsafe-eval" not in csp:
    raise SystemExit("FAILED: extension_pages CSP must allow wasm-unsafe-eval for Rust Wasm")

for html_file in ext_dir.rglob("*.html"):
    txt = html_file.read_text(encoding="utf-8", errors="ignore")
    if "https://" in txt and "<script" in txt:
        raise SystemExit(f"FAILED: remote script check triggered in {html_file}")

wasm_files = list(ext_dir.rglob("*.wasm"))
if not wasm_files:
    raise SystemExit("FAILED: no compiled .wasm binary found in extension package")

for wf in wasm_files:
    print(f"OK Wasm binary: {wf.relative_to(ext_dir)} ({wf.stat().st_size} bytes)")
print("ChromeOS MV3 validation PASSED.")
PY
  exit 0
fi

if [[ -d "${TARGET_PATH}" ]]; then
  READELF_BIN="$(command -v llvm-readelf || command -v readelf || true)"
  if [[ -z "${READELF_BIN}" ]]; then
    echo "Error: llvm-readelf or readelf not found on PATH." >&2
    exit 1
  fi
  echo "Checking HarmonyOS NEXT native ELF targets (AArch64 / x86-64) under ${TARGET_PATH}..."
  found_so=0
  while IFS= read -r -d '' so_file; do
    found_so=1
    hdr="$("${READELF_BIN}" -h "${so_file}")"
    if ! grep -Eq "(AArch64|Advanced Micro Devices X86-64|x86-64)" <<< "${hdr}"; then
      echo "FAILED HarmonyOS ELF architecture check: ${so_file}" >&2
      exit 1
    fi
    echo "OK OHOS ELF: ${so_file}"
  done < <(find "${TARGET_PATH}" -type f -name "*.so" -print0)
  if [[ "${found_so}" -eq 0 ]]; then
    echo "Warning: no .so files found under ${TARGET_PATH}" >&2
  fi
  exit 0
fi

if [[ -f "${TARGET_PATH}" && "${TARGET_PATH}" == *.app ]]; then
  size_bytes="$(wc -c < "${TARGET_PATH}" | tr -d ' ')"
  if [[ "${size_bytes}" -gt "${MAX_APPGALLERY_APP_BYTES}" ]]; then
    echo "FAILED: ${TARGET_PATH} is ${size_bytes} bytes (> 4 GiB AppGallery .app cap)" >&2
    exit 1
  fi
  echo "OK HarmonyOS .app package size: ${size_bytes} bytes (<= 4 GiB)"
  exit 0
fi

echo "Unsupported target: ${TARGET_PATH}" >&2
exit 2
