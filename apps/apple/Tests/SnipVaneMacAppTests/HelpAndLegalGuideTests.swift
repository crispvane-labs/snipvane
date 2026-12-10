#if os(macOS)
import XCTest
@testable import SnipVaneMacApp
@testable import TextExpanderAppleCore

@MainActor
final class HelpAndLegalGuideTests: XCTestCase {
    func testMatchModeGuideCoversAllThreeBoundariesWithPlainEnglishExamples() {
        let items = HelpAndLegalView.matchModeGuideItems
        XCTAssertEqual(
            items.map(\.boundary),
            [.wordBoundary, .delimiter, .immediate],
            "Help & Macros guide must explain Word Boundary, Delimiter, and Immediate in order"
        )

        for item in items {
            XCTAssertFalse(item.title.isEmpty)
            XCTAssertFalse(item.badge.isEmpty)
            XCTAssertFalse(item.plainSummary.isEmpty)
            XCTAssertFalse(item.howToUse.isEmpty)
            XCTAssertFalse(item.expandsExample.isEmpty)
            XCTAssertFalse(item.doesNotExpandExample.isEmpty)
            XCTAssertFalse(item.bestFor.isEmpty)

            let hint = HelpAndLegalView.shortMatchHint(for: item.boundary)
            XCTAssertFalse(hint.isEmpty)
        }

        XCTAssertEqual(
            Set(items.map { HelpAndLegalView.shortMatchHint(for: $0.boundary) }).count,
            3,
            "Each match mode must have a distinct inline hint"
        )
    }

    func testGuideExamplesMatchActualEngineBehavior() throws {
        // 1. Word Boundary example: "ty " expands, "(ty)" expands, "party " stays untouched.
        let wordEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "ty", replacement: "Thank you!", boundary: .wordBoundary)
        ])
        XCTAssertEqual(try typeText("ty ", into: wordEngine), "Thank you! ")

        wordEngine.resetContext()
        XCTAssertEqual(try typeText("(ty)", into: wordEngine), "(Thank you!)")

        wordEngine.resetContext()
        XCTAssertEqual(try typeText("party ", into: wordEngine), "party ")

        // 2. Delimiter example: empty box "ty" and "hello ty" expand immediately; "party" and "hello.ty" stay untouched.
        let delimEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "ty", replacement: "Thank you!", boundary: .delimiter)
        ])
        XCTAssertEqual(try typeText("ty", into: delimEngine), "Thank you!")

        delimEngine.resetContext()
        XCTAssertEqual(try typeText("hello ty", into: delimEngine), "hello Thank you!")

        delimEngine.resetContext()
        XCTAssertEqual(try typeText("party", into: delimEngine), "party")

        delimEngine.resetContext()
        XCTAssertEqual(try typeText("hello.ty", into: delimEngine), "hello.ty")

        // 3. Immediate example: ";addr" expands even attached to another word, and "party" with "ty" becomes "parThank you!".
        let immediateSymbolEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";addr", replacement: "123 Example St", boundary: .immediate)
        ])
        XCTAssertEqual(try typeText("home;addr", into: immediateSymbolEngine), "home123 Example St")

        let immediateWordEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "ty", replacement: "Thank you!", boundary: .immediate)
        ])
        XCTAssertEqual(try typeText("party", into: immediateWordEngine), "parThank you!")
    }

    func testBundledLegalAndPrivacyDocumentsRenderWithoutRawMarkdownSyntax() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SnipVaneMacAppTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // repo

        let filenames = [
            "PRIVACY.md",
            "SECURITY.md",
            "TRADEMARK_NOTICE.md",
            "LICENSE",
            "THIRD_PARTY_NOTICES.md",
        ]

        for filename in filenames {
            let fileURL = repoRoot.appendingPathComponent(filename)
            let raw = try String(contentsOf: fileURL, encoding: .utf8)
            let blocks = HelpDocumentRenderer.parse(raw)
            XCTAssertFalse(blocks.isEmpty, "\(filename) must parse into non-empty blocks")

            let rendered = HelpDocumentRenderer.plainText(from: raw)
            XCTAssertFalse(rendered.isEmpty, "\(filename) must render non-empty text")
            XCTAssertFalse(rendered.contains("**"), "\(filename) still contains raw ** bold markers")
            XCTAssertFalse(rendered.contains("```"), "\(filename) still contains raw code fences")
            XCTAssertFalse(rendered.contains("===="), "\(filename) still contains raw === underlines")
            XCTAssertFalse(rendered.contains("----"), "\(filename) still contains raw --- underlines")
            XCTAssertFalse(rendered.contains("| :---"), "\(filename) still contains raw table alignment rows")
            XCTAssertFalse(rendered.contains("`"), "\(filename) still contains raw backticks")

            for line in rendered.components(separatedBy: "\n") {
                XCTAssertFalse(line.hasPrefix("# "), "\(filename) still contains raw '# ' heading: \(line)")
                XCTAssertFalse(line.hasPrefix("## "), "\(filename) still contains raw '## ' heading: \(line)")
                XCTAssertFalse(line.hasPrefix("### "), "\(filename) still contains raw '### ' heading: \(line)")
                XCTAssertFalse(line.hasPrefix("- "), "\(filename) still contains raw '- ' bullet: \(line)")
            }
        }
    }

    private func typeText(_ text: String, into engine: CompactKeyboardEngine) throws -> String {
        var output = ""
        for ch in text {
            if let action = try engine.processCharacter(ch, context: .current(), clipboard: { nil }) {
                let dropCount = max(0, action.deleteCharacters - 1)
                if dropCount > 0 {
                    output = String(output.dropLast(min(dropCount, output.count)))
                }
                output += action.insertText
            } else {
                output.append(ch)
            }
        }
        return output
    }
}
#endif
