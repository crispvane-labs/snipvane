# HarmonyOS NEXT Stage-Model App (`apps/harmonyos`)

Pure ArkTS + ArkUI StageModel application targeting **HarmonyOS NEXT (HarmonyOS 5 / 6)** with **zero AOSP and zero Google Mobile Services (GMS)**.

## Project Layout

- `AppScope/app.json5`, `build-profile.json5`, `oh-package.json5`: Multi-ABI (`arm64-v8a` + `x86_64`) DevEco Studio descriptors referencing `../../drivers/harmonyos-ime/cpp/CMakeLists.txt`.
- `entry/src/main/module.json5`: Declares strictly `ohos.permission.INTERNET`, custom scheme `com.crispvane.snipvane://oauth2/callback`, and the `TextExpanderImeExtension` `inputMethod` extension ability.
- `entry/src/main/ets/common/HarmonySecurityGuard.ets`: Minimal OAuth scope validator (`openid` + `https://www.googleapis.com/auth/drive.appdata`), CSRF verifier, and public-client PKCE form builder.
- `entry/src/main/ets/auth/AssetStoreVault.ets`: Stores tokens and sync secrets exclusively via `@kit.AssetStoreKit` backed by HUKS (`DEVICE_FIRST_UNLOCKED`).
- `entry/src/main/ets/auth/HarmonyOAuthCoordinator.ets`: Enforces accepted **Prominent Disclosure** before opening the system browser (`ohos.want.action.viewData`), runs S256 PKCE via `@kit.CryptoArchitectureKit` + HTTPS `@kit.NetworkKit`, and performs 1-tap key/vault erasure.
- `entry/src/main/ets/pages/Index.ets` & `entry/src/main/ets/entryability/EntryAbility.ets`: Local-First ArkUI Vault UI + OAuth redirect receiver.

## Verification & AppGallery Compliance (Verified 4 December 2026)

```bash
python3 apps/harmonyos/scripts/verify_harmonyos_project.py
../../drivers/harmonyos-ime/scripts/build_rust_ohos.sh   # Requires OHOS_NDK_HOME + Rust Tier-2 ohos targets
../../compliance/scripts/verify_ohos_and_wasm.sh apps/harmonyos/entry/libs
```

## Clean Rollback

This app module lives cleanly inside `apps/harmonyos/` and `drivers/harmonyos-ime/`. Delete the generated `.json5`, `ets/`, `cpp/`, and `scripts/` files (keeping `README.md` if desired) and revert the HarmonyOS CI lines in `.github/workflows/ci.yml` + C ABI additions in `core/ffi`.
