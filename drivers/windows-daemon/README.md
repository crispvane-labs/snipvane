# Windows Input Driver (`drivers/windows-daemon` — `text-expander-windows-daemon`)

## Responsibilities & Implemented Primitives
- **Non-Blocking `WH_KEYBOARD_LL` Hook Offloader (`WindowsHookOffloader`):** Moves raw `KBDLLHOOKSTRUCT` events onto a bounded channel (`WIN_HOOK_QUEUE_CAPACITY = 256`) so hook callbacks remain well below Windows' ~300 ms timeout.
- **Anti-Loop Tagged `SendInput` (`WindowsSendInputEncoder`, `src/ffi.rs`):** Generates ABI-exact Win32 `INPUT` / `KEYBDINPUT` structures (`40` bytes on 64-bit `x86_64` and `aarch64` Windows) with `KEYEVENTF_UNICODE` UTF-16 encoding and `dwExtraInfo = SYNTHETIC_EVENT_TAG`.
- **UI Automation, Session Lock & UIPI Guards (`WindowsSecureProbe`):** Pauses expansion inside `UIA_IsPasswordPropertyId` fields, locked Windows sessions, `credentialuibroker.exe` / `consent.exe` / password managers, and elevated Admin windows protected by UIPI.
- **Clipboard History Suppression (`WindowsSendInputSink`):** Tags transient pastes with `ExcludeClipboardContentFromMonitorProcessing`, `CanIncludeInClipboardHistory`, and `CanUploadToCloudClipboard`, blocks suppressed clipboards from leaking into `{{clipboard}}`, and restores user clipboard contents.
- **Native ARM64 & x64 Targets:** Supports both `aarch64-pc-windows-msvc` (Copilot+ / Snapdragon X) and `x86_64-pc-windows-msvc`.
