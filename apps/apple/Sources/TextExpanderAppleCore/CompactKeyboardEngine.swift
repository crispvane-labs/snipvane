import Foundation

public struct AppleMacroContext: Sendable, Equatable {
    public var dateString: String
    public var timeString: String
    public var clipboardText: String?

    public init(
        dateString: String,
        timeString: String,
        clipboardText: String? = nil
    ) {
        self.dateString = dateString
        self.timeString = timeString
        self.clipboardText = clipboardText
    }

    public static func current(clipboardText: String? = nil, now: Date = Date()) -> AppleMacroContext {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "en_US_POSIX")
        tf.dateFormat = "HH:mm"
        return AppleMacroContext(
            dateString: df.string(from: now),
            timeString: tf.string(from: now),
            clipboardText: clipboardText
        )
    }
}

public struct AppleExpansionAction: Sendable, Equatable {
    public let snippetID: UUID
    public let trigger: String
    /// Characters to delete, counting the key that completed the trigger. A host that swallows that key
    /// deletes one fewer.
    public let deleteCharacters: Int
    public let insertText: String
    public let cursorBackCharacters: Int
    /// The delimiter that completed the trigger, if there was one. `insertText` ends with it.
    public let trailingDelimiter: Character?
}

public struct AppleUndoAction: Sendable, Equatable {
    /// Characters left to delete when the Backspace itself has already removed one.
    public let deleteCharacters: Int
    /// Characters to delete when the host swallowed the Backspace.
    public let fullInsertedCount: Int
    public let restoreText: String
    /// Inserted text to the right of a caret placed with `$|`. The host moves the caret past it before deleting.
    public let textAfterCaret: String

    public init(
        deleteCharacters: Int,
        fullInsertedCount: Int? = nil,
        restoreText: String,
        textAfterCaret: String = ""
    ) {
        self.deleteCharacters = deleteCharacters
        self.fullInsertedCount = fullInsertedCount ?? (deleteCharacters + 1)
        self.restoreText = restoreText
        self.textAfterCaret = textAfterCaret
    }
}

public enum CompactEngineError: Error, Sendable, Equatable, LocalizedError {
    case macroRecursionLimit(trigger: String, maxDepth: Int)
    /// Nested snippets refer to each other so often that the result would be unusably large.
    case expansionTooLarge

    public var errorDescription: String? {
        switch self {
        case let .macroRecursionLimit(trigger, maxDepth):
            "\(trigger) is part of a loop, or of snippets nested more than \(maxDepth) levels deep."
        case .expansionTooLarge:
            "The snippets it contains would produce too much text."
        }
    }
}

/// Low-RAM (< 30 MB Jetsam safe) offline trigger engine operating on read-only `TXPX` entries.
public final class CompactKeyboardEngine: @unchecked Sendable {
    public static let maxBufferCharacters = 64
    public static let maxMacroDepth = 5
    /// Limits for one expansion. Depth alone does not stop snippets that nest each other many times per
    /// level, and this code runs inside the system-wide key event tap.
    static let maxNestedReferences = 1_000
    static let maxExpandedBytes = 4 * 1_024 * 1_024
    /// How much text has to agree for two places to count as the same. Apps report up to 64 UTF-16 units, which can
    /// be fewer characters than the buffer holds.
    private static let comparedCharacters = 32
    public static let defaultDelimiters = " \t\n\r.,;:!?()[]{}\"'/"
    private static let cursorToken = "$|"

    private let lock = NSLock()
    private var entries: [CompactIndexEntry] = []
    private var candidates: [Candidate] = []
    private var replacementByTrigger: [String: String] = [:]
    private var buffer: [Character] = []
    private var paused = false
    private var secureField = false
    private var activeAppID: String?
    private var undoOnBackspace = true
    private var delimiterChars = defaultDelimiters
    private var lastUndo: UndoRecord?
    /// Whether an empty `buffer` is confirmed to sit at the start of a text field (rather than an unknown
    /// cursor position after a mouse click, arrow key, or app switch in an app that does not expose AX text).
    private var isContextStartOfField = true

