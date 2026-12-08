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
    public let deleteCharacters: Int
    public let insertText: String
    public let cursorBackCharacters: Int
}

public struct AppleUndoAction: Sendable, Equatable {
    public let deleteCharacters: Int
    public let fullInsertedCount: Int
    public let restoreText: String

    public init(deleteCharacters: Int, fullInsertedCount: Int? = nil, restoreText: String) {
        self.deleteCharacters = deleteCharacters
        self.fullInsertedCount = fullInsertedCount ?? (deleteCharacters + 1)
        self.restoreText = restoreText
    }
}

public enum CompactEngineError: Error, Sendable, Equatable {
    case macroRecursionLimit(trigger: String, maxDepth: Int)
}

/// Low-RAM (< 30 MB Jetsam safe) offline trigger engine operating on read-only `TXPX` entries.
public final class CompactKeyboardEngine: @unchecked Sendable {
    public static let maxBufferCharacters = 64
    public static let maxMacroDepth = 5
    public static let defaultDelimiters = " \t\n\r.,;:!?()[]{}\"'/"
    private static let cursorToken = "$|"

    private let lock = NSLock()
    private var entries: [CompactIndexEntry] = []
    private var replacementByTrigger: [String: String] = [:]
    private var buffer: [Character] = []
    private var paused = false
    private var secureField = false
    private var activeAppID: String?
    private var undoOnBackspace = true
    private var delimiterChars = defaultDelimiters
    private var lastUndo: (insertedCount: Int, originalTyped: String)?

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

    public func resetContext() {
        lock.withLock { clearVolatileStateLocked() }
    }

    /// Synchronizes the volatile rolling buffer with the actual text immediately preceding the caret
    /// (used by `NSTextView` and macOS Accessibility `AXUIElement` inspection so clicking, arrow-keying,
    /// or editing mid-word never falsely tricks `.delimiter` or `.wordBoundary` into thinking the caret
    /// is at the start of a line).
    public func syncContextBeforeCursor(_ precedingText: String) {
        lock.withLock {
            let normalized = precedingText.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let suffix = normalized.suffix(Self.maxBufferCharacters)
            buffer = Array(suffix)
        }
    }

    /// Flushes transient buffers and lookup caches under iOS `didReceiveMemoryWarning()`.
    public func handleMemoryWarning() {
        lock.withLock {
            clearVolatileStateLocked()
            replacementByTrigger.removeAll(keepingCapacity: false)
        }
    }

