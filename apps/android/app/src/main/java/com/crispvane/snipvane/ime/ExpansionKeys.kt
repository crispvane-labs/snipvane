package com.crispvane.snipvane.ime

import android.view.inputmethod.InputConnection
import com.crispvane.snipvane.core.TextExpanderBridge
import java.text.BreakIterator

/**
 * What the keyboard does with a typed key, a Backspace and a tap on the snippet strip. It is kept apart from
 * [TextExpanderImeService] so that it can be tested on the JVM.
 *
 * The key that completes a trigger and the Backspace that undoes an expansion are consumed, so they never reach the
 * field. The engine counts graphemes, and the field deletes code points.
 */
internal class ExpansionKeys(private val engine: TextExpanderBridge) {
    /**
     * Returns whether the key was consumed. [unicodeChar] is the key's character as `KeyEvent.getUnicodeChar` gives it,
     * which can lie outside the Basic Multilingual Plane. [clipboard] is read only for a snippet that uses
     * `{{clipboard}}`.
     */
    fun onKey(ic: InputConnection?, unicodeChar: Int, nowMs: Long, clipboard: (() -> String?)?): Boolean {
        if (!Character.isValidCodePoint(unicodeChar)) return false
        val typed = String(Character.toChars(unicodeChar))
        val expansion = expandSafely { engine.processChar(ch = typed, nowMs = nowMs, clipboard = clipboard) }
            ?: return false
        ic ?: return false
        // The key that completed the trigger is consumed, so it is not in the field.
        replaceBeforeCaret(ic, expansion.deleteGraphemes - 1, expansion.insertText, expansion.cursorBackGraphemes)
        return true
    }

    /** Returns whether the Backspace was consumed. */
    fun onBackspace(ic: InputConnection?): Boolean {
        val undo = engine.processBackspace() ?: return false
        ic ?: return false
        // The Backspace is consumed too, so all of the inserted text is still in the field.
        replaceBeforeCaret(ic, undo.deleteGraphemes + 1, undo.restoreText, 0)
        return true
    }

    fun onStripTap(ic: InputConnection?, trigger: String, clipboard: (() -> String?)?) {
        val expansion = expandSafely { engine.expandByTrigger(trigger, clipboard) } ?: return
        ic ?: return
        replaceBeforeCaret(ic, expansion.deleteGraphemes, expansion.insertText, expansion.cursorBackGraphemes)
    }

    /** A snippet that cannot be expanded, such as one that includes itself, leaves the text as it is. */
    private fun <T> expandSafely(expand: () -> T?): T? =
        try {
            expand()
        } catch (e: RuntimeException) {
            engine.resetContext()
            null
        }

    private fun replaceBeforeCaret(ic: InputConnection, deleteGraphemes: Int, insertText: String, cursorBackGraphemes: Int) {
        ic.beginBatchEdit()
        try {
            if (deleteGraphemes > 0) {
                val before = ic.getTextBeforeCursor(deleteGraphemes * MAX_CHARS_PER_GRAPHEME, 0)?.toString()
                val codePoints = if (before == null) deleteGraphemes else codePointsOfLastGraphemes(before, deleteGraphemes)
                ic.deleteSurroundingTextInCodePoints(codePoints, 0)
            }
            // The text after `$|` is committed with the caret before it, which leaves the caret at the marker.
            val split = startOfLastGraphemes(insertText, cursorBackGraphemes)
            if (split > 0) {
                ic.commitText(insertText.substring(0, split), 1)
            }
            if (split < insertText.length) {
                ic.commitText(insertText.substring(split), 0)
            }
        } finally {
            ic.endBatchEdit()
        }
    }

    private companion object {
        const val MAX_CHARS_PER_GRAPHEME = 32

        /** Where the last [count] graphemes of [text] start. */
        fun startOfLastGraphemes(text: String, count: Int): Int {
            val graphemes = BreakIterator.getCharacterInstance()
            graphemes.setText(text)
            var start = text.length
            repeat(count.coerceAtLeast(0)) {
                if (start > 0) {
                    start = graphemes.preceding(start).coerceAtLeast(0)
                }
            }
            return start
        }

        fun codePointsOfLastGraphemes(text: String, count: Int): Int =
            text.codePointCount(startOfLastGraphemes(text, count), text.length)
    }
}