    public init(entries: [CompactIndexEntry] = []) {
        loadEntries(entries)
    }

    public func loadEntries(_ newEntries: [CompactIndexEntry]) {
        lock.withLock {
            entries = newEntries
                .filter { !$0.trigger.isEmpty }
                .sorted { lhs, rhs in
                    if lhs.trigger.count != rhs.trigger.count {
                        return lhs.trigger.count > rhs.trigger.count
                    }
                    return lhs.trigger < rhs.trigger
                }
            candidates = entries.map(Candidate.init)
            rebuildLookupTableLocked()
        }
    }

    public func loadFromCompactData(_ data: Data) throws -> Int {
        let decoded = try CompactIndexCodec.decode(data)
        loadEntries(decoded)
        return decoded.count
    }

    public func activeEntries() -> [CompactIndexEntry] {
        lock.withLock { entries }
    }

    public func setPaused(_ value: Bool) {
        lock.withLock {
            paused = value
            if value {
                clearVolatileStateLocked()
            }
        }
    }

    public func setSecureField(_ value: Bool) {
        lock.withLock {
            secureField = value
            if value {
                clearVolatileStateLocked()
            }
        }
    }

    public func setActiveApp(_ appID: String?) {
        lock.withLock {
            let trimmed = appID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
            if activeAppID != normalized {
                activeAppID = normalized
                clearVolatileStateLocked()
            }
        }
    }

    public func setUndoOnBackspace(_ enabled: Bool) {
        lock.withLock { undoOnBackspace = enabled }
    }

    public func resetContext(isStartOfField: Bool = true) {
        lock.withLock {
            clearVolatileStateLocked(isStartOfField: isStartOfField)
        }
    }

    /// Makes the next Backspace an ordinary one. Call this when the text after the caret changes.
    public func discardUndo() {
        lock.withLock { lastUndo = nil }
    }

    /// The end of the text that the engine believes is before the caret.
    public var contextBeforeCursor: String {
        lock.withLock { String(buffer.suffix(Self.comparedCharacters)) }
    }

    /// Synchronizes the volatile rolling buffer with the actual text immediately preceding the caret
    /// (used by `NSTextView` and macOS Accessibility `AXUIElement` inspection so clicking, arrow-keying,
    /// or editing mid-word never falsely tricks `.delimiter` or `.wordBoundary` into thinking the caret
    /// is at the start of a line).
    ///
    /// `olderContexts` are values that `contextBeforeCursor` had a moment ago. An app that shows one of them has not
    /// handled the latest keys yet, so the engine's own, newer text is kept.
    public func syncContextBeforeCursor(
        _ precedingText: String,
        olderContexts: [String] = [],
        allowShorteningBuffer: Bool = true
    ) {
        lock.withLock {
            let normalized = precedingText.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let actual = Array(normalized.suffix(Self.maxBufferCharacters))
            // External macOS AX trees (Chromium/Electron/WebKit contenteditable) often report either "" or a
            // shorter leaf-node suffix (e.g. "j") while the engine already holds the true typed context ("helloj").
            // Never truncate a live non-empty buffer to a shorter suffix (or empty string) from an untrusted AX source.
            if !allowShorteningBuffer, !buffer.isEmpty {
                if actual.isEmpty, !olderContexts.isEmpty {
                    return
                }
                if !actual.isEmpty, actual.count < buffer.count, buffer.suffix(actual.count).elementsEqual(actual) {
                    return
                }
            }
            func isAt(_ context: some BidirectionalCollection<Character>) -> Bool {
                context.isEmpty ? actual.isEmpty : actual.suffix(context.count).elementsEqual(context)
            }
            if !isAt(buffer.suffix(Self.comparedCharacters)) {
                if !actual.isEmpty, olderContexts.contains(where: { !$0.isEmpty && isAt($0) }) {
                    return
                }
                // Undo only fits the place where the expansion was typed. If other text now precedes the caret, the
                // user has moved it or edited the text, and Backspace must go back to deleting one character.
                lastUndo = nil
            }
            buffer = actual
            isContextStartOfField = actual.count < Self.maxBufferCharacters
        }
    }

