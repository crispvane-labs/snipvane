#if os(macOS)
import AppKit
import XCTest
@testable import TextExpanderAppleCore
@testable import TextExpanderAppleUI

/// Every test uses its own folder and its own named pasteboard, never the user's clipboard.
@MainActor
final class VaultViewModelTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("snipvane-model-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("SnipVane", isDirectory: true)
        pasteboard = NSPasteboard(name: .init("snipvane-test-\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        try? setPermissions(0o755)
        try? FileManager.default.removeItem(at: root)
        pasteboard.releaseGlobally()
    }

    // MARK: - Helpers

    private func launch(keychain: any KeychainBacking = InMemoryKeychainBacking()) -> AppleVaultViewModel {
        AppleVaultViewModel(
            keychain: keychain,
            appGroupStore: AppGroupIndexStore(containerURL: root.appendingPathComponent("cache")),
            markdownStore: MarkdownSnippetStore(folderURL: folder),
            pasteboard: pasteboard
        )
    }

    private func save(_ trigger: String, _ replacement: String, in model: AppleVaultViewModel) {
        model.triggerDraft = trigger
        model.replacementDraft = replacement
        model.saveDraftSnippet()
    }

    private func replacement(of trigger: String, in model: AppleVaultViewModel) -> String? {
        model.entries.first { $0.trigger == trigger }?.replacement
    }

    private func setPermissions(_ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
    }

    private func copy(_ text: String, marked types: [String] = []) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        for type in types {
            pasteboard.setData(Data(), forType: .init(type))
        }
    }

    // MARK: - Editing

    func testRenamingASnippetOntoAnExistingTriggerIsRefused() throws {
        let model = launch()
        save(";a", "Alpha", in: model)
        save(";b", "Beta", in: model)

        model.beginEditing(try XCTUnwrap(model.entries.first { $0.trigger == ";a" }))
        model.triggerDraft = ";b"
        model.saveDraftSnippet()

        XCTAssertEqual(replacement(of: ";a", in: model), "Alpha")
        XCTAssertEqual(replacement(of: ";b", in: model), "Beta", "the other snippet must not be hidden")
        XCTAssertNotNil(model.editingEntryID, "the edit stays open so the trigger can be corrected")
        XCTAssertTrue(model.statusMessage.contains(";b"), model.statusMessage)
    }

    func testTriggersTooLongForTheTypingBufferAreRefused() {
        let model = launch()
        save(String(repeating: "x", count: 62), "fits", in: model)
        XCTAssertEqual(replacement(of: String(repeating: "x", count: 62), in: model), "fits")
        save(String(repeating: "y", count: 63), "never expands correctly", in: model)
        XCTAssertNil(replacement(of: String(repeating: "y", count: 63), in: model))
        XCTAssertTrue(model.statusMessage.contains("62"), model.statusMessage)
    }

    func testEditingKeepsAppExclusions() throws {
        let cache = AppGroupIndexStore(containerURL: root.appendingPathComponent("cache"))
        try cache.writeEntries([CompactIndexEntry(trigger: ";a", replacement: "Alpha", appExclusions: ["com.example.bank"])])
        let model = AppleVaultViewModel(keychain: InMemoryKeychainBacking(), appGroupStore: cache, pasteboard: pasteboard)
        model.beginEditing(try XCTUnwrap(model.entries.first))
        model.replacementDraft = "Edited"
        model.saveDraftSnippet()
        XCTAssertEqual(model.entries.first?.replacement, "Edited")
        XCTAssertEqual(model.entries.first?.appExclusions, ["com.example.bank"])
    }

    // MARK: - Deleting

    func testASnippetWhoseFileCannotBeDeletedStaysInTheList() throws {
        let model = launch()
        save(";a", "Alpha", in: model)
        try setPermissions(0o555)
        model.deleteEntry(id: try XCTUnwrap(model.entries.first { $0.trigger == ";a" }).id)
        XCTAssertEqual(replacement(of: ";a", in: model), "Alpha")
        XCTAssertTrue(model.statusMessage.contains("Could not delete"), model.statusMessage)

        // Trying again once the folder is writable has to work.
        try setPermissions(0o755)
        model.deleteEntry(id: try XCTUnwrap(model.entries.first { $0.trigger == ";a" }).id)
        XCTAssertNil(replacement(of: ";a", in: model))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(";a.md").path))
    }

    func testDeleteAllIsStillEmptyAfterARelaunch() {
        let model = launch()
        XCTAssertEqual(model.entries.map(\.trigger), [";date", ";meet"], "a first launch creates two examples")
        model.deleteAccountAndSyncedData()
        XCTAssertEqual(launch().entries, [])
    }

    func testDeleteAllErasesTheFilesEvenWhenTheKeychainFails() {
        struct BrokenKeychain: KeychainBacking {
            func setData(_ data: Data, forKey key: String) throws {}
            func getData(forKey key: String) throws -> Data? { nil }
            func delete(forKey key: String) throws {}
            func wipeAll() throws { throw AppleStorageError.keychainStatus(-25308) }
        }
        let model = launch(keychain: BrokenKeychain())
        save(";secret", "private text", in: model)
        model.deleteAccountAndSyncedData()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertEqual(model.entries, [])
        XCTAssertTrue(model.statusMessage.contains("failed"), model.statusMessage)
    }

    // MARK: - Launching

    func testAnUnreadableFolderIsReportedAndTheLastKnownSnippetsKeepWorking() throws {
        save(";a", "Alpha", in: launch())
        // macOS behaves like this when access to the Documents folder is denied.
        try setPermissions(0o000)
        let model = launch()
        XCTAssertEqual(replacement(of: ";a", in: model), "Alpha")
        XCTAssertEqual(try model.engine.expandByTrigger(";a", context: .current())?.text, "Alpha")
        XCTAssertTrue(model.statusMessage.contains("Could not read"), model.statusMessage)
    }

    // MARK: - A folder that is moved or deleted

    private func moveFolderAway() throws -> URL {
        let elsewhere = root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        return elsewhere
    }

    func testMovingTheFolderAwayKeepsTheLastKnownSnippets() throws {
        let model = launch()
        save(";a", "Alpha", in: model)
        let elsewhere = try moveFolderAway()
        model.reloadFromMarkdownFolder()
        XCTAssertEqual(replacement(of: ";a", in: model), "Alpha")
        XCTAssertTrue(model.statusMessage.contains("Could not read"), model.statusMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "an empty folder would be in the way when it is moved back")

        try FileManager.default.moveItem(at: elsewhere, to: folder)
        model.reloadFromMarkdownFolder()
        XCTAssertEqual(model.entries.map(\.trigger), [";a", ";date", ";meet"])
        XCTAssertFalse(model.statusMessage.contains("Could not read"), model.statusMessage)
    }

    func testRelaunchingWithoutTheFolderUsesTheLastKnownSnippets() throws {
        save(";a", "Alpha", in: launch())
        _ = try moveFolderAway()
        XCTAssertEqual(replacement(of: ";a", in: launch()), "Alpha")
        XCTAssertEqual(replacement(of: ";a", in: launch()), "Alpha", "and the launch after that")
    }

    func testSavingAfterTheFolderDisappearedKeepsTheOtherSnippets() throws {
        let model = launch()
        save(";a", "Alpha", in: model)
        _ = try moveFolderAway()
        model.reloadFromMarkdownFolder()
        save(";b", "Beta", in: model)
        XCTAssertEqual(model.entries.map(\.trigger), [";a", ";b", ";date", ";meet"])
        XCTAssertEqual(launch().entries.map(\.trigger), [";a", ";b", ";date", ";meet"])
    }

    // MARK: - Copying

    func testCopyFillsInTheClipboardMacro() {
        let model = launch()
        save(";quote", "> {{clipboard}}", in: model)
        copy("quoted text")
        model.expandAndCopySnippet(trigger: ";quote")
        XCTAssertEqual(pasteboard.string(forType: .string), "> quoted text")
    }

    func testPasswordsCopiedByAPasswordManagerAreNotUsed() {
        let model = launch()
        save(";quote", "> {{clipboard}}", in: model)
        copy("hunter2", marked: ["org.nspasteboard.ConcealedType"])
        model.expandAndCopySnippet(trigger: ";quote")
        XCTAssertEqual(pasteboard.string(forType: .string), "> ")
    }

    func testCopyWorksWhilePasswordEntryIsActiveInAnotherApp() {
        let model = launch()
        save(";a", "Alpha", in: model)
        model.engine.setSecureField(true)
        model.expandAndCopySnippet(trigger: ";a")
        XCTAssertEqual(pasteboard.string(forType: .string), "Alpha")
    }
}
#endif
