# Googlebook (Aluminium OS) App Blueprint (`apps/googlebook`)

## Architecture
- **Googlebook (Aluminium OS)** is Google's bare-metal Android-foundation desktop PC OS supporting native Android apps alongside a full desktop Chrome browser on **both `arm64-v8a` and `x86_64`** hardware.
- **Dual Delivery Strategy:**
  1. **Primary Native App (`apps/android` shared AAB):** Runs natively on Googlebook desktop windows (no ARCVM overhead).
     - Compile Rust `core/ffi` for **both `aarch64-linux-android` and `x86_64-linux-android`** with **NDK r28+** (16 KB ELF aligned).
     - Set active platform to `FfiPlatformKind.GOOGLE_BOOK` at runtime when running on desktop/Aluminium OS form factors so per-platform snippet exclusions apply cleanly.
     - Optimize `InputMethodService` for physical keyboards: override `onEvaluateInputViewShown()` to return `false` when a hardware keyboard is connected, preserve `Ctrl`/`Alt`/`Meta`/Quick Insert OS shortcuts in `onKeyDown()`, and support freeform resizable Compose windows + `Tab` focus traversal.
  2. **Chrome Desktop Companion (`apps/chromeos` MV3 extension):** Covers full desktop Chrome browser tabs on Googlebook using the same `appDataFolder` E2EE Google Drive sync vault.