    /// Adds text that reached the app all at once, without looking for triggers in it.
    public func appendWithoutExpanding(_ text: String) {
        lock.withLock {
            guard !paused, !secureField else { return }
            lastUndo = nil
            for character in text {
                _ = appendToBufferLocked(character)
            }
        }
    }

    /// Flushes transient buffers and lookup caches under iOS `didReceiveMemoryWarning()`.
    public func handleMemoryWarning() {
        lock.withLock {
            clearVolatileStateLocked()
            replacementByTrigger.removeAll(keepingCapacity: false)
        }
    }

    /// Feeds one typed character to the engine and returns the edit to make if it completes a trigger.
    ///
    /// `context` is only evaluated when a trigger matches, and `clipboard` (used in place of
    /// `context.clipboardText`) only when that snippet contains `{{clipboard}}`. This runs for every key press on
    /// the system, so ordinary typing must not read the clipboard.
    public func processCharacter(
        _ ch: Character,
        context: @autoclosure () -> AppleMacroContext,
        clipboard: (() -> String?)? = nil
    ) throws -> AppleExpansionAction? {
        try lock.withLock {
            if paused || secureField {
                clearVolatileStateLocked()
                return nil
            }
            if replacementByTrigger.isEmpty && !entries.isEmpty {
                rebuildLookupTableLocked()
            }

            lastUndo = nil
            let joinedPreviousCharacter = appendToBufferLocked((ch == "\r" || ch == "\r\n") ? "\n" : ch)
            guard let match = bestMatchLocked() else {
                return nil
            }

            var expansion = applyCaseMode(
                try evaluateMacros(
                    match.entry.replacement,
                    context: context(),
                    clipboard: clipboard,
                    byTrigger: replacementByTrigger
                ),
                typedTrigger: match.typedTrigger,
                mode: match.entry.caseMode
            )
            var originalTyped = match.typedTrigger
            if let delim = match.trailingDelimiter {
                expansion.appendAtEnd(delim)
                originalTyped.append(delim)
            }
            let insertText = expansion.text

            // Seed buffer with the characters now immediately preceding the cursor (rather than leaving
            // buffer empty), so typing another trigger right after an expansion without a space/newline
            // knows it is mid-word instead of falsely matching `.delimiter` as start-of-line.
            let contextBeforeTrigger = String(buffer.dropLast(originalTyped.count))
            buffer = Array((contextBeforeTrigger + expansion.beforeCursor).suffix(Self.maxBufferCharacters))
            if undoOnBackspace {
                lastUndo = UndoRecord(
                    insertedCount: insertText.count,
                    textAfterCaret: expansion.afterCursor ?? "",
                    originalTyped: originalTyped,
                    contextBeforeTrigger: contextBeforeTrigger
                )
            }

            return AppleExpansionAction(
                snippetID: match.entry.id,
                trigger: match.entry.trigger,
                // A key that joined the previous character (an accent) is not a character of its own, so
                // everything the trigger covers was already in the field.
                deleteCharacters: originalTyped.count + (joinedPreviousCharacter ? 1 : 0),
                insertText: insertText,
                cursorBackCharacters: expansion.cursorBackCharacters,
                trailingDelimiter: match.trailingDelimiter
            )
        }
    }

    public func processBackspace() -> AppleUndoAction? {
        lock.withLock {
            if paused || secureField {
                clearVolatileStateLocked()
                return nil
            }
            if let undo = lastUndo {
                lastUndo = nil
                buffer = Array((undo.contextBeforeTrigger + undo.originalTyped).suffix(Self.maxBufferCharacters))
                return AppleUndoAction(
                    deleteCharacters: max(0, undo.insertedCount - 1),
                    fullInsertedCount: undo.insertedCount,
                    restoreText: undo.originalTyped,
                    textAfterCaret: undo.textAfterCaret
                )
            }
            if !buffer.isEmpty {
                buffer.removeLast()
            }
            return nil
        }
    }

