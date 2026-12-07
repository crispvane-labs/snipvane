#!/usr/bin/env bash
set -euo pipefail

# Compiles Rust `core/ffi` (`libtext_expander_ffi.so`) for HarmonyOS NEXT Tier-2 targets
# (`aarch64-unknown-linux-ohos` and `x86_64-unknown-linux-ohos`), stages them under
# `apps/harmonyos/entry/libs/`, and verifies ELF architectures via `verify_ohos_and_wasm.sh`.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRIVER_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${DRIVER_DIR}/../.." && pwd)"

NDK_HOME="${OHOS_NDK_HOME:-}"
if [[ -z "${NDK_HOME}" || ! -d "${NDK_HOME}" ]]; then
  echo "Set OHOS_NDK_HOME to the HarmonyOS NEXT native NDK directory before building .so libraries." >&2
  exit 2
fi

CLANG_BIN="${NDK_HOME}/llvm/bin"
export CC_aarch64_unknown_linux_ohos="${CLANG_BIN}/aarch64-unknown-linux-ohos-clang"
export AR_aarch64_unknown_linux_ohos="${CLANG_BIN}/llvm-ar"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="${CLANG_BIN}/aarch64-unknown-linux-ohos-clang"

export CC_x86_64_unknown_linux_ohos="${CLANG_BIN}/x86_64-unknown-linux-ohos-clang"
export AR_x86_64_unknown_linux_ohos="${CLANG_BIN}/llvm-ar"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_OHOS_LINKER="${CLANG_BIN}/x86_64-unknown-linux-ohos-clang"

cd "${REPO_ROOT}"
cargo build --release -p text-expander-ffi --target aarch64-unknown-linux-ohos
cargo build --release -p text-expander-ffi --target x86_64-unknown-linux-ohos

LIBS_DIR="${REPO_ROOT}/apps/harmonyos/entry/libs"
mkdir -p "${LIBS_DIR}/arm64-v8a" "${LIBS_DIR}/x86_64"
cp "target/aarch64-unknown-linux-ohos/release/libtext_expander_ffi.so" "${LIBS_DIR}/arm64-v8a/"
cp "target/x86_64-unknown-linux-ohos/release/libtext_expander_ffi.so" "${LIBS_DIR}/x86_64/"

"${REPO_ROOT}/compliance/scripts/verify_ohos_and_wasm.sh" "${LIBS_DIR}"
