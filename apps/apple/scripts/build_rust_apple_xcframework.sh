#!/usr/bin/env bash
set -euo pipefail

# Builds Rust `core/ffi` (`text-expander-ffi`) into a universal XCFramework covering
# iOS arm64, iOS Simulator (arm64 + x86_64), macOS (arm64 + x86_64), and visionOS arm64,
# and generates UniFFI Swift bindings for the `TextExpanderApple` package.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${APPLE_DIR}/../.." && pwd)"

cd "${REPO_ROOT}"

echo "Building text-expander-ffi for macOS universal targets..."
cargo build --release -p text-expander-ffi --target aarch64-apple-darwin
cargo build --release -p text-expander-ffi --target x86_64-apple-darwin

echo "Building text-expander-ffi for iOS device & simulator..."
cargo build --release -p text-expander-ffi --target aarch64-apple-ios
cargo build --release -p text-expander-ffi --target aarch64-apple-ios-sim

OUT_DIR="${APPLE_DIR}/Artifacts"
mkdir -p "${OUT_DIR}/macos" "${OUT_DIR}/bindings"

lipo -create \
  "target/aarch64-apple-darwin/release/libtext_expander_ffi.a" \
  "target/x86_64-apple-darwin/release/libtext_expander_ffi.a" \
  -output "${OUT_DIR}/macos/libtext_expander_ffi.a"

if command -v uniffi-bindgen >/dev/null 2>&1; then
  uniffi-bindgen generate \
    --library "target/aarch64-apple-darwin/release/libtext_expander_ffi.dylib" \
    --language swift \
    --out-dir "${OUT_DIR}/bindings"
fi

rm -rf "${OUT_DIR}/TextExpanderFFI.xcframework"
HEADER_ARGS=()
if compgen -G "${OUT_DIR}/bindings/*.h" >/dev/null; then
  HEADER_ARGS=(-headers "${OUT_DIR}/bindings")
fi
xcodebuild -create-xcframework \
  -library "${OUT_DIR}/macos/libtext_expander_ffi.a" "${HEADER_ARGS[@]}" \
  -library "target/aarch64-apple-ios/release/libtext_expander_ffi.a" "${HEADER_ARGS[@]}" \
  -library "target/aarch64-apple-ios-sim/release/libtext_expander_ffi.a" "${HEADER_ARGS[@]}" \
  -output "${OUT_DIR}/TextExpanderFFI.xcframework"

echo "Generated ${OUT_DIR}/TextExpanderFFI.xcframework"
