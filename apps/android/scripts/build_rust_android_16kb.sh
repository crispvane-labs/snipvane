#!/usr/bin/env bash
set -euo pipefail

# Compiles Rust `core/ffi` (`text-expander-ffi`) with 16 KB ELF alignment for Android
# Phones/Tablets (`arm64-v8a`) and Googlebook Aluminium OS (`x86_64`), generates UniFFI Kotlin bindings,
# and verifies page alignment via `compliance/scripts/verify_android_16kb_and_size.sh`.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANDROID_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${ANDROID_DIR}/../.." && pwd)"

NDK_HOME="${ANDROID_NDK_HOME:-}"
if [[ -z "${NDK_HOME}" ]]; then
  SDK_ROOT="${ANDROID_HOME:-${HOME}/Library/Android/sdk}"
  if [[ -d "${SDK_ROOT}/ndk" ]]; then
    NDK_HOME="$(find "${SDK_ROOT}/ndk" -mindepth 1 -maxdepth 1 -type d \( -name '28.*' -o -name '29.*' \) | sort -V | tail -n 1 || true)"
  fi
fi
if [[ -z "${NDK_HOME}" || ! -d "${NDK_HOME}" ]]; then
  echo "Set ANDROID_NDK_HOME to Android NDK r28+ before building native .so libraries." >&2
  exit 2
fi

HOST_OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
HOST_ARCH="$(uname -m)"
if [[ "${HOST_OS}" == "darwin" ]]; then
  HOST_TAG="darwin-x86_64"
  if [[ -d "${NDK_HOME}/toolchains/llvm/prebuilt/darwin-arm64" ]]; then
    HOST_TAG="darwin-arm64"
  fi
elif [[ "${HOST_OS}" == "linux" ]]; then
  HOST_TAG="linux-${HOST_ARCH}"
else
  HOST_TAG="windows-x86_64"
fi

TOOLCHAIN_BIN="${NDK_HOME}/toolchains/llvm/prebuilt/${HOST_TAG}/bin"
export CC_aarch64_linux_android="${TOOLCHAIN_BIN}/aarch64-linux-android26-clang"
export AR_aarch64_linux_android="${TOOLCHAIN_BIN}/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="${TOOLCHAIN_BIN}/aarch64-linux-android26-clang"

export CC_x86_64_linux_android="${TOOLCHAIN_BIN}/x86_64-linux-android26-clang"
export AR_x86_64_linux_android="${TOOLCHAIN_BIN}/llvm-ar"
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="${TOOLCHAIN_BIN}/x86_64-linux-android26-clang"

export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"

cd "${REPO_ROOT}"
cargo build --release -p text-expander-ffi --target aarch64-linux-android
cargo build --release -p text-expander-ffi --target x86_64-linux-android

JNILIBS="${ANDROID_DIR}/app/src/main/jniLibs"
mkdir -p "${JNILIBS}/arm64-v8a" "${JNILIBS}/x86_64"
cp "target/aarch64-linux-android/release/libtext_expander_ffi.so" "${JNILIBS}/arm64-v8a/"
cp "target/x86_64-linux-android/release/libtext_expander_ffi.so" "${JNILIBS}/x86_64/"

PATH="${TOOLCHAIN_BIN}:${PATH}" "${REPO_ROOT}/compliance/scripts/verify_android_16kb_and_size.sh" "${JNILIBS}"

if command -v uniffi-bindgen >/dev/null 2>&1; then
  uniffi-bindgen generate \
    --library "target/aarch64-linux-android/release/libtext_expander_ffi.so" \
    --language kotlin \
    --out-dir "${ANDROID_DIR}/app/src/main/java"
else
  echo "Note: uniffi-bindgen not installed on PATH; skipping Kotlin binding regeneration."
fi
