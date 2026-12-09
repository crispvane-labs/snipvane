package com.crispvane.snipvane.core

import java.text.BreakIterator
import java.time.LocalDate
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.util.UUID

enum class AndroidFormFactor(val ffiName: String) {
    ANDROID("Android"),
    GOOGLE_BOOK("GoogleBook"),
    CHROME_OS("ChromeOs"),
    ANDROID_XR("AndroidXr"),
    E_INK("Android"),
    FIRE_OS("Android"),
}

enum class TriggerBoundaryMode {
    WORD_BOUNDARY,
    IMMEDIATE,
    DELIMITER,
}

enum class CaseTransformMode {
    EXACT,
    CASE_INSENSITIVE,
    PROPAGATE_CASE,
}

data class HlcStamp(
    val wallMs: Long,
    val counter: Int,
    val deviceId: String,
) : Comparable<HlcStamp> {
    override fun compareTo(other: HlcStamp): Int {
        val w = wallMs.compareTo(other.wallMs)
        if (w != 0) return w
        val c = counter.compareTo(other.counter)
        if (c != 0) return c
        return deviceId.compareTo(other.deviceId)
    }
}

data class SnippetRecord(
    val id: String = UUID.randomUUID().toString(),
    val trigger: String,
    val replacement: String,
    val boundary: TriggerBoundaryMode = TriggerBoundaryMode.WORD_BOUNDARY,
    val caseMode: CaseTransformMode = CaseTransformMode.EXACT,
    val folder: String = "General",
    val tags: List<String> = emptyList(),
    val appExclusions: List<String> = emptyList(),
    val platformExclusions: List<String> = emptyList(),
    val enabled: Boolean = true,
    val deleted: Boolean = false,
    val updatedAt: HlcStamp = HlcStamp(0L, 0, "android-local"),
)

data class ExpansionResult(
    val snippetId: String,
    val trigger: String,
    val deleteGraphemes: Int,
    val insertText: String,
    val cursorBackGraphemes: Int,
)

data class UndoResult(
    val deleteGraphemes: Int,
    val restoreText: String,
)

data class ConflictEntry(
    val snippetId: String,
    val trigger: String,
    val winningReplacement: String,
    val supersededReplacement: String,
    val detectedAtMs: Long,
)

data class SyncSummary(
    val pushedDeltas: Int,
    val pulledDeltas: Int,
    val mergedSnippets: Int,
    val conflictsRecorded: Int,
    val syncEpoch: Long,
)

/** Thrown by [TextExpanderBridge.syncWithGoogleDrive] when this build cannot sync. */
class DriveSyncUnavailableException : IllegalStateException("Sync is not available in this version")

interface TextExpanderBridge {
    val backendKind: String

    /** Whether [syncWithGoogleDrive] can sync with Google Drive in this build. */
    val supportsDriveSync: Boolean
    fun listSnippets(includeDeleted: Boolean = false): List<SnippetRecord>
    fun upsertSnippet(snippet: SnippetRecord, nowMs: Long = System.currentTimeMillis()): SnippetRecord
    fun deleteSnippet(id: String, nowMs: Long = System.currentTimeMillis()): Boolean
    fun listConflicts(): List<ConflictEntry>
    fun restoreConflict(index: Int, nowMs: Long = System.currentTimeMillis()): SnippetRecord?
    fun setPaused(paused: Boolean)
    fun isPaused(): Boolean
    fun setSecureField(secure: Boolean)
    fun setActiveApp(packageName: String?)
    fun setFormFactor(formFactor: AndroidFormFactor)
    fun resetContext()

    /**
     * Feeds one typed character to the engine; it can take two UTF-16 units, as most emoji do. [clipboard] is called
     * only when the snippet being expanded contains `{{clipboard}}`, so ordinary typing never reads the clipboard.
     */
    fun processChar(ch: String, nowMs: Long = System.currentTimeMillis(), clipboard: (() -> String?)? = null): ExpansionResult?

    fun processChar(ch: Char, nowMs: Long = System.currentTimeMillis(), clipboard: (() -> String?)? = null): ExpansionResult? =
        processChar(ch.toString(), nowMs, clipboard)

    fun processBackspace(): UndoResult?

    /** Expands the snippet with this trigger. [clipboard] is called only when that snippet contains `{{clipboard}}`. */
    fun expandByTrigger(trigger: String, clipboard: (() -> String?)? = null): ExpansionResult?

    /** Throws [DriveSyncUnavailableException] when [supportsDriveSync] is false. */
    fun syncWithGoogleDrive(accessToken: String, accountSub: String, passphrase: String?): SyncSummary
    fun deleteAccountAndAllData(accessToken: String?): Boolean
}