    public func expandByTrigger(
        _ trigger: String,
        context: @autoclosure () -> AppleMacroContext,
        clipboard: (() -> String?)? = nil
    ) throws -> (text: String, cursorBackCharacters: Int)? {
        try lock.withLock {
            guard !trigger.isEmpty, !secureField else { return nil }
            if replacementByTrigger.isEmpty && !entries.isEmpty {
                rebuildLookupTableLocked()
            }
            let available = entries.filter { !isAppExcludedLocked($0) }
            let found = available.first { $0.trigger == trigger }
                ?? available.first { $0.caseMode != .exact && $0.trigger.lowercased() == trigger.lowercased() }
            guard let found else {
                return nil
            }
            let expansion = try evaluateMacros(
                found.replacement,
                context: context(),
                clipboard: clipboard,
                byTrigger: replacementByTrigger
            )
            return (expansion.text, expansion.cursorBackCharacters)
        }
    }

    private func rebuildLookupTableLocked() {
        replacementByTrigger.removeAll(keepingCapacity: true)
        for e in entries {
            replacementByTrigger[e.trigger] = e.replacement
        }
    }

    private func clearVolatileStateLocked(isStartOfField: Bool = true) {
        buffer.removeAll(keepingCapacity: false)
        lastUndo = nil
        isContextStartOfField = isStartOfField
    }

    private func isAppExcludedLocked(_ entry: CompactIndexEntry) -> Bool {
        guard let active = activeAppID else { return false }
        return entry.appExclusions.contains { $0.caseInsensitiveCompare(active) == .orderedSame }
    }

    /// Adds a typed character and reports whether it became part of the previous one, as an accent does.
    private func appendToBufferLocked(_ ch: Character) -> Bool {
        if let last = buffer.last {
            let joined = String(last) + String(ch)
            if joined.count == 1 {
                buffer[buffer.count - 1] = Character(joined)
                return true
            }
        }
        buffer.append(ch)
        if buffer.count > Self.maxBufferCharacters {
            buffer.removeFirst(buffer.count - Self.maxBufferCharacters)
        }
        return false
    }

    /// Finds the snippet completed by the last key. The longest trigger wins. Between triggers of the same length,
    /// the one spelled exactly as typed beats one that only matches when case is ignored.
    private func bestMatchLocked() -> Match? {
        guard let typed = buffer.last else { return nil }
        let isDelimiter = delimiterChars.contains(typed)
        let typedKey = Candidate.lookupKey(typed)
        let keyBeforeDelimiter = isDelimiter && buffer.count > 1 ? Candidate.lookupKey(buffer[buffer.count - 2]) : nil

        var best: Match?
        for candidate in candidates {
            if let best, candidate.length < best.typedTrigger.count {
                break
            }
            let needsDelimiter = candidate.entry.boundary == .wordBoundary
            guard candidate.lastCharacterKey == (needsDelimiter ? keyBeforeDelimiter : typedKey) else { continue }
            let end = needsDelimiter ? buffer.count - 1 : buffer.count
            let start = end - candidate.length
            guard start >= 0, !isAppExcludedLocked(candidate.entry) else { continue }

            let typedTrigger = String(buffer[start..<end])
            let isExact = typedTrigger == candidate.entry.trigger
            guard isExact || (candidate.entry.caseMode != .exact && typedTrigger.lowercased() == candidate.lowercasedTrigger),
                  isBoundarySatisfied(candidate.entry.boundary, previous: start > 0 ? buffer[start - 1] : nil)
            else { continue }

            if isExact || best == nil {
                best = Match(
                    entry: candidate.entry,
                    typedTrigger: typedTrigger,
                    trailingDelimiter: needsDelimiter ? typed : nil
                )
            }
            if isExact {
                break
            }
        }
        return best
    }

