#if os(macOS)
import XCTest
@testable import SnipVaneMacApp
@testable import TextExpanderAppleCore

@MainActor
final class MarkdownFolderWatcherTests: XCTestCase {
    private var folder: URL!
    private var changes = 0

    override func setUp() async throws {
        changes = 0
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("snipvane-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func watch() -> MarkdownFolderWatcher {
        MarkdownFolderWatcher(store: MarkdownSnippetStore(folderURL: folder)) { [unowned self] in changes += 1 }
    }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: false, encoding: .utf8)
    }

    /// Lets the main run loop work until something changed or the time is up.
    private func waitForChange(after count: Int, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while changes <= count, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func testNoticesNewEditedRenamedAndRemovedFiles() async throws {
        let watcher = watch()
        defer { watcher.stopWatching() }
        let file = folder.appendingPathComponent("a.md")
        let steps: [(String, () throws -> Void)] = [
            ("created", { try self.write("one", to: "a.md") }),
            ("edited in place", { try self.write("two!", to: "a.md") }),
            ("renamed", { try FileManager.default.moveItem(at: file, to: self.folder.appendingPathComponent("b.md")) }),
            ("removed", { try FileManager.default.removeItem(at: self.folder.appendingPathComponent("b.md")) }),
        ]
        for (name, step) in steps {
            let before = changes
            try step()
            await waitForChange(after: before)
            XCTAssertGreaterThan(changes, before, name)
        }
    }

    func testNoticesAFolderThatComesBack() async throws {
        try write("one", to: "a.md")
        let watcher = watch()
        defer { watcher.stopWatching() }
        let elsewhere = folder.appendingPathExtension("moved")
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        await waitForChange(after: 0)
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.moveItem(at: elsewhere, to: folder)
        await waitForChange(after: 1)
        XCTAssertEqual(changes, 2)
    }

    func testStartingDoesNotCreateAMissingFolder() throws {
        try FileManager.default.removeItem(at: folder)
        let watcher = watch()
        watcher.stopWatching()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testRestartingManyTimesDoesNotLeakFileDescriptors() async throws {
        func openDescriptors() -> Int {
            (0..<getdtablesize()).count { fcntl($0, F_GETFD) != -1 }
        }
        let watcher = watch()
        let before = openDescriptors()
        for _ in 0..<500 {
            watcher.restartWatching()
        }
        // Descriptors are closed on the main queue, after the source has been cancelled.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(openDescriptors(), before)
        watcher.stopWatching()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(openDescriptors(), before - 1)
    }

    func testACheckDoesNotHoldUpTheMainThread() throws {
        // Key presses of the whole system are handled on the main thread, and a folder can be large or on a slow drive.
        for index in 0..<5_000 {
            try write("text", to: "snippet \(index).md")
        }
        let watcher = watch()
        defer { watcher.stopWatching() }
        let clock = ContinuousClock()
        let durations = (0..<20).map { _ in clock.measure { watcher.checkForChanges() } }
        XCTAssertLessThan(durations.max()!, .milliseconds(10))
    }
}
#endif