    public func processCharacter(_ ch: Character, context: AppleMacroContext) throws -> AppleExpansionAction? {
        try lock.withLock {
            if paused || secureField {
                clearVolatileStateLocked()
                return nil
            }
            if replacementByTrigger.isEmpty && !entries.isEmpty {
                rebuildLookupTableLocked()
            }

            let normalizedChar: Character = (ch == "\r") ? "\n" : ch
            lastUndo = nil
            buffer.append(normalizedChar)
            if buffer.count > Self.maxBufferCharacters {
                buffer.removeFirst(buffer.count - Self.maxBufferCharacters)
            }

            let hay = String(buffer)
            let isDelim = delimiterChars.contains(normalizedChar)

            var matched: (entry: CompactIndexEntry, matchedRaw: String, trailingDelim: Character?)?
            for entry in entries {
                if isAppExcludedLocked(entry) {
                    continue
                }
                switch entry.boundary {
                case .immediate:
                    if let (_, raw) = matchSuffix(hay, trigger: entry.trigger, mode: entry.caseMode) {
                        matched = (entry, raw, nil)
                    }
                case .delimiter:
                    if let (prefix, raw) = matchSuffix(hay, trigger: entry.trigger, mode: entry.caseMode),
                       isPrecededByWhitespaceOrStart(prefix) {
                        matched = (entry, raw, nil)
                    }
                    case .wordBoundary:
                    guard isDelim, hay.count > 1 else { break }
                    let withoutDelim = String(hay.dropLast())
                    if let (prefix, raw) = matchSuffix(withoutDelim, trigger: entry.trigger, mode: entry.caseMode),
                       isPrecededByBoundary(prefix, delimiters: delimiterChars) {
                        matched = (entry, raw, normalizedChar)
                    }
                }
                if matched != nil {
                    break
                }
            }

            guard let match = matched else {
                return nil
            }

            let evaluated = try evaluateMacros(
                match.entry.replacement,
                context: context,
                byTrigger: replacementByTrigger
            )
            var insertText = applyCaseMode(evaluated.text, typedTrigger: match.matchedRaw, mode: match.entry.caseMode)
            var originalTyped = match.matchedRaw
            if let delim = match.trailingDelim {
                insertText.append(delim)
                originalTyped.append(delim)
            }

            // Seed buffer with the characters now immediately preceding the cursor (rather than leaving
            // buffer empty), so typing another trigger right after an expansion without a space/newline
            // knows it is mid-word instead of falsely matching `.delimiter` as start-of-line.
            let prefixBeforeMatch = String(hay.dropLast(match.trailingDelim == nil ? match.matchedRaw.count : (match.matchedRaw.count + 1)))
            let insertedBeforeCursor = String(insertText.dropLast(min(evaluated.cursorBackCharacters, insertText.count)))
            let combinedContext = (prefixBeforeMatch + insertedBeforeCursor).suffix(Self.maxBufferCharacters)
            buffer = Array(combinedContext)
            if undoOnBackspace && evaluated.cursorBackCharacters == 0 {
                lastUndo = (insertText.count, originalTyped)
            }

            return AppleExpansionAction(
                snippetID: match.entry.id,
                trigger: match.entry.trigger,
                deleteCharacters: originalTyped.count,
                insertText: insertText,
                cursorBackCharacters: evaluated.cursorBackCharacters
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
                buffer = Array(undo.originalTyped.suffix(Self.maxBufferCharacters))
                return AppleUndoAction(
                    deleteCharacters: max(0, undo.insertedCount - 1),
                    fullInsertedCount: undo.insertedCount,
                    restoreText: undo.originalTyped
                )
            }
            if !buffer.isEmpty {
                buffer.removeLast()
            }
            return nil
        }
    }

    public func expandByTrigger(_ trigger: String, context: AppleMacroContext) throws -> (text: String, cursorBackCharacters: Int)? {
        try lock.withLock {
            guard !trigger.isEmpty, !secureField else { return nil }
            if replacementByTrigger.isEmpty && !entries.isEmpty {
                rebuildLookupTableLocked()
            }
            guard let found = entries.first(where: { entry in
                guard !isAppExcludedLocked(entry) else { return false }
                switch entry.caseMode {
                case .exact:
                    return entry.trigger == trigger
                case .caseInsensitive, .propagateCase:
                    return entry.trigger.lowercased() == trigger.lowercased()
                }
            }) else {
                return nil
            }
            return try evaluateMacros(found.replacement, context: context, byTrigger: replacementByTrigger)
        }
    }

    private func rebuildLookupTableLocked() {
        replacementByTrigger.removeAll(keepingCapacity: true)
        for e in entries {
            replacementByTrigger[e.trigger] = e.replacement
        }
    }

    private func clearVolatileStateLocked() {
        buffer.removeAll(keepingCapacity: false)
        lastUndo = nil
    }

    private func isAppExcludedLocked(_ entry: CompactIndexEntry) -> Bool {
        guard let active = activeAppID else { return false }
        return entry.appExclusions.contains { $0.caseInsensitiveCompare(active) == .orderedSame }
    }

    private func isPrecededByWhitespaceOrStart(_ prefix: String) -> Bool {
        guard let prev = prefix.last else { return true }
        return prev.isWhitespace
    }

    private func isPrecededByBoundary(_ prefix: String, delimiters: String) -> Bool {
        guard let prev = prefix.last else { return true }
        return prev.isWhitespace || delimiters.contains(prev)
    }

