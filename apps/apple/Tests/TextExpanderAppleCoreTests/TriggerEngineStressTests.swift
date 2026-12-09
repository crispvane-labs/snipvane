import Foundation
import XCTest
@testable import TextExpanderAppleCore

/// A text field driven the way the macOS hosts drive a real one: the key that completes a trigger is
/// swallowed, the rest of the trigger is deleted, the replacement is typed, and the caret is moved left
/// for `$|`. Tests compare the text on each side of the caret, which is what a user would see.
struct SimulatedTextField {
    var beforeCaret: String = ""
    var afterCaret: String = ""

    /// Text with the caret drawn as `‸`.
    var rendered: String { beforeCaret + "‸" + afterCaret }

    mutating func apply(_ action: AppleExpansionAction) {
        beforeCaret = String(beforeCaret.dropLast(action.deleteCharacters - 1)) + action.insertText
        moveCaretLeft(action.cursorBackCharacters)
    }

    mutating func moveCaretLeft(_ count: Int) {
        for _ in 0..<count {
            guard let moved = beforeCaret.popLast() else { return }
            afterCaret = String(moved) + afterCaret
        }
    }

    mutating func moveCaretRight(_ count: Int) {
        for _ in 0..<count where !afterCaret.isEmpty {
            beforeCaret.append(afterCaret.removeFirst())
        }
    }

    mutating func type(_ text: String, into engine: CompactKeyboardEngine, context: AppleMacroContext) throws {
        for ch in text {
            if let action = try engine.processCharacter(ch, context: context) {
                apply(action)
            } else {
                beforeCaret.append(ch)
            }
        }
    }
}

final class TriggerEngineStressTests: XCTestCase {
    private let ctx = AppleMacroContext(dateString: "2026-12-09", timeString: "10:15", clipboardText: "Agenda")

