import Foundation
import XCTest
@testable import TextExpanderAppleCore
@testable import TextExpanderAppleUI

final class SandboxPreflightTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("snipvane-sandbox-preflight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "com.crispvane.snipvane.tests.\(UUID().uuidString)"
        isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        isolatedDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testColdStartWithCleanDefaultsResolvesDefaultDocumentsPathWithoutStaleBookmark() {
        let resolved = MarkdownSnippetStore.resolvedInitialFolder(userDefaults: isolatedDefaults)
        XCTAssertEqual(resolved.url, MarkdownSnippetStore.defaultDocumentsSnipVaneURL())
        XCTAssertFalse(resolved.isSecurityScopedActive)
    }

    @MainActor
    func testCleanFirstLaunchSeedsStarterSnippetsOnceAndPreservesIntentionalEmptyFolder() throws {
        let freshFolder = tempRoot.appendingPathComponent("FirstLaunchSnippets", isDirectory: true)
        let groupDir = tempRoot.appendingPathComponent("AppGroup", isDirectory: true)
        let keychain = InMemoryKeychainBacking()
        let groupStore = AppGroupIndexStore(containerURL: groupDir)
        let mdStore = MarkdownSnippetStore(folderURL: freshFolder)

        let firstLaunch = AppleVaultViewModel(
            keychain: keychain,
            appGroupStore: groupStore,
            markdownStore: mdStore
        )
        XCTAssertEqual(firstLaunch.entries.map(\.trigger).sorted(), [";date", ";meet"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshFolder.path))

        // Wipe all snippets and verify relaunch respects an intentionally empty existing folder.
        firstLaunch.deleteAccountAndSyncedData()
        XCTAssertTrue(firstLaunch.entries.isEmpty)

        let relaunch = AppleVaultViewModel(
            keychain: keychain,
            appGroupStore: groupStore,
            markdownStore: MarkdownSnippetStore(folderURL: freshFolder)
        )
        XCTAssertTrue(relaunch.entries.isEmpty, "Existing empty folder must not be re-seeded on relaunch")
    }

    func testFolderPreferencePersistenceAndSecurityScopedLifecycleBalance() throws {
        let firstFolder = tempRoot.appendingPathComponent("FolderA", isDirectory: true)
        let secondFolder = tempRoot.appendingPathComponent("FolderB", isDirectory: true)

        let store = MarkdownSnippetStore(folderURL: firstFolder, isSecurityScopedActive: true)
        XCTAssertEqual(store.activeSecurityScopedFolderURL, firstFolder)

        try store.setFolderURL(secondFolder, persistIn: isolatedDefaults)
        XCTAssertEqual(store.folderURL, secondFolder)
        XCTAssertEqual(
            isolatedDefaults.string(forKey: MarkdownSnippetStore.folderPreferenceKey),
            secondFolder.path
        )

        // Switching folders must release firstFolder's security-scoped handle (active URL is either nil or secondFolder).
        XCTAssertNotEqual(store.activeSecurityScopedFolderURL, firstFolder)
        if let active = store.activeSecurityScopedFolderURL {
            XCTAssertEqual(active, secondFolder)
        }

        // Simulated relaunch resolves the saved folder path cleanly even if bookmark data is unavailable in CLI tests.
        let resolved = MarkdownSnippetStore.resolvedInitialFolder(userDefaults: isolatedDefaults)
        XCTAssertEqual(resolved.url.standardizedFileURL.path, secondFolder.standardizedFileURL.path)
    }

    @MainActor
    func testMissingBookmarkedFolderOnRelaunchFailsGracefullyWithoutCrashing() throws {
        let missingFolder = tempRoot.appendingPathComponent("UnmountedDrive/SnipVane", isDirectory: true)
        let groupDir = tempRoot.appendingPathComponent("AppGroupFallback", isDirectory: true)
        let groupStore = AppGroupIndexStore(containerURL: groupDir)
        let cachedEntry = CompactIndexEntry(trigger: "ty", replacement: "Thank you!", boundary: .delimiter)
        try groupStore.writeEntries([cachedEntry])

        let model = AppleVaultViewModel(
            keychain: InMemoryKeychainBacking(),
            appGroupStore: groupStore,
            markdownStore: MarkdownSnippetStore(folderURL: missingFolder)
        )
        XCTAssertEqual(model.entries.map(\.trigger), ["ty"])
        XCTAssertTrue(model.statusMessage.contains("Could not read"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingFolder.path))
    }

    func testMacAppStoreEntitlementsContainOnlyMinimalRequiredKeys() throws {
        let appleDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TextExpanderAppleCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apps/apple
        let entitlementsURL = appleDir.appendingPathComponent("SnipVane-AppStore.entitlements")
        let data = try Data(contentsOf: entitlementsURL)
        let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
        let dict = try XCTUnwrap(raw as? [String: Any])

        let expectedKeys: Set<String> = [
            "com.apple.security.app-sandbox",
            "com.apple.security.files.user-selected.read-write",
            "com.apple.security.files.bookmarks.app-scope",
        ]
        XCTAssertEqual(
            Set(dict.keys),
            expectedKeys,
            "SnipVane-AppStore.entitlements must contain only the 3 minimal App Sandbox keys (no unused entitlements)"
        )
        for key in expectedKeys {
            XCTAssertEqual(dict[key] as? Bool, true, "Expected \(key) to be true")
        }
    }
}

private final class InMemoryKeychainBacking: KeychainBacking, @unchecked Sendable {
    private var storage: [String: Data] = [:]

    func setData(_ data: Data, forKey key: String) throws {
        storage[key] = data
    }

    func getData(forKey key: String) throws -> Data? {
        storage[key]
    }

    func delete(forKey key: String) throws {
        storage.removeValue(forKey: key)
    }

    func wipeAll() throws {
        storage.removeAll()
    }
}