    /// Checks the character before the trigger. `nil` means nothing precedes the trigger in the buffer,
    /// which only satisfies `.delimiter` when the engine knows the caret is genuinely at the start of the field.
    private func isBoundarySatisfied(_ boundary: AppleTriggerBoundary, previous: Character?) -> Bool {
        if let previous {
            return switch boundary {
            case .immediate: true
            case .delimiter: previous.isWhitespace
            case .wordBoundary: previous.isWhitespace || delimiterChars.contains(previous)
            }
        }
        return switch boundary {
        case .immediate: true
        case .delimiter: isContextStartOfField
        case .wordBoundary: isContextStartOfField
        }
    }

    /// Case changes can alter the length of the text (`ß` becomes `SS`), so each side of the caret is changed
    /// on its own and the caret offset is worked out afterwards.
    private func applyCaseMode(_ expansion: Expansion, typedTrigger: String, mode: AppleCaseMode) -> Expansion {
        guard mode == .propagateCase else { return expansion }
        let letters = typedTrigger.filter(\.isLetter)
        guard let first = letters.first else { return expansion }
        var result = expansion
        if letters.count > 1 && letters.allSatisfy(\.isUppercase) {
            result.beforeCursor = expansion.beforeCursor.uppercased()
            result.afterCursor = expansion.afterCursor?.uppercased()
        } else if first.isUppercase {
            if expansion.beforeCursor.isEmpty {
                result.afterCursor = expansion.afterCursor.map(capitalizingFirstCharacter)
            } else {
                result.beforeCursor = capitalizingFirstCharacter(expansion.beforeCursor)
            }
        }
        return result
    }

    private func capitalizingFirstCharacter(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + text.dropFirst()
    }

    private func evaluateMacros(
        _ template: String,
        context: AppleMacroContext,
        clipboard: (() -> String?)?,
        byTrigger: [String: String]
    ) throws -> Expansion {
        var stack: [String] = []
        var rendering = Rendering()
        var clipboardText: String?
        try expandRecursive(
            template,
            context: context,
            clipboard: {
                if clipboardText == nil {
                    clipboardText = (clipboard.map { $0() } ?? context.clipboardText) ?? ""
                }
                return clipboardText ?? ""
            },
            byTrigger: byTrigger,
            stack: &stack,
            into: &rendering
        )
        guard let offset = rendering.cursorOffset else {
            return Expansion(beforeCursor: rendering.text, afterCursor: nil)
        }
        let cursor = rendering.text.utf8.index(rendering.text.startIndex, offsetBy: offset)
        return Expansion(
            beforeCursor: String(rendering.text[..<cursor]),
            afterCursor: String(rendering.text[cursor...])
        )
    }

