# ChromeOS Input Driver (`drivers/chromeos-ime`)

## Responsibilities & Implemented Primitives
- **`chrome.input.ime` Listener Lifecycle (`src/ime-driver.js`):** Handles `onActivate`, `onDeactivated`, `onFocus`, `onBlur`, `onReset`, and `onKeyEvent` (`deleteSurroundingText` with UTF-16 lengths + `commitText` + `keyEventHandled`).
- **Context & Security Guards (`isSensitiveChromeOsContext`, `isModifierShortcut`):** Automatically suppresses buffering and clears state inside `password`, `number`, and `tel` fields, on blur/deactivation, and preserves `Ctrl`/`Alt`/`Meta`/Quick Insert OS shortcuts.
- **Backspace Undo:** Immediately restores the original trigger phrase (`;btw `) when `Backspace` follows an expansion by deleting the UTF-16 replacement span via `deleteSurroundingText` and re-committing the typed trigger.
- **ARCVM Boundary (Verified 4 Dec 2026):** Android apps running inside ChromeOS ARCVM maintain their own `InputMethodService` pipeline; pair with `apps/android` for seamless coverage across native ChromeOS windows and Android apps.
