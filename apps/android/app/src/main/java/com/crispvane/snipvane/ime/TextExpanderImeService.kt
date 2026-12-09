package com.crispvane.snipvane.ime

import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Color
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import com.crispvane.snipvane.core.AndroidFormFactor
import com.crispvane.snipvane.core.FallbackLocalEngineBridge
import com.crispvane.snipvane.platform.FormFactorDetector
import com.crispvane.snipvane.platform.HostProfile

/**
 * Google Play-safe `InputMethodService` handling touch snippet bars, E-Ink zero-animation contrast,
 * Android XR spatial sizing hints, physical keyboard suppression (`onEvaluateInputViewShown`),
 * password/OTP field suppression, and clipboard sensitivity filtering.
 */
class TextExpanderImeService : InputMethodService() {
    private val engine = FallbackLocalEngineBridge()
    private val expansionKeys = ExpansionKeys(engine)
    private var hostProfile: HostProfile? = null
    private var stripContainer: LinearLayout? = null

    override fun onCreate() {
        super.onCreate()
        val profile = FormFactorDetector.detect(this)
        hostProfile = profile
        engine.setFormFactor(profile.formFactor)
    }

    override fun onEvaluateInputViewShown(): Boolean {
        val profile = FormFactorDetector.detect(this)
        hostProfile = profile
        if (!ImeInputGuard.shouldShowSoftKeyboard(profile.hasHardwareKeyboard, profile.formFactor)) {
            return false
        }
        return super.onEvaluateInputViewShown()
    }

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        val profile = FormFactorDetector.detect(this)
        hostProfile = profile
        engine.setFormFactor(profile.formFactor)
        engine.setActiveApp(attribute?.packageName)
        val sensitive = attribute == null || ImeInputGuard.isSensitiveEditorInfo(
            attribute.inputType,
            attribute.imeOptions,
            attribute.packageName,
        )
        engine.setSecureField(sensitive)
        engine.resetContext()
        refreshSnippetStrip()
    }

    override fun onFinishInput() {
        super.onFinishInput()
        engine.resetContext()
    }

    override fun onCreateInputView(): View {
        val profile = hostProfile ?: FormFactorDetector.detect(this)
        val isEInk = profile.isEInkDevice

        val wrapper = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(if (isEInk) Color.WHITE else Color.parseColor("#0F172A"))
            setPadding(16, 12, 16, 12)
        }

        val header = TextView(this).apply {
            text = when (profile.formFactor) {
                AndroidFormFactor.ANDROID_XR -> "SnipVane (Spatial Panel Mode)"
                AndroidFormFactor.E_INK -> "SnipVane (High-Contrast E-Ink)"
                AndroidFormFactor.GOOGLE_BOOK -> "SnipVane (Desktop Mode)"
                else -> "SnipVane Quick Picker"
            }
            textSize = 13f
            setTextColor(if (isEInk) Color.BLACK else Color.parseColor("#E2E8F0"))
            gravity = Gravity.START
        }

        val scroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
        }
        val strip = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, 8, 0, 4)
        }
        stripContainer = strip
        scroll.addView(strip)
        wrapper.addView(header)
        wrapper.addView(scroll)
        refreshSnippetStrip()
        return wrapper
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (event != null && ImeInputGuard.shouldPassthroughShortcut(
                event.isCtrlPressed,
                event.isAltPressed,
                event.isMetaPressed,
            )
        ) {
            return super.onKeyDown(keyCode, event)
        }

        if (keyCode == KeyEvent.KEYCODE_DEL) {
            if (expansionKeys.onBackspace(currentInputConnection)) {
                return true
            }
            return super.onKeyDown(keyCode, event)
        }

        val unicode = event?.unicodeChar ?: 0
        if (unicode > 0 && event != null && !event.isSystem) {
            val consumed = expansionKeys.onKey(
                currentInputConnection,
                unicode,
                System.currentTimeMillis(),
                ::readSafeClipboard,
            )
            if (consumed) {
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun refreshSnippetStrip() {
        val strip = stripContainer ?: return
        strip.removeAllViews()
        val isEInk = hostProfile?.isEInkDevice == true
        for (s in engine.listSnippets().filter { it.enabled }) {
            val btn = Button(this).apply {
                text = s.trigger
                isAllCaps = false
                if (isEInk) {
                    setBackgroundColor(Color.BLACK)
                    setTextColor(Color.WHITE)
                    stateListAnimator = null
                } else {
                    setBackgroundColor(Color.parseColor("#1D4ED8"))
                    setTextColor(Color.WHITE)
                }
                setOnClickListener {
                    expansionKeys.onStripTap(currentInputConnection, s.trigger, ::readSafeClipboard)
                }
            }
            val lp = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                marginEnd = 12
            }
            strip.addView(btn, lp)
        }
    }

    /** Called only when a snippet that uses `{{clipboard}}` is expanded. */
    private fun readSafeClipboard(): String? {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return null
        val clip = cm.primaryClip ?: return null
        val desc = clip.description
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && desc != null) {
            val extras = desc.extras
            if (extras != null && extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)) {
                return null
            }
        }
        if (clip.itemCount <= 0) return null
        return clip.getItemAt(0).coerceToText(this)?.toString()
    }
}
