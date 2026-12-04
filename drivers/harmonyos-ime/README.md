# HarmonyOS NEXT Input Driver & C++ NAPI Bridge (`drivers/harmonyos-ime`)

Pure StageModel `@kit.IMEKit` (`InputMethodExtensionAbility`) driver and C++17 NAPI wrapper linking Rust `core/ffi` (`libtext_expander_ffi.so` / `text_expander_c_abi.h`) for HarmonyOS NEXT phones, MatePad tablets, and HarmonyOS 2-in-1 PCs.

## Files & Architecture

- `cpp/txp_core_bridge.hpp` & `cpp/txp_core_bridge.cpp`: Portable C++17 RAII bridge over `text_expander_c_abi.h` (`TXP_PLATFORM_HARMONYOS`, vault CRUD, char/backspace matching, secure field suppression, and trigger expansion).
- `cpp/txp_napi_module.cpp` & `cpp/CMakeLists.txt`: DevEco Studio NAPI module (`libtxp_ohos_napi.so`) exposing `TxpCoreBridge` to ArkTS.
- `cpp/test_c_abi_bridge.cpp`: Live C++17 host integration test linked directly against Rust `libtext_expander_ffi`.
- `arkts/ImeInputGuard.ets` & `arkts/TextExpanderImeExtension.ets`: Suppresses HarmonyOS password/PIN/OTP fields, credential-manager apps (`com.huawei.hwid`, `com.huawei.passwordvault`, `com.bitwarden.ohos`), and preserves `Ctrl`/`Alt`/`Meta` hardware shortcuts.
- `scripts/build_rust_ohos.sh`: Builds `core/ffi` for `aarch64-unknown-linux-ohos` and `x86_64-unknown-linux-ohos` using `OHOS_NDK_HOME`.

## Local Host C++ Integration Test

```bash
cargo build -p text-expander-ffi
clang++ -std=c++17 -Wall -Wextra -Werror \
  -Icore/ffi/include -Idrivers/harmonyos-ime/cpp \
  drivers/harmonyos-ime/cpp/txp_core_bridge.cpp \
  drivers/harmonyos-ime/cpp/test_c_abi_bridge.cpp \
  -Ltarget/debug -ltext_expander_ffi -Wl,-rpath,target/debug \
  -o /tmp/txp_c_abi_test && /tmp/txp_c_abi_test
```
