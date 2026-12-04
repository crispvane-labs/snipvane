package dev.textexpander.android.ime

import dev.textexpander.android.core.AndroidFormFactor

/**
 * Pure policy & input-classification guards decoupled from Android framework singletons
 * so password/OTP/incognito suppression and physical-keyboard rules are JUnit-testable on JVM.
 */
object ImeInputGuard {
    const val TYPE_MASK_CLASS = 0x0000000f
    const val TYPE_MASK_VARIATION = 0x00000ff0
    const val TYPE_CLASS_TEXT = 0x00000001
    const val TYPE_CLASS_NUMBER = 0x00000002

    const val TYPE_TEXT_VARIATION_PASSWORD = 0x00000080
    const val TYPE_TEXT_VARIATION_VISIBLE_PASSWORD = 0x00000090
    const val TYPE_TEXT_VARIATION_WEB_PASSWORD = 0x000000e0
    const val TYPE_NUMBER_VARIATION_PASSWORD = 0x00000010
    const val IME_FLAG_NO_PERSONALIZED_LEARNING = 0x01000000

    private val PASSWORD_MANAGER_PACKAGES = setOf(
        "com.agilebits.onepassword",
        "com.x8bit.bitwarden",
        "keepass2android.keepass2android",
        "com.keepassdroid",
        "com.android.settings",
    )

    fun isSensitiveEditorInfo(
        inputType: Int,
        imeOptions: Int,
        packageName: String?,
    ): Boolean {
        if ((imeOptions and IME_FLAG_NO_PERSONALIZED_LEARNING) != 0) {
            return true
        }
        val pkg = packageName?.trim()?.lowercase()
        if (!pkg.isNullOrEmpty() && PASSWORD_MANAGER_PACKAGES.contains(pkg)) {
            return true
        }

        val inputClass = inputType and TYPE_MASK_CLASS
        val variation = inputType and TYPE_MASK_VARIATION
        return when (inputClass) {
            TYPE_CLASS_TEXT -> variation == TYPE_TEXT_VARIATION_PASSWORD ||
                variation == TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                variation == TYPE_TEXT_VARIATION_WEB_PASSWORD
            TYPE_CLASS_NUMBER -> variation == TYPE_NUMBER_VARIATION_PASSWORD
            else -> false
        }
    }

    fun shouldShowSoftKeyboard(
        hasHardwareKeyboard: Boolean,
        formFactor: AndroidFormFactor,
    ): Boolean {
        if (hasHardwareKeyboard) return false
        return formFactor != AndroidFormFactor.GOOGLE_BOOK
    }

    fun shouldPassthroughShortcut(
        ctrlPressed: Boolean,
        altPressed: Boolean,
        metaPressed: Boolean,
    ): Boolean = ctrlPressed || altPressed || metaPressed
}