    private func expandRecursive(
        _ input: String,
        context: AppleMacroContext,
        clipboard: () -> String,
        byTrigger: [String: String],
        stack: inout [String],
        into rendering: inout Rendering
    ) throws {
        var cursor = input.startIndex

        while cursor < input.endIndex {
            guard let openRange = input[cursor...].range(of: "{{") else {
                try rendering.appendTemplateText(input[cursor...])
                break
            }
            try rendering.appendTemplateText(input[cursor..<openRange.lowerBound])
            let afterOpen = openRange.upperBound
            guard let closeRange = input[afterOpen...].range(of: "}}") else {
                try rendering.appendTemplateText(input[openRange.lowerBound...])
                break
            }
            let token = input[afterOpen..<closeRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if token == "date" {
                try rendering.appendValue(context.dateString)
            } else if token == "time" {
                try rendering.appendValue(context.timeString)
            } else if token == "clipboard" {
                try rendering.appendValue(clipboard())
            } else if token.hasPrefix("snippet:") {
                let nested = token.dropFirst("snippet:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if stack.count >= Self.maxMacroDepth || stack.contains(nested) {
                    throw CompactEngineError.macroRecursionLimit(trigger: nested, maxDepth: Self.maxMacroDepth)
                }
                let resolvedTemplate: String? = byTrigger[nested] ?? entries.first(where: { entry in
                    guard entry.caseMode != .exact else { return false }
                    return entry.trigger.lowercased() == nested.lowercased()
                })?.replacement
                if let nestedTemplate = resolvedTemplate {
                    try rendering.countNestedReference()
                    stack.append(nested)
                    try expandRecursive(
                        nestedTemplate,
                        context: context,
                        clipboard: clipboard,
                        byTrigger: byTrigger,
                        stack: &stack,
                        into: &rendering
                    )
                    stack.removeLast()
                } else {
                    try rendering.appendTemplateText(input[openRange.lowerBound..<closeRange.upperBound])
                }
            } else {
                try rendering.appendTemplateText(input[openRange.lowerBound..<closeRange.upperBound])
            }
            cursor = closeRange.upperBound
        }
    }

    /// An entry with the values matching needs, worked out once when snippets are loaded.
    private struct Candidate {
        let entry: CompactIndexEntry
        let length: Int
        let lowercasedTrigger: String
        let lastCharacterKey: String

        init(_ entry: CompactIndexEntry) {
            self.entry = entry
            length = entry.trigger.count
            lowercasedTrigger = entry.trigger.lowercased()
            lastCharacterKey = entry.trigger.last.map(Self.lookupKey) ?? ""
        }

        /// Equal for characters that differ only in case, so most snippets are ruled out by one comparison.
        static func lookupKey(_ character: Character) -> String {
            String(character).folding(options: .caseInsensitive, locale: nil)
        }
    }

    private struct Match {
        let entry: CompactIndexEntry
        let typedTrigger: String
        let trailingDelimiter: Character?
    }

    private struct UndoRecord {
        let insertedCount: Int
        let textAfterCaret: String
        let originalTyped: String
        let contextBeforeTrigger: String
    }

    /// Replacement text split at the caret.
    private struct Expansion {
        var beforeCursor: String
        /// `nil` when the template has no `$|`, which leaves the caret at the end.
        var afterCursor: String?

        var text: String { beforeCursor + (afterCursor ?? "") }
        var cursorBackCharacters: Int { afterCursor?.count ?? 0 }

        /// Adds the delimiter the user typed. It belongs after the whole replacement, so it ends up to the
        /// right of a caret placed with `$|`.
        mutating func appendAtEnd(_ character: Character) {
            if afterCursor == nil {
                beforeCursor.append(character)
            } else {
                afterCursor?.append(character)
            }
        }
    }

    /// Output collected while macros are expanded.
    private struct Rendering {
        private(set) var text = ""
        /// UTF-8 offset in `text` of the first `$|`.
        private(set) var cursorOffset: Int?
        private var nestedReferences = 0

        /// Appends text written in a snippet, where `$|` marks the caret.
        mutating func appendTemplateText(_ template: Substring) throws {
            var rest = template
            while let token = rest.range(of: CompactKeyboardEngine.cursorToken) {
                try appendValue(String(rest[..<token.lowerBound]))
                if cursorOffset == nil {
                    cursorOffset = text.utf8.count
                }
                rest = rest[token.upperBound...]
            }
            try appendValue(String(rest))
        }

        /// Appends a macro's value. It can be anything the user copied, so it is never searched for `$|`.
        mutating func appendValue(_ value: String) throws {
            guard text.utf8.count + value.utf8.count <= CompactKeyboardEngine.maxExpandedBytes else {
                throw CompactEngineError.expansionTooLarge
            }
            text.append(value)
        }

        mutating func countNestedReference() throws {
            nestedReferences += 1
            guard nestedReferences <= CompactKeyboardEngine.maxNestedReferences else {
                throw CompactEngineError.expansionTooLarge
            }
        }
    }
}
