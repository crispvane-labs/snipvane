#if os(macOS)
import AppKit
import XCTest
@testable import SnipVaneMacApp
@testable import TextExpanderAppleCore

/// Drives the Live Test Pad's text view directly, without a window or the real clipboard.
@MainActor
final class TestPadTests: XCTestCase {
    private var textView: TestPadNSTextView!
    private var clipboardReads = 0

    override func setUp() async throws {
        clipboardReads = 0
        textView = TestPadNSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        textView.allowsUndo = true
        textView.engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";sig", replacement: "Regards", boundary: .wordBoundary),
            CompactIndexEntry(trigger: ";note", replacement: "Item: $| tail", boundary: .wordBoundary),
            CompactIndexEntry(trigger: ";q", replacement: "> {{clipboard}}", boundary: .immediate),
            CompactIndexEntry(trigger: ";fam", replacement: "👨‍👩‍👧‍👦 e\u{301} $|👍🏽", boundary: .immediate),
        ])
        textView.clipboardText = { [unowned self] in
            clipboardReads += 1
            return "copied"
        }
    }

    private func type(_ text: String) {
        for character in text {
            switch character {
            case "\n": textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            case "\t": textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
            case "⌫": textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            default: textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }

    /// The text with the caret as `‸`.
    private var rendered: String {
        (textView.string as NSString).replacingCharacters(in: NSRange(location: textView.selectedRange().location, length: 0), with: "‸")
    }

    func testExpandsAndUndoes() {
        type("a ;sig ")
        XCTAssertEqual(rendered, "a Regards ‸")
        type("⌫")
        XCTAssertEqual(rendered, "a ;sig ‸")
        type("⌫⌫")
        XCTAssertEqual(rendered, "a ;si‸")
    }

    func testReturnAndTabCompleteATriggerToo() {
        type("a ;sig\n;sig\tb")
        XCTAssertEqual(rendered, "a Regards\nRegards\tb‸")
    }

    func testUndoesAnExpansionThatPlacedTheCaret() {
        type("a ;note ")
        XCTAssertEqual(rendered, "a Item: ‸ tail ")
        type("⌫")
        XCTAssertEqual(rendered, "a ;note ‸")
    }

    func testUndoesAnExpansionWithEmojiAndAccents() {
        type("a ;fam")
        XCTAssertEqual(rendered, "a 👨‍👩‍👧‍👦 e\u{301} ‸👍🏽")
        type("⌫")
        XCTAssertEqual(rendered, "a ;fam‸")
    }

    func testBackspaceDeletesOneCharacterAfterAnyCaretMovement() {
        let movements: [Selector] = [
            #selector(NSResponder.moveLeft(_:)),
            #selector(NSResponder.moveBackward(_:)),
            #selector(NSResponder.moveWordLeft(_:)),
            #selector(NSResponder.moveWordBackward(_:)),
            #selector(NSResponder.moveToLeftEndOfLine(_:)),
        ]
        for movement in movements {
            textView.string = ""
            textView.engine?.resetContext()
            type("Important ;sig ")
            textView.doCommand(by: movement)
            let caret = textView.selectedRange().location
            type("⌫")
            let expected = NSMutableString(string: "Important Regards ")
            if caret > 0 { expected.deleteCharacters(in: NSRange(location: caret - 1, length: 1)) }
            XCTAssertEqual(textView.string, expected as String, "after \(movement)")
        }
    }

    func testBackspaceDeletesOneCharacterAfterTheTextBehindTheCaretChanged() {
        type("a ;note ")
        textView.doCommand(by: #selector(NSResponder.deleteForward(_:)))
        type("⌫")
        XCTAssertEqual(rendered, "a Item:‸tail ")
    }

    func testTheClipboardIsOnlyReadForSnippetsThatUseIt() {
        type("ordinary typing ;sig ")
        XCTAssertEqual(clipboardReads, 0)
        type(";q")
        XCTAssertEqual(clipboardReads, 1)
        XCTAssertEqual(rendered, "ordinary typing Regards > copied‸")
    }

    func testDelimiterDoesNotExpandMidWordForHelloJJInTestPad() {
        textView.engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .delimiter)
        ])
        type("hellojj")
        XCTAssertEqual(rendered, "hellojj‸")

        type(" jj")
        XCTAssertEqual(rendered, "hellojj Alex Citizen‸")

        // Back-to-back without whitespace after an expansion must not re-fire
        type("jj")
        XCTAssertEqual(rendered, "hellojj Alex Citizenjj‸")

        // Newline starts a fresh delimiter boundary
        type("\njj")
        XCTAssertEqual(rendered, "hellojj Alex Citizenjj\nAlex Citizen‸")
    }

    func testWordBoundaryDoesNotExpandHelloJJWithoutTrailingDelimiterInTestPad() {
        textView.engine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .wordBoundary)
        ])
        type("hellojj ")
        XCTAssertEqual(rendered, "hellojj ‸")

        type("jj")
        XCTAssertEqual(rendered, "hellojj jj‸")

        type(" ")
        XCTAssertEqual(rendered, "hellojj Alex Citizen ‸")
    }
}
#endif
