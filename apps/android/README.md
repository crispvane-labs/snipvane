# Android, Googlebook, Fire OS & Android XR App (`apps/android`)

Google Play–ready Kotlin + Jetpack Compose application and `InputMethodService` linking Rust `core/ffi` (`text-expander-ffi`) via UniFFI for **Android Phones/Tablets, Foldables, Samsung DeX, Android E-Ink Tablets (Boox, Bigme), Googlebook (Aluminium OS `arm64-v8a` + `x86_64`), ChromeOS ARCVM, GMS-free Android Forks / Fire OS, and Android XR**.

## Google Play Compliance & Limits (Verified 4 December 2026)

- **SDK Targets:** `compileSdk = 37`, `targetSdk = 36` (Android 16), `minSdk = 26` with edge-to-edge enabled (`enableEdgeToEdge()`).
- **16 KB Page-Size Support:** Targets both `arm64-v8a` (`aarch64-linux-android`) and `x86_64` (`x86_64-linux-android`) with NDK r28+ `-Wl,-z,max-page-size=16384`, `packaging.jniLibs.useLegacyPackaging = false`, and verification via `../../compliance/scripts/verify_android_16kb_and_size.sh`.
- **App Bundle (AAB) Size:** Enables R8 full mode (`android.enableR8.fullMode=true`), resource shrinking (`isShrinkResources = true`), vector drawables, and AAB splits (language, density, ABI) to stay well under Google Play's **200 MB** base compressed download limit (targeting `< 25 MB`).
- **Play-Safe Input Method Policy:** Declares only `InputMethodService` (`BIND_INPUT_METHOD`), **never** `BIND_ACCESSIBILITY_SERVICE` or `QUERY_ALL_PACKAGES`; displays an in-app **Prominent Disclosure** dialog before opening keyboard settings; automatically suppresses password (`TYPE_*_PASSWORD`), `IME_FLAG_NO_PERSONALIZED_LEARNING` incognito inputs, `ClipDescription.EXTRA_IS_SENSITIVE` clipboards, password-manager packages, and hides soft keyboard views when hardware keyboards attach.
- **Data Safety & Account Deletion:** Disables cloud auto-backup (`android:allowBackup="false"`) and provides 1-click **Delete Account & Synced Data** clearing Credential Manager, Android Keystore (`KeystoreVault`), WorkManager tasks, and Drive `appDataFolder` objects alongside `../../web/account-deletion/index.html`.

## Verification & Build Commands

Static compliance verification (runs without JDK):

```bash
bash -n apps/android/scripts/build_rust_android_16kb.sh
python3 apps/android/scripts/verify_android_project.py
```

Full native `.so` build + Gradle compilation (requires **JDK 17+**, **Android SDK platform 37.0** with build-tools 36.0.0, and **Android NDK r28c `28.2.13676358`**, the `ndkVersion` in `app/build.gradle.kts`; the Rust script itself accepts any NDK r28 or later). The project's Gradle wrapper runs Gradle 9.3.1, the minimum for the Android Gradle plugin 9.1.1, and checks the download against Gradle's published SHA-256:

```bash
./apps/android/scripts/build_rust_android_16kb.sh
cd apps/android && ./gradlew testDebugUnitTest bundleRelease
```

## Clean Rollback

This Android app project is self-contained inside `apps/android/`. Delete generated Gradle/Kotlin/script files under `apps/android/` (keeping `README.md` if desired) and revert the CI check line in `.github/workflows/ci.yml`.