    private func typed(
        _ keys: String,
        trigger: String,
        replacement: String,
        boundary: AppleTriggerBoundary = .wordBoundary,
        caseMode: AppleCaseMode = .exact,
        context: AppleMacroContext? = nil
    ) throws -> String {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: trigger, replacement: replacement, boundary: boundary, caseMode: caseMode),
        ])
        var field = SimulatedTextField()
        try field.type(keys, into: engine, context: context ?? ctx)
        return field.rendered
    }

    // MARK: - `$|` caret placement

    func testCursorTokenKeepsItsPlaceWhenTheDelimiterIsRetyped() throws {
        XCTAssertEqual(
            try typed(";note ", trigger: ";note", replacement: "Item: $| tail"),
            "Item: ‸ tail "
        )
        // Immediate triggers have no re-typed delimiter and must stay as they were.
        XCTAssertEqual(
            try typed(";note", trigger: ";note", replacement: "Item: $| tail", boundary: .immediate),
            "Item: ‸ tail"
        )
    }

    func testCursorTokenAtTheEndStaysBeforeTheRetypedDelimiter() throws {
        // `;meet` is one of the two starter snippets.
        XCTAssertEqual(
            try typed(";meet\n", trigger: ";meet", replacement: "Notes {{date}}:\n- $|"),
            "Notes 2026-12-09:\n- ‸\n"
        )
    }

    func testCursorTokenSurvivesCaseChangesThatAlterLength() throws {
        XCTAssertEqual(
            try typed(";GR", trigger: ";gr", replacement: "a$|straße", boundary: .immediate, caseMode: .propagateCase),
            "A‸STRASSE"
        )
    }

    func testCursorTokenInsideClipboardTextIsTypedLiterally() throws {
        // `$|` is also Perl's autoflush variable, so copied code can contain it.
        let perl = AppleMacroContext(dateString: "", timeString: "", clipboardText: "$| = 1;")
        XCTAssertEqual(
            try typed(";p", trigger: ";p", replacement: "<{{clipboard}}>", boundary: .immediate, context: perl),
            "<$| = 1;>‸"
        )
        XCTAssertEqual(
            try typed(";p", trigger: ";p", replacement: "<{{clipboard}}>$|!", boundary: .immediate, context: perl),
            "<$| = 1;>‸!"
        )
    }

    // MARK: - Undo

    func testUndoIsDroppedOnceTheCaretIsSomewhereElse() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";hi", replacement: "Hello there", boundary: .immediate),
        ])
        var field = SimulatedTextField()
        try field.type("Dear Sam, ;hi", into: engine, context: ctx)
        XCTAssertEqual(field.beforeCaret, "Dear Sam, Hello there")

        // The user clicks after "Dear" and presses Backspace: an ordinary one-character delete.
        engine.syncContextBeforeCursor("Dear")
        XCTAssertNil(engine.processBackspace())
    }

    func testUndoStillWorksWhenTheHostConfirmsTheCaretHasNotMoved() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";hi", replacement: "Hello there", boundary: .immediate),
        ])
        var field = SimulatedTextField()
        try field.type("Dear Sam, ;hi", into: engine, context: ctx)
        engine.syncContextBeforeCursor(field.beforeCaret)
        XCTAssertEqual(engine.processBackspace()?.restoreText, ";hi")
    }

    func testUndoKeepsTheTextBeforeTheTriggerAsContext() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .immediate),
            CompactIndexEntry(trigger: ";s", replacement: "Sincerely", boundary: .delimiter),
        ])
        var field = SimulatedTextField()
        try field.type("prefix-jj", into: engine, context: ctx)
        XCTAssertNotNil(engine.processBackspace())
        // Text is now "prefix-jj". Deleting "jj" leaves the caret mid-word after "prefix-".
        XCTAssertNil(engine.processBackspace())
        XCTAssertNil(engine.processBackspace())
        XCTAssertNil(try engine.processCharacter(";", context: ctx))
        XCTAssertNil(
            try engine.processCharacter("s", context: ctx),
            "a Delimiter trigger must not fire straight after \"prefix-\""
        )
    }

    func testUndoWorksAfterAnExpansionThatPlacesTheCaret() throws {
        // In-app help: "Press Backspace immediately after any expansion to undo it".
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";note", replacement: "Item: $| tail", boundary: .wordBoundary),
        ])
        var field = SimulatedTextField()
        try field.type("a ;note ", into: engine, context: ctx)
        XCTAssertEqual(field.rendered, "a Item: ‸ tail ")
        field.applyUndo(try XCTUnwrap(engine.processBackspace()))
        XCTAssertEqual(field.rendered, "a ;note ‸")
    }

    // MARK: - Choosing between triggers

    func testExactTriggerWinsOverACaseInsensitiveOneOfTheSameLength() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";SIG", replacement: "LOUD", boundary: .immediate, caseMode: .caseInsensitive),
            CompactIndexEntry(trigger: ";sig", replacement: "quiet", boundary: .immediate, caseMode: .exact),
        ])
        var field = SimulatedTextField()
        try field.type(";sig", into: engine, context: ctx)
        XCTAssertEqual(field.beforeCaret, "quiet")
        XCTAssertEqual(try engine.expandByTrigger(";sig", context: ctx)?.text, "quiet")
        XCTAssertEqual(try engine.expandByTrigger(";SIG", context: ctx)?.text, "LOUD")
        XCTAssertEqual(try engine.expandByTrigger(";Sig", context: ctx)?.text, "LOUD")
    }

    func testLongestOverlappingTriggerWins() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";s", replacement: "short", boundary: .wordBoundary),
            CompactIndexEntry(trigger: ";sig", replacement: "long", boundary: .wordBoundary),
            CompactIndexEntry(trigger: "sig", replacement: "inner", boundary: .wordBoundary),
        ])
        var field = SimulatedTextField()
        try field.type(";sig ;s sig ", into: engine, context: ctx)
        XCTAssertEqual(field.beforeCaret, "long short inner ")
    }

    // MARK: - Unicode input

    func testEmojiCJKAndCombiningTriggersExpandWholeCharacters() throws {
        let cases: [(keys: String, trigger: String, expected: String)] = [
            ("a👨‍👩‍👧‍👦 ", "👨‍👩‍👧‍👦", "a👨‍👩‍👧‍👦 ‸"),          // mid-word: no match for a word-boundary trigger
            ("👨‍👩‍👧‍👦 ", "👨‍👩‍👧‍👦", "OK ‸"),
            ("；签名 ", "；签名", "OK ‸"),
            ("e\u{301}t ", "\u{e9}t", "OK ‸"),                       // decomposed typing, composed trigger
            ("🇦🇺🇦🇺 ", "🇦🇺🇦🇺", "OK ‸"),
        ]
        for item in cases {
            XCTAssertEqual(try typed(item.keys, trigger: item.trigger, replacement: "OK"), item.expected, item.keys)
        }
    }

    func testAccentsTypedAsSeparateKeysFormOneCharacter() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex", boundary: .delimiter),
        ])
        // "e" and a combining acute accent arrive as two key presses. One Backspace removes both.
        XCTAssertNil(try engine.processCharacter("e", context: ctx))
        XCTAssertNil(try engine.processCharacter("\u{301}", context: ctx))
        XCTAssertNil(engine.processBackspace())
        XCTAssertNil(try engine.processCharacter("j", context: ctx))
        XCTAssertEqual(try engine.processCharacter("j", context: ctx)?.insertText, "Alex")
    }

    func testTriggerEndingInACombiningMarkIsDeletedCompletely() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";e\u{301}", replacement: "OK", boundary: .immediate),
        ])
        XCTAssertNil(try engine.processCharacter(";", context: ctx))
        XCTAssertNil(try engine.processCharacter("e", context: ctx))
        // The field holds ";e" when the accent key completes the trigger, so both must be deleted.
        var field = SimulatedTextField(beforeCaret: ";e")
        field.apply(try XCTUnwrap(try engine.processCharacter("\u{301}", context: ctx)))
        XCTAssertEqual(field.beforeCaret, "OK")
    }

    func testCarriageReturnLineFeedCountsAsOneLineBreak() throws {
        XCTAssertEqual(try typed("jj\r\n", trigger: "jj", replacement: "Alex"), "Alex\n‸")
    }

    // MARK: - Work done per key press

    func testMacroContextIsOnlyBuiltWhenATriggerMatches() throws {
        let engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";hi", replacement: "Hello", boundary: .immediate),
        ])
        var built = 0
        func makeContext() -> AppleMacroContext {
            built += 1
            return ctx
        }
        for key in "ordinary typing" {
            XCTAssertNil(try engine.processCharacter(key, context: makeContext()))
        }
        XCTAssertEqual(built, 0, "reading the clock and clipboard on every key press is slow and intrusive")
        for key in " ;hi" {
            _ = try engine.processCharacter(key, context: makeContext())
        }
        XCTAssertEqual(built, 1)
    }

    // MARK: - Runaway macros

    func testNestedSnippetsCannotExplodeInSize() throws {
        // Five levels of twenty references each would be 3.2 million copies.
        var entries: [CompactIndexEntry] = []
        for level in 0..<5 {
            entries.append(CompactIndexEntry(
                trigger: ";n\(level)",
                replacement: String(repeating: "{{snippet:;n\(level + 1)}}", count: 20),
                boundary: .immediate
            ))
        }
        entries.append(CompactIndexEntry(trigger: ";n5", replacement: "0123456789", boundary: .immediate))
        let engine = CompactKeyboardEngine(entries: entries)
        let started = Date()
        XCTAssertThrowsError(try engine.expandByTrigger(";n0", context: ctx))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    // MARK: - Long sessions and bursts

    func testTenThousandRandomKeystrokesNeverDesynchroniseTheEngineFromTheField() throws {
        let entries = [
            CompactIndexEntry(trigger: ";a", replacement: "Alpha", boundary: .wordBoundary),
            CompactIndexEntry(trigger: ";ab", replacement: "Al$|beta", boundary: .wordBoundary),
            CompactIndexEntry(trigger: "ba", replacement: "βα 👍", boundary: .immediate),
            CompactIndexEntry(trigger: "ab", replacement: "line\nbreak", boundary: .delimiter),
        ]
        let engine = CompactKeyboardEngine(entries: entries)
        var field = SimulatedTextField()
        var generator = SeededGenerator(seed: 0x534E_4950)
        let keys: [Character] = [";", "a", "b", " ", "\n", ".", "é", "👍", "签", "\u{8}"]
        for step in 0..<10_000 {
            let key = keys.randomElement(using: &generator)!
            if key == "\u{8}" {
                if let undo = engine.processBackspace() {
                    field.applyUndo(undo)
                } else if !field.beforeCaret.isEmpty {
                    field.beforeCaret.removeLast()
                }
                continue
            }
            // A fresh engine that is told the true text before the caret is the reference.
            let reference = CompactKeyboardEngine(entries: entries)
            reference.syncContextBeforeCursor(field.beforeCaret)
            let expected = try reference.processCharacter(key, context: ctx)
            let actual = try engine.processCharacter(key, context: ctx)
            guard actual == expected else {
                XCTFail("""
                step \(step), key \(String(key).debugDescription) after \(String(field.beforeCaret.suffix(20)).debugDescription): \
                expected \(String(describing: expected?.insertText)), got \(String(describing: actual?.insertText))
                """)
                return
            }
            if let actual {
                field.apply(actual)
            } else {
                field.beforeCaret.append(key)
            }
        }
    }
}

/// Deterministic generator so a failing sequence can be replayed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension SimulatedTextField {
    mutating func applyUndo(_ undo: AppleUndoAction) {
        moveCaretRight(undo.textAfterCaret.count)
        beforeCaret = String(beforeCaret.dropLast(undo.fullInsertedCount)) + undo.restoreText
    }
}