/**
 * Pure Kotlin local fallback mirroring `core/engine` rules (64-grapheme rolling buffer,
 * nested `{{snippet:...}}` depth <= 5 cycle protection, `$|` cursor offsets, `PropagateCase`,
 * secure-field zeroing, and single-step Backspace undo).
 *
 * Production native builds delegate directly to `uniffi.text_expander_ffi.TextExpanderCore`
 * once `./scripts/build_rust_android_16kb.sh` compiles the 16 KB ELF aligned `.so` artifacts.
 */
class FallbackLocalEngineBridge(
    private val deviceId: String = UUID.randomUUID().toString(),
    private var delimiterChars: String = " \t\n.,;:!?()[]{}\"'/",
) : TextExpanderBridge {

    override val backendKind: String = "kotlin-local-fallback"

    override val supportsDriveSync: Boolean = false

    private val snippets = LinkedHashMap<String, SnippetRecord>()
    private val conflicts = mutableListOf<ConflictEntry>()
    private val buffer = mutableListOf<String>()
    private var paused = false
    private var secureField = false
    private var activeApp: String? = null
    private var formFactor = AndroidFormFactor.ANDROID
    private var lastUndo: Pair<Int, String>? = null
    private var lastHlc = HlcStamp(0L, 0, deviceId)

    override fun listSnippets(includeDeleted: Boolean): List<SnippetRecord> =
        snippets.values
            .filter { includeDeleted || !it.deleted }
            .sortedBy { it.trigger }

    override fun upsertSnippet(snippet: SnippetRecord, nowMs: Long): SnippetRecord {
        lastHlc = if (nowMs > lastHlc.wallMs) {
            HlcStamp(nowMs, 0, deviceId)
        } else {
            HlcStamp(lastHlc.wallMs, lastHlc.counter + 1, deviceId)
        }
        val stamped = snippet.copy(updatedAt = lastHlc)
        snippets[stamped.id] = stamped
        return stamped
    }

    override fun deleteSnippet(id: String, nowMs: Long): Boolean {
        val current = snippets[id] ?: return false
        upsertSnippet(current.copy(deleted = true), nowMs)
        return true
    }

    override fun listConflicts(): List<ConflictEntry> = conflicts.toList()

    override fun restoreConflict(index: Int, nowMs: Long): SnippetRecord? {
        val conflict = conflicts.getOrNull(index) ?: return null
        val existing = snippets[conflict.snippetId] ?: return null
        return upsertSnippet(
            existing.copy(replacement = conflict.supersededReplacement, deleted = false),
            nowMs,
        )
    }

    override fun setPaused(paused: Boolean) {
        this.paused = paused
        if (paused) resetContext()
    }

    override fun isPaused(): Boolean = paused

    override fun setSecureField(secure: Boolean) {
        this.secureField = secure
        if (secure) resetContext()
    }

    override fun setActiveApp(packageName: String?) {
        val normalized = packageName?.trim()?.ifEmpty { null }
        if (activeApp != normalized) {
            activeApp = normalized
            resetContext()
        }
    }

    override fun setFormFactor(formFactor: AndroidFormFactor) {
        if (this.formFactor != formFactor) {
            this.formFactor = formFactor
            resetContext()
        }
    }

    override fun resetContext() {
        buffer.clear()
        lastUndo = null
    }

    override fun processChar(ch: String, nowMs: Long, clipboard: (() -> String?)?): ExpansionResult? {
        if (paused || secureField) {
            resetContext()
            return null
        }

        lastUndo = null
        buffer.add(ch)
        while (buffer.size > MAX_BUFFER_GRAPHEMES) {
            buffer.removeAt(0)
        }

        val hay = buffer.joinToString("")
        // Delimiters are single characters, so a character of two UTF-16 units is never one.
        val isDelim = ch.length == 1 && delimiterChars.contains(ch[0])
        val sorted = snippets.values
            .filter { it.enabled && !it.deleted && it.trigger.isNotEmpty() && !isExcluded(it) }
            .sortedWith(compareByDescending<SnippetRecord> { countGraphemes(it.trigger) }.thenBy { it.trigger })

        for (s in sorted) {
            val match = when (s.boundary) {
                TriggerBoundaryMode.IMMEDIATE -> matchSuffix(hay, s.trigger, s.caseMode)?.let {
                    Triple(s, it.second, null)
                }
                TriggerBoundaryMode.DELIMITER -> matchSuffix(hay, s.trigger, s.caseMode)?.let { (prefix, raw) ->
                    // Strict whitespace/start only — punctuation must not arm Delimiter.
                    if (isPrecededByWhitespaceOrStart(prefix)) Triple(s, raw, null) else null
                }
                TriggerBoundaryMode.WORD_BOUNDARY -> {
                    if (!isDelim) {
                        null
                    } else {
                        val withoutDelim = hay.dropLast(1)
                        matchSuffix(withoutDelim, s.trigger, s.caseMode)?.let { (prefix, raw) ->
                            if (isPrecededByBoundary(prefix)) Triple(s, raw, ch) else null
                        }
                    }
                }
            } ?: continue

            val (snippet, matchedRaw, trailingDelim) = match
            val (rendered, cursorBack) = evaluateMacros(snippet.replacement, clipboard)
            var insertText = applyCaseMode(rendered, matchedRaw, snippet.caseMode)
            var originalTyped = matchedRaw
            var caretBack = cursorBack
            if (trailingDelim != null) {
                insertText += trailingDelim
                originalTyped += trailingDelim
                // The delimiter goes to the end, so a caret placed with `$|` has to move back over it too.
                if (cursorBack > 0) {
                    caretBack += 1
                }
            }

            // Seed buffer with post-expansion caret context so Delimiter does not re-fire mid-phrase.
            val dropCount = originalTyped.length
            val prefixBeforeMatch = if (hay.length >= dropCount) hay.dropLast(dropCount) else ""
            val insertedBeforeCursor = run {
                val graphemes = splitGraphemes(insertText)
                val keep = (graphemes.size - caretBack).coerceAtLeast(0)
                graphemes.take(keep).joinToString("")
            }
            val combined = prefixBeforeMatch + insertedBeforeCursor
            buffer.clear()
            for (grapheme in splitGraphemes(combined)) {
                buffer.add(grapheme)
            }
            while (buffer.size > MAX_BUFFER_GRAPHEMES) {
                buffer.removeAt(0)
            }
            if (cursorBack == 0) {
                lastUndo = Pair(countGraphemes(insertText), originalTyped)
            }

            return ExpansionResult(
                snippetId = snippet.id,
                trigger = snippet.trigger,
                deleteGraphemes = countGraphemes(originalTyped),
                insertText = insertText,
                cursorBackGraphemes = caretBack,
            )
        }
        return null
    }

    override fun processBackspace(): UndoResult? {
        if (paused || secureField) {
            resetContext()
            return null
        }
        val pending = lastUndo
        if (pending != null) {
            lastUndo = null
            buffer.clear()
            return UndoResult(
                deleteGraphemes = (pending.first - 1).coerceAtLeast(0),
                restoreText = pending.second,
            )
        }
        if (buffer.isNotEmpty()) {
            buffer.removeAt(buffer.lastIndex)
        }
        return null
    }

    override fun expandByTrigger(trigger: String, clipboard: (() -> String?)?): ExpansionResult? {
        if (trigger.isEmpty() || secureField) return null
        val found = snippets.values.firstOrNull { s ->
            s.enabled && !s.deleted && !isExcluded(s) && when (s.caseMode) {
                CaseTransformMode.EXACT -> s.trigger == trigger
                CaseTransformMode.CASE_INSENSITIVE, CaseTransformMode.PROPAGATE_CASE ->
                    s.trigger.equals(trigger, ignoreCase = true)
            }
        } ?: return null

        val (rendered, cursorBack) = evaluateMacros(found.replacement, clipboard)
        return ExpansionResult(
            snippetId = found.id,
            trigger = found.trigger,
            deleteGraphemes = 0,
            insertText = rendered,
            cursorBackGraphemes = cursorBack,
        )
    }

    override fun syncWithGoogleDrive(
        accessToken: String,
        accountSub: String,
        passphrase: String?,
    ): SyncSummary {
        // This Kotlin engine has no Drive transport, so it must not report a sync that did not happen. The native
        // UniFFI core (`TextExpanderCore.syncWithGoogleDrive`) does the Drive v3 transport and the E2EE.
        throw DriveSyncUnavailableException()
    }

    override fun deleteAccountAndAllData(accessToken: String?): Boolean {
        snippets.clear()
        conflicts.clear()
        resetContext()
        return true
    }

    private fun isExcluded(snippet: SnippetRecord): Boolean {
        val currentPlatform = formFactor.ffiName.lowercase()
        if (snippet.platformExclusions.any { it.trim().lowercase() == currentPlatform }) {
            return true
        }
        val app = activeApp ?: return false
        return snippet.appExclusions.any { it.equals(app, ignoreCase = true) }
    }

    private fun isPrecededByBoundary(prefix: String): Boolean {
        if (prefix.isEmpty()) return true
        val prev = prefix.last()
        return prev.isWhitespace() || delimiterChars.contains(prev)
    }

    private fun isPrecededByWhitespaceOrStart(prefix: String): Boolean {
        if (prefix.isEmpty()) return true
        return prefix.last().isWhitespace()
    }

    private fun matchSuffix(haystack: String, trigger: String, mode: CaseTransformMode): Pair<String, String>? {
        if (haystack.length < trigger.length) return null
        val splitIdx = haystack.length - trigger.length
        val candidate = haystack.substring(splitIdx)
        val matched = when (mode) {
            CaseTransformMode.EXACT -> candidate == trigger
            CaseTransformMode.CASE_INSENSITIVE, CaseTransformMode.PROPAGATE_CASE ->
                candidate.equals(trigger, ignoreCase = true)
        }
        return if (matched) Pair(haystack.substring(0, splitIdx), candidate) else null
    }

    private fun applyCaseMode(replacement: String, typed: String, mode: CaseTransformMode): String {
        if (mode != CaseTransformMode.PROPAGATE_CASE) return replacement
        val letters = typed.filter { it.isLetter() }
        if (letters.isEmpty()) return replacement
        if (letters.length > 1 && letters.all { it.isUpperCase() }) {
            return replacement.uppercase()
        }
        if (letters.first().isUpperCase() && replacement.isNotEmpty()) {
            return replacement.first().uppercaseChar() + replacement.substring(1)
        }
        return replacement
    }

    private fun evaluateMacros(template: String, clipboard: (() -> String?)?): Pair<String, Int> {
        val map = snippets.values
            .filter { it.enabled && !it.deleted && it.trigger.isNotEmpty() }
            .associate { it.trigger to it.replacement }
        // The clipboard is read only if this snippet, or one it includes, uses `{{clipboard}}`, and then only once.
        val clipboardText = lazy(LazyThreadSafetyMode.NONE) { clipboard?.invoke() }
        val expanded = expandRecursive(template, clipboardText, map, 0, ArrayDeque())
        val tokenIdx = expanded.indexOf(CURSOR_TOKEN)
        if (tokenIdx == -1) return Pair(expanded, 0)
        val prefix = expanded.substring(0, tokenIdx)
        val cleanedSuffix = expanded.substring(tokenIdx + CURSOR_TOKEN.length).replace(CURSOR_TOKEN, "")
        return Pair(prefix + cleanedSuffix, countGraphemes(cleanedSuffix))
    }

    private fun expandRecursive(
        input: String,
        clipboardText: Lazy<String?>,
        byTrigger: Map<String, String>,
        depth: Int,
        stack: ArrayDeque<String>,
    ): String {
        val out = StringBuilder(input.length)
        var cursor = 0
        while (true) {
            val start = input.indexOf("{{", cursor)
            if (start == -1) {
                out.append(input.substring(cursor))
                return out.toString()
            }
            out.append(input.substring(cursor, start))
            val end = input.indexOf("}}", start + 2)
            if (end == -1) {
                out.append(input.substring(start))
                return out.toString()
            }
            when (val token = input.substring(start + 2, end).trim()) {
                "date" -> out.append(LocalDate.now().format(DateTimeFormatter.ISO_LOCAL_DATE))
                "time" -> out.append(LocalTime.now().format(DateTimeFormatter.ofPattern("HH:mm")))
                "clipboard" -> out.append(clipboardText.value ?: "")
                else -> if (token.startsWith("snippet:")) {
                    val nestedTrigger = token.removePrefix("snippet:").trim()
                    if (depth >= MAX_MACRO_DEPTH || stack.contains(nestedTrigger)) {
                        throw IllegalStateException("Macro recursion limit ($MAX_MACRO_DEPTH) hit for $nestedTrigger")
                    }
                    val target = byTrigger[nestedTrigger]
                    if (target != null) {
                        stack.addLast(nestedTrigger)
                        out.append(expandRecursive(target, clipboardText, byTrigger, depth + 1, stack))
                        stack.removeLast()
                    } else {
                        out.append(input.substring(start, end + 2))
                    }
                } else {
                    out.append(input.substring(start, end + 2))
                }
            }
            cursor = end + 2
        }
    }

    companion object {
        const val MAX_MACRO_DEPTH = 5
        private const val MAX_BUFFER_GRAPHEMES = 64
        private const val CURSOR_TOKEN = "$|"

        fun countGraphemes(text: String): Int = splitGraphemes(text).size

        fun splitGraphemes(text: String): List<String> {
            if (text.isEmpty()) return emptyList()
            val iter = BreakIterator.getCharacterInstance()
            iter.setText(text)
            val out = mutableListOf<String>()
            var start = iter.first()
            var end = iter.next()
            while (end != BreakIterator.DONE) {
                out.add(text.substring(start, end))
                start = end
                end = iter.next()
            }
            return out
        }
    }
}
