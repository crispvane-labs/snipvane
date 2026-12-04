package dev.textexpander.android.platform

import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import dev.textexpander.android.core.AndroidFormFactor

data class HostProfile(
    val formFactor: AndroidFormFactor,
    val isEInkDevice: Boolean,
    val hasGooglePlayServices: Boolean,
    val hasHardwareKeyboard: Boolean,
)

object FormFactorDetector {
    private val EINK_MANUFACTURERS = setOf("onyx", "boox", "bigme", "dasung", "boyue", "hisense")

    fun detect(context: Context): HostProfile {
        val pm = context.packageManager
        val manufacturer = Build.MANUFACTURER.orEmpty().lowercase()
        val config = context.resources.configuration

        val isXr = pm.hasSystemFeature("android.software.xr.api.spatial") ||
            pm.hasSystemFeature("android.software.xr.api.openxr")
        val isArc = pm.hasSystemFeature("org.chromium.arc") ||
            pm.hasSystemFeature("org.chromium.arc.device_management")
        val isDesktopPc = pm.hasSystemFeature(PackageManager.FEATURE_PC)
        val isEInk = EINK_MANUFACTURERS.any { manufacturer.contains(it) }
        val isFireOs = manufacturer.contains("amazon")

        val formFactor = when {
            isXr -> AndroidFormFactor.ANDROID_XR
            isArc -> AndroidFormFactor.CHROME_OS
            isDesktopPc -> AndroidFormFactor.GOOGLE_BOOK
            isEInk -> AndroidFormFactor.E_INK
            isFireOs -> AndroidFormFactor.FIRE_OS
            else -> AndroidFormFactor.ANDROID
        }

        val hasHardwareKeyboard = config.keyboard != Configuration.KEYBOARD_NOKEYS &&
            config.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO

        val hasGms = try {
            @Suppress("DEPRECATION")
            pm.getPackageInfo("com.google.android.gms", 0)
            true
        } catch (_: Exception) {
            false
        }

        return HostProfile(
            formFactor = formFactor,
            isEInkDevice = isEInk,
            hasGooglePlayServices = hasGms,
            hasHardwareKeyboard = hasHardwareKeyboard,
        )
    }
}
