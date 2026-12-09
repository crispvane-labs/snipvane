#if os(iOS)
import UIKit
import XCTest
@testable import TextExpanderAppleCore
@testable import TextExpanderAppleUI

/// A text field as a keyboard extension sees it. iOS reports only the current line before the caret.
@MainActor
private final class FakeTextField: NSObject, UITextDocumentProxy {
    private var before: [Character] = []
    private var after: [Character] = []

    /// The text with the caret as `‸`.
    var rendered: String { String(before) + "‸" + String(after) }

    func setText(_ textBefore: String, _ textAfter: String = "") {
        before = Array(textBefore)
        after = Array(textAfter)
    }

    var documentContextBeforeInput: String? {
        let line = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? []
        return line.isEmpty ? nil : String(line)
    }
    var documentContextAfterInput: String? { after.isEmpty ? nil : String(after) }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var documentIdentifier: UUID { UUID() }
    var hasText: Bool { !before.isEmpty || !after.isEmpty }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        let all = before + after
        let caret = min(max(0, before.count + offset), all.count)
        before = Array(all[..<caret])
        after = Array(all[caret...])
    }

    func insertText(_ text: String) { before = Array(String(before) + text) }
    func deleteBackward() { _ = before.popLast() }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}

private final class KeyboardUnderTest: KeyboardExtensionController {
    let field = FakeTextField()
    override var textDocumentProxy: any UITextDocumentProxy { field }

    func type(_ text: String) {
        for character in text {
            if character == "⌫" {
                handleBackspaceKey()
            } else {
                commitTypedCharacter(character)
            }
        }
    }
}

@MainActor
final class KeyboardExtensionControllerTests: XCTestCase {
    private var keyboard: KeyboardUnderTest!

    override func setUp() async throws {
        keyboard = KeyboardUnderTest()
        keyboard.engine.loadEntries([
            CompactIndexEntry(trigger: ";sig", replacement: "Regards", boundary: .wordBoundary),
            CompactIndexEntry(trigger: ";hi", replacement: "Hello", boundary: .immediate),
            CompactIndexEntry(trigger: ";note", replacement: "Item: $| tail", boundary: .wordBoundary),
            CompactIndexEntry(trigger: ";caf\u{E9}", replacement: "Coffee", boundary: .immediate),
        ])
    }

    func testExpandsAndUndoes() {
        keyboard.type("First line\na ;sig ")
        XCTAssertEqual(keyboard.field.rendered, "First line\na Regards ‸")
        keyboard.type("⌫")
        XCTAssertEqual(keyboard.field.rendered, "First line\na ;sig ‸")
    }

    func testUndoesAnExpansionAtTheStartOfALaterLine() {
        keyboard.type("First line\n;sig ⌫")
        XCTAssertEqual(keyboard.field.rendered, "First line\n;sig ‸")
    }

    func testUndoesAnExpansionThatPlacedTheCaret() {
        keyboard.type("a ;note ")
        XCTAssertEqual(keyboard.field.rendered, "a Item: ‸ tail ")
        keyboard.type("⌫")
        XCTAssertEqual(keyboard.field.rendered, "a ;note ‸")
    }

    func testAnAccentTypedAsItsOwnKeyDoesNotDeleteTooMuch() {
        keyboard.type("a ;cafe")
        keyboard.commitTypedCharacter("\u{301}")
        XCTAssertEqual(keyboard.field.rendered, "a Coffee‸")
    }

    func testBackspaceDeletesOneCharacterAfterTheCaretMoved() {
        keyboard.type("Important ;sig ")
        keyboard.field.adjustTextPosition(byCharacterOffset: -8)
        keyboard.type("⌫")
        XCTAssertEqual(keyboard.field.rendered, "Important‸Regards ")
    }

    func testBackspaceAtTheStartOfTheFieldDoesNothingAfterTheCaretMoved() {
        keyboard.type("Important ;sig ")
        keyboard.field.adjustTextPosition(byCharacterOffset: -100)
        keyboard.type("⌫")
        XCTAssertEqual(keyboard.field.rendered, "‸Important Regards ")
    }

    func testATriggerTypedInTwoPlacesIsNotATrigger() {
        keyboard.field.setText("", " end")
        keyboard.type("x ;h")
        keyboard.field.adjustTextPosition(byCharacterOffset: 4)
        keyboard.type("i")
        XCTAssertEqual(keyboard.field.rendered, "x ;h endi‸")
    }

    func testTheTextAlreadyInTheFieldCounts() {
        keyboard.field.setText("word")
        keyboard.type(";sig ")
        XCTAssertEqual(keyboard.field.rendered, "word;sig ‸", "a word boundary is needed before the trigger")
    }
}
#endif
