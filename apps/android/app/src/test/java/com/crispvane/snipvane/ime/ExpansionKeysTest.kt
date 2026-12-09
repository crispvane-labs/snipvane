package com.crispvane.snipvane.ime

import android.view.inputmethod.InputConnection
import com.crispvane.snipvane.core.FallbackLocalEngineBridge
import com.crispvane.snipvane.core.SnippetRecord
import com.crispvane.snipvane.core.TriggerBoundaryMode
import org.junit.Assert.assertEquals
import org.junit.Test
import java.lang.reflect.Proxy
import java.text.BreakIterator

/** A text field with a caret, which the keyboard reaches through an [InputConnection]. */
private class FakeField(var text: String) {
    var caret = text.length

    val connection = Proxy.newProxyInstance(
        InputConnection::class.java.classLoader,
        arrayOf(InputConnection::class.java),
    ) { proxy, method, args ->
        when (method.name) {
            "beginBatchEdit", "endBatchEdit" -> true
            "getTextBeforeCursor" -> text.substring(maxOf(0, caret - args[0] as Int), caret)
            "deleteSurroundingTextInCodePoints" -> {
                var start = caret
                repeat(args[0] as Int) { if (start > 0) start = text.offsetByCodePoints(start, -1) }
                text = text.removeRange(start, caret)
                caret = start
                true
            }
            "commitText" -> {
                val inserted = args[0].toString()
                val newCursorPosition = args[1] as Int
                val start = caret
                text = text.substring(0, start) + inserted + text.substring(start)
                // As documented: above 0 it counts from the end of the text minus one, otherwise from its start.
                caret = if (newCursorPosition > 0) start + inserted.length + newCursorPosition - 1 else start + newCursorPosition
                true
            }
            "setSelection" -> {
                caret = args[0] as Int
                true
            }
            "hashCode" -> System.identityHashCode(proxy)
            "equals" -> proxy === args[0]
            "toString" -> "FakeField"
            else -> throw UnsupportedOperationException(method.name)
        }
    } as InputConnection

    /** A key that the keyboard does not consume, typed by the field. */
    fun type(typed: String) {
        text = text.substring(0, caret) + typed + text.substring(caret)
        caret += typed.length
    }

    /** A Backspace that the keyboard does not consume: the field deletes one grapheme. */
    fun backspace() {
        val graphemes = BreakIterator.getCharacterInstance()
        graphemes.setText(text)
        val start = graphemes.preceding(caret).coerceAtLeast(0)
        text = text.removeRange(start, caret)
        caret = start
    }
}

/** A clipboard that counts how often the keyboard reads it. */
private class CountingClipboard(private val clip: String?) : () -> String? {
    var reads = 0
        private set

    override fun invoke(): String? {
        reads += 1
        return clip
    }
}

class ExpansionKeysTest {
    private val engine = FallbackLocalEngineBridge("android-test-dev").apply {
        upsertSnippet(SnippetRecord(trigger = ";sig", replacement = "Regards"))
        upsertSnippet(SnippetRecord(trigger = ";box", replacement = "[\$|]", boundary = TriggerBoundaryMode.IMMEDIATE))
        upsertSnippet(SnippetRecord(trigger = ";brackets", replacement = "[\$|]"))
        upsertSnippet(SnippetRecord(trigger = ";loop", replacement = "{{snippet:;loop}}"))
        upsertSnippet(SnippetRecord(trigger = ";café", replacement = "coffee"))
        upsertSnippet(SnippetRecord(trigger = ";paste", replacement = "Copied: {{clipboard}}"))
        upsertSnippet(SnippetRecord(trigger = ";$SMILE", replacement = "smile"))
    }
    private val keys = ExpansionKeys(engine)

    /**
     * As in Android: each key arrives as one code point (`KeyEvent.getUnicodeChar`), and a key that the keyboard does
     * not consume reaches the field.
     */
    private fun FakeField.typeKeys(keysTyped: String, clipboard: (() -> String?)? = null) {
        keysTyped.codePoints().forEach { codePoint ->
            if (!keys.onKey(connection, codePoint, 0L, clipboard)) {
                type(String(Character.toChars(codePoint)))
            }
        }
    }

    private fun FakeField.pressBackspace() {
        if (!keys.onBackspace(connection)) {
            backspace()
        }
    }

    @Test
    fun anExpansionReplacesOnlyTheTrigger() {
        val field = FakeField("Hi ")
        field.typeKeys(";sig ")
        assertEquals("Hi Regards ", field.text)
    }

    @Test
    fun backspaceAfterAnExpansionBringsTheTriggerBack() {
        val field = FakeField("Hi ")
        field.typeKeys(";sig ")
        field.pressBackspace()
        assertEquals("Hi ;sig ", field.text)
    }

    @Test
    fun aTriggerWithACombiningAccentIsReplacedWhole() {
        val field = FakeField("A ")
        field.typeKeys(";café ")
        assertEquals("A coffee ", field.text)
    }

    @Test
    fun theCaretGoesWhereTheSnippetSays() {
        val field = FakeField("Note: ")
        field.typeKeys(";boxX")
        assertEquals("Note: [X]", field.text)
    }

    @Test
    fun theCaretGoesWhereTheSnippetSaysWhenTheSpaceIsAddedBack() {
        val field = FakeField("Note: ")
        field.typeKeys(";brackets X")
        assertEquals("Note: [X] ", field.text)
    }

    @Test
    fun aSnippetThatIncludesItselfLetsTheKeyThrough() {
        val field = FakeField("")
        field.typeKeys(";loop ")
        assertEquals(";loop ", field.text)
    }

    @Test
    fun aTapOnTheStripInsertsAtTheCaret() {
        val field = FakeField("Hi ")
        keys.onStripTap(field.connection, ";sig", null)
        assertEquals("Hi Regards", field.text)
    }

    @Test
    fun typingDoesNotReadTheClipboard() {
        val clipboard = CountingClipboard("a copied password")
        val field = FakeField("Hi ")
        field.typeKeys("all ;sig ", clipboard)
        assertEquals("Hi all Regards ", field.text)
        assertEquals(0, clipboard.reads)
    }

    @Test
    fun aClipboardSnippetReadsTheClipboardOnce() {
        val clipboard = CountingClipboard("CLIP")
        val field = FakeField("x ")
        field.typeKeys(";paste ", clipboard)
        assertEquals("x Copied: CLIP ", field.text)
        assertEquals(1, clipboard.reads)
    }

    @Test
    fun aTapOnTheStripReadsTheClipboardOnlyForAClipboardSnippet() {
        val clipboard = CountingClipboard("CLIP")
        val field = FakeField("Hi ")
        keys.onStripTap(field.connection, ";sig", clipboard)
        assertEquals("Hi Regards", field.text)
        assertEquals(0, clipboard.reads)
        keys.onStripTap(field.connection, ";paste", clipboard)
        assertEquals("Hi RegardsCopied: CLIP", field.text)
        assertEquals(1, clipboard.reads)
    }

    @Test
    fun aKeyOutsideTheBasicPlaneCompletesATrigger() {
        val field = FakeField("I ")
        field.typeKeys(";$SMILE ")
        assertEquals("I smile ", field.text)
    }

    private companion object {
        /** U+1F642, one code point that takes two UTF-16 units. */
        const val SMILE = "🙂"
    }
}