    private func matchSuffix(
        _ haystack: String,
        trigger: String,
        mode: AppleCaseMode
    ) -> (prefix: String, matchedRaw: String)? {
        guard haystack.count >= trigger.count else { return nil }
        let suffixChars = haystack.suffix(trigger.count)
        let candidate = String(suffixChars)
        let matched: Bool = switch mode {
        case .exact:
            candidate == trigger
        case .caseInsensitive, .propagateCase:
            candidate.lowercased() == trigger.lowercased()
        }
        guard matched else { return nil }
        let prefix = String(haystack.dropLast(trigger.count))
        return (prefix, candidate)
    }

    private func applyCaseMode(_ replacement: String, typedTrigger: String, mode: AppleCaseMode) -> String {
        guard mode == .propagateCase else { return replacement }
        let letters = typedTrigger.filter(\.isLetter)
        guard !letters.isEmpty else { return replacement }
        if letters.count > 1 && letters.allSatisfy(\.isUppercase) {
            return replacement.uppercased()
        }
        if let first = letters.first, first.isUppercase, let repFirst = replacement.first {
            return String(repFirst).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    private func evaluateMacros(
        _ template: String,
        context: AppleMacroContext,
        byTrigger: [String: String]
    ) throws -> (text: String, cursorBackCharacters: Int) {
        var stack: [String] = []
        let rendered = try expandRecursive(
            template,
            context: context,
            byTrigger: byTrigger,
            depth: 0,
            stack: &stack
        )
        guard let tokenRange = rendered.range(of: Self.cursorToken) else {
            return (rendered, 0)
        }
        let prefix = String(rendered[..<tokenRange.lowerBound])
        let suffixRaw = String(rendered[tokenRange.upperBound...])
        let cleanedSuffix = suffixRaw.replacingOccurrences(of: Self.cursorToken, with: "")
        return (prefix + cleanedSuffix, cleanedSuffix.count)
    }

    private func expandRecursive(
        _ input: String,
        context: AppleMacroContext,
        byTrigger: [String: String],
        depth: Int,
        stack: inout [String]
    ) throws -> String {
        var out = ""
        var cursor = input.startIndex

        while cursor < input.endIndex {
            guard let openRange = input[cursor...].range(of: "{{") else {
                out.append(contentsOf: input[cursor...])
                break
            }
            out.append(contentsOf: input[cursor..<openRange.lowerBound])
            let afterOpen = openRange.upperBound
            guard let closeRange = input[afterOpen...].range(of: "}}") else {
                out.append(contentsOf: input[openRange.lowerBound...])
                break
            }
            let token = input[afterOpen..<closeRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if token == "date" {
                out.append(context.dateString)
            } else if token == "time" {
                out.append(context.timeString)
            } else if token == "clipboard" {
                out.append(context.clipboardText ?? "")
            } else if token.hasPrefix("snippet:") {
                let nested = token.dropFirst("snippet:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if depth >= Self.maxMacroDepth || stack.contains(nested) {
                    throw CompactEngineError.macroRecursionLimit(trigger: nested, maxDepth: Self.maxMacroDepth)
                }
                let resolvedTemplate: String? = byTrigger[nested] ?? entries.first(where: { entry in
                    guard entry.caseMode != .exact else { return false }
                    return entry.trigger.lowercased() == nested.lowercased()
                })?.replacement
                if let nestedTemplate = resolvedTemplate {
                    stack.append(nested)
                    let nestedRendered = try expandRecursive(
                        nestedTemplate,
                        context: context,
                        byTrigger: byTrigger,
                        depth: depth + 1,
                        stack: &stack
                    )
                    stack.removeLast()
                    out.append(nestedRendered)
                } else {
                    out.append(contentsOf: input[openRange.lowerBound..<closeRange.upperBound])
                }
            } else {
                out.append(contentsOf: input[openRange.lowerBound..<closeRange.upperBound])
            }
            cursor = closeRange.upperBound
        }

        return out
    }
}
