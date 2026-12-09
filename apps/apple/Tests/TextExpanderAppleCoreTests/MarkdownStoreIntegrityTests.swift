import Foundation
import XCTest
@testable import TextExpanderAppleCore

final class MarkdownStoreIntegrityTests: XCTestCase {
    private var folder: URL!
    private var store: MarkdownSnippetStore!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("snipvane-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = MarkdownSnippetStore(folderURL: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Helpers

    private func write(_ text: String, to name: String, modified: TimeInterval = 0) throws {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_790_000_000 + modified)],
            ofItemAtPath: url.path
        )
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func fileNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    private func file(id: String, trigger: String, body: String) -> String {
        "---\nid: \(id)\ntrigger: \(trigger)\nboundary: wordBoundary\ncaseMode: exact\n---\n\(body)\n"
    }

    private let sharedID = "11111111-2222-4333-8444-555555555555"

    // MARK: - Snippets must not disappear

    func testTriggerStartingWithADotSurvivesAReload() throws {
        try store.saveEntry(CompactIndexEntry(trigger: ".sig", replacement: "Kind regards"))
        XCTAssertEqual(try store.loadEntries().map(\.trigger), [".sig"])
    }

    func testSnippetsThatVersion102SavedAsHiddenFilesAreFoundAgain() throws {
        try write(file(id: sharedID, trigger: ".sig", body: "Kind regards"), to: ".sig.md")
        // Hidden files that are not such a snippet stay ignored.
        try write("\u{0}\u{5}\u{16}\u{7}metadata", to: "._;date.md")
        try write(file(id: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE", trigger: ";old", body: "Hidden on purpose"), to: ".old.md")
        XCTAssertEqual(try store.loadEntries().map(\.trigger), [".sig"])
    }

    func testLongAndEmojiTriggersCanBeSaved() throws {
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 30)
        try store.saveEntry(CompactIndexEntry(trigger: family + "a", replacement: "first"))
        try store.saveEntry(CompactIndexEntry(trigger: family + "b", replacement: "second"))
        let loaded = Dictionary(uniqueKeysWithValues: try store.loadEntries().map { ($0.trigger, $0.replacement) })
        XCTAssertEqual(loaded, [family + "a": "first", family + "b": "second"])
    }

    // MARK: - Duplicated files

    func testDuplicatingAFileInFinderGivesTwoIndependentSnippets() throws {
        try write(file(id: sharedID, trigger: ";a", body: "Original"), to: ";a.md", modified: 0)
        try write(file(id: sharedID, trigger: ";b", body: "Edited copy"), to: ";a copy.md", modified: 60)

        let entries = try store.loadEntries()
        XCTAssertEqual(entries.map(\.trigger), [";a", ";b"])
        XCTAssertEqual(Set(entries.map(\.id)).count, 2, "two rows with one ID act on each other's file")

        // Deleting one must leave the other file alone.
        try store.deleteEntry(id: try XCTUnwrap(entries.first { $0.trigger == ";a" }).id)
        XCTAssertEqual(try store.loadEntries().map(\.trigger), [";b"])
        XCTAssertEqual(try read(";a copy.md"), file(id: sharedID, trigger: ";b", body: "Edited copy"))
    }

    func testEditingEitherOfTwoDuplicatedFilesLeavesTheOtherUnchanged() throws {
        for editedTrigger in [";a", ";b"] {
            try write(file(id: sharedID, trigger: ";a", body: "Original"), to: ";a.md", modified: 0)
            try write(file(id: sharedID, trigger: ";b", body: "Copy"), to: ";a copy.md", modified: 60)
            store = MarkdownSnippetStore(folderURL: folder)

            var edited = try XCTUnwrap(try store.loadEntries().first { $0.trigger == editedTrigger })
            edited.replacement = "Changed in the app"
            try store.saveEntry(edited)

            var expected = [";a": "Original", ";b": "Copy"]
            expected[editedTrigger] = "Changed in the app"
            let reloaded = Dictionary(uniqueKeysWithValues: try store.loadEntries().map { ($0.trigger, $0.replacement) })
            XCTAssertEqual(reloaded, expected, "after editing \(editedTrigger)")
            for name in try fileNames() {
                try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    func testAnOpenEditStaysWithItsFileWhenACopyAppears() throws {
        try write(file(id: sharedID, trigger: ";z", body: "Original"), to: ";z.md", modified: 0)
        let beingEdited = try XCTUnwrap(try store.loadEntries().first)
        // The copy is newer and also sorts first by name.
        try write(file(id: sharedID, trigger: ";copy", body: "Copy"), to: ";a.md", modified: 60)
        _ = try store.loadEntries()
        XCTAssertEqual(store.fileURL(for: beingEdited.id)?.lastPathComponent, ";z.md")
    }

    func testTriggersThatShareAFileNameSurviveRepeatedEdits() throws {
        // "a/b" and "a:b" both become "a_b.md". The folder is also reached through a symbolic link.
        let link = folder.deletingLastPathComponent().appendingPathComponent("snipvane-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        defer { try? FileManager.default.removeItem(at: link) }
        for root in [folder!, link] {
            let store = MarkdownSnippetStore(folderURL: root)
            try store.saveEntry(CompactIndexEntry(trigger: "a/b", replacement: "slash 0"))
            try store.saveEntry(CompactIndexEntry(trigger: "a:b", replacement: "colon 0"))
            for round in 1...3 {
                for var entry in try store.loadEntries() {
                    entry.replacement = "\(entry.trigger == "a/b" ? "slash" : "colon") \(round)"
                    try store.saveEntry(entry)
                }
                let reloaded = Dictionary(uniqueKeysWithValues: try store.loadEntries().map { ($0.trigger, $0.replacement) })
                XCTAssertEqual(reloaded, ["a/b": "slash \(round)", "a:b": "colon \(round)"])
            }
            try store.wipeAllMarkdownFiles()
        }
    }

    func testEditingALinkedSnippetChangesTheFileItPointsTo() throws {
        let elsewhere = folder.appendingPathComponent("dotfiles", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let target = elsewhere.appendingPathComponent("signature.txt")
        try Data(file(id: sharedID, trigger: ";sig", body: "Old").utf8).write(to: target)
        let link = folder.appendingPathComponent(";sig.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        var entry = try XCTUnwrap(try store.loadEntries().first)
        entry.replacement = "New"
        try store.saveEntry(entry)

        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).hasSuffix("---\nNew\n"))
    }

    // MARK: - Reading files written by other editors

    func testByteOrderMarkDoesNotHideTheFrontmatter() throws {
        try write("\u{FEFF}" + file(id: sharedID, trigger: ";bom", body: "Saved by Notepad"), to: "bom.md")
        let entry = try XCTUnwrap(try store.loadEntries().first)
        XCTAssertEqual(entry.trigger, ";bom")
        XCTAssertEqual(entry.replacement, "Saved by Notepad")
    }

    func testUTF16FilesAreRead() throws {
        let text = file(id: sharedID, trigger: ";wide", body: "Saved as Unicode")
        try XCTUnwrap(text.data(using: .utf16)).write(to: folder.appendingPathComponent("wide.md"))
        XCTAssertEqual(try store.loadEntries().first?.trigger, ";wide")
    }

    func testFrontmatterWithoutABodyIsNotASnippet() throws {
        // A file that is still being written, or whose editor does not add a final line break.
        try write("---\ntrigger: ;x\nboundary: immediate\n---", to: "draft.md")
        XCTAssertEqual(try store.loadEntries(), [])
    }

    // MARK: - Round trips

    func testTriggersWithQuotesKeepThem() throws {
        for trigger in ["\"hi\"", "'x'", "\"\"", "''", "\"a'b\"", "\"", "a\"b", "\"'\"'\""] {
            let entry = CompactIndexEntry(trigger: trigger, replacement: "text")
            let parsed = MarkdownSnippetStore.parseMarkdown(
                MarkdownSnippetStore.serializeMarkdown(entry),
                fileURL: URL(fileURLWithPath: "/tmp/fallback.md")
            )
            XCTAssertEqual(parsed?.trigger, trigger)
        }
        // Quoted YAML written by hand still loses its quotes.
        let byHand = MarkdownSnippetStore.parseMarkdown(
            "---\ntrigger: \";sig\"\n---\ntext",
            fileURL: URL(fileURLWithPath: "/tmp/fallback.md")
        )
        XCTAssertEqual(byHand?.trigger, ";sig")
    }

    func testALineBreakInATriggerCannotCorruptTheFile() throws {
        let entry = CompactIndexEntry(trigger: "a\n---\nb", replacement: "The real text")
        let parsed = try XCTUnwrap(MarkdownSnippetStore.parseMarkdown(
            MarkdownSnippetStore.serializeMarkdown(entry),
            fileURL: URL(fileURLWithPath: "/tmp/fallback.md")
        ))
        XCTAssertEqual(parsed.trigger, "a --- b")
        XCTAssertEqual(parsed.replacement, "The real text")
    }

    func testEditingKeepsFrontmatterThatBelongsToOtherApps() throws {
        try write("""
        ---
        aliases: [signature]
        trigger: ;sig
        tags:
          - work
          - email
        ---
        Old text

        """, to: ";sig.md")
        var entry = try XCTUnwrap(try store.loadEntries().first)
        entry.replacement = "New text"
        try store.saveEntry(entry)

        let saved = try read(";sig.md")
        XCTAssertTrue(saved.contains("\naliases: [signature]\n"), saved)
        XCTAssertTrue(saved.contains("\ntags:\n  - work\n  - email\n"), saved)
        XCTAssertEqual(saved.components(separatedBy: "\ntrigger:").count, 2, "the trigger must be written once")
        XCTAssertEqual(try store.loadEntries().first?.replacement, "New text")
    }

    func testRandomSnippetsRoundTripThroughFiles() throws {
        var generator = SeededGenerator(seed: 42)
        let triggerCharacters = Array(";.:/\\\"'#-_@!?*<>|&%$ abcXYZ09éß签👍🇦🇺{}[]()")
        let bodyPieces = [
            "---", "\n---\n", "\n", "\n\n", " ", "\t", "trigger: no", "id: 1", "# Heading", "- item", "{{date}}", "$|",
            "é", "签名", "👩‍💻", "\"", "'", ":", "end",
        ]
        var expected: [String: String] = [:]
        for _ in 0..<300 {
            let length = Int.random(in: 1...12, using: &generator)
            let trigger = String((0..<length).map { _ in triggerCharacters.randomElement(using: &generator)! })
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty, expected[trigger] == nil else { continue }
            let body = (0..<Int.random(in: 1...8, using: &generator))
                .map { _ in bodyPieces.randomElement(using: &generator)! }
                .joined()
            expected[trigger] = body
            try store.saveEntry(CompactIndexEntry(trigger: trigger, replacement: body))
        }
        XCTAssertGreaterThan(expected.count, 250)
        let loaded = Dictionary(try store.loadEntries().map { ($0.trigger, $0.replacement) }, uniquingKeysWith: { first, _ in first })
        for (trigger, body) in expected where loaded[trigger] != body {
            XCTFail("\(trigger.debugDescription): saved \(body.debugDescription), loaded \(String(describing: loaded[trigger]?.debugDescription))")
        }
        XCTAssertEqual(loaded.count, expected.count)
    }

    // MARK: - Delete All

    func testDeleteAllRemovesSnippetFilesButNotFolders() throws {
        try write("text", to: "plain.md")
        try write(file(id: sharedID, trigger: ".sig", body: "Hidden"), to: ".sig.md")
        try write("keep", to: "readme.txt")
        let project = folder.appendingPathComponent("Project.md", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: project.appendingPathComponent("thesis.txt"))

        try store.wipeAllMarkdownFiles()

        XCTAssertEqual(try fileNames(), ["readme.txt", "Project.md"])
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("thesis.txt"), encoding: .utf8), "precious")
    }

    func testDeleteAllContinuesPastAFileItCannotRemove() throws {
        // Each file is locked in turn, because the order in which a disk lists them is not fixed.
        let names = ["a.md", "b.md", "c.md", "d.md"]
        for name in names {
            for name in names {
                try write("text", to: name)
            }
            let locked = folder.appendingPathComponent(name)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
            XCTAssertThrowsError(try store.wipeAllMarkdownFiles(), "the failure has to be reported")
            XCTAssertEqual(try fileNames(), [name])
        }
    }

    func testDeletingGoesThroughTheGivenFunctionSoTheAppCanUseTheTrash() throws {
        let bin = folder.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        store = MarkdownSnippetStore(folderURL: folder) { url in
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        let entry = CompactIndexEntry(trigger: ";a", replacement: "Alpha")
        try store.saveEntry(entry)
        try store.deleteEntry(id: entry.id)
        XCTAssertEqual(try store.loadEntries(), [])
        XCTAssertTrue(try String(contentsOf: bin.appendingPathComponent(";a.md"), encoding: .utf8).hasSuffix("Alpha\n"))
    }

    // MARK: - Files changing underneath the app

    func testLoadingWhileAnotherProcessRewritesTheFolder() throws {
        for index in 0..<40 {
            try write(file(id: UUID().uuidString, trigger: ";t\(index)", body: "v0"), to: "t\(index).md")
        }
        let folder = self.folder!
        let writer = DispatchQueue(label: "external-editor")
        let finished = expectation(description: "external edits finished")
        writer.async {
            for round in 1...50 {
                for index in 0..<40 {
                    let url = folder.appendingPathComponent("t\(index).md")
                    if (round + index) % 7 == 0 { try? FileManager.default.removeItem(at: url) }
                    let text = "---\ntrigger: ;t\(index)\n---\nv\(round)\n"
                    try? text.write(to: url, atomically: true, encoding: .utf8)
                }
            }
            finished.fulfill()
        }
        for _ in 0..<200 {
            for entry in try store.loadEntries() {
                XCTAssertTrue(entry.trigger.hasPrefix(";t") && entry.replacement.hasPrefix("v"), "half-written file was loaded")
            }
        }
        wait(for: [finished], timeout: 60)
        XCTAssertEqual(Set(try store.loadEntries().map(\.replacement)), ["v50"])
        XCTAssertEqual(try store.loadEntries().count, 40)
    }
}
