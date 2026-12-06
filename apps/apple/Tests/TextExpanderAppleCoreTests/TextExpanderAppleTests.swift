import CryptoKit
import Foundation
import XCTest
@testable import TextExpanderAppleCore
@testable import TextExpanderAppleUI

final class TextExpanderAppleTests: XCTestCase {

    func testCompactIndexWireCompatibilityWithRustTXPX() throws {
        let id1 = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
        let id2 = UUID(uuidString: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")!
        let entries = [
            CompactIndexEntry(
                id: id1,
                trigger: ";sig",
                replacement: "Best regards,\nTeam",
                boundary: .wordBoundary,
                caseMode: .exact,
                appExclusions: ["com.1password.1password"]
            ),
            CompactIndexEntry(
                id: id2,
                trigger: ";hi",
                replacement: "Hello!",
                boundary: .immediate,
                caseMode: .propagateCase,
                appExclusions: []
            ),
        ]

        let encoded = CompactIndexCodec.encode(entries)
        XCTAssertEqual(Array(encoded.prefix(4)), [0x54, 0x58, 0x50, 0x58])
        XCTAssertEqual(Array(encoded[4..<6]), [0x01, 0x00])
        XCTAssertEqual(Array(encoded[6..<10]), [0x02, 0x00, 0x00, 0x00])

        let decoded = try CompactIndexCodec.decode(encoded)
        XCTAssertEqual(decoded, entries)

        XCTAssertThrowsError(try CompactIndexCodec.decode(Data([0x54, 0x58, 0x50]))) { err in
            XCTAssertEqual(err as? CompactIndexError, .truncatedHeader)
        }
        var badMagic = encoded
        badMagic[0] = 0x00
        XCTAssertThrowsError(try CompactIndexCodec.decode(badMagic)) { err in
            XCTAssertEqual(err as? CompactIndexError, .invalidMagic)
        }
        var badVersion = encoded
        badVersion[4] = 0x09
        XCTAssertThrowsError(try CompactIndexCodec.decode(badVersion)) { err in
            XCTAssertEqual(err as? CompactIndexError, .unsupportedVersion(9))
        }
    }

    func testCompactKeyboardEngineMacrosCycleCaseCursorUndoAndMemoryWarning() throws {
        let entries = [
            CompactIndexEntry(
                trigger: ";greet",
                replacement: "hello {{snippet:;who}}",
                boundary: .wordBoundary,
                caseMode: .propagateCase
            ),
            CompactIndexEntry(
                trigger: ";who",
                replacement: "world {{date}} {{time}}",
                boundary: .immediate,
                caseMode: .exact
            ),
            CompactIndexEntry(
                trigger: ";note",
                replacement: "Item ({{clipboard}}): $| tail",
                boundary: .wordBoundary,
                caseMode: .exact
            ),
            CompactIndexEntry(
                trigger: ";locked",
                replacement: "hidden",
                boundary: .immediate,
                caseMode: .exact,
                appExclusions: ["com.bank.app"]
            ),
            CompactIndexEntry(
                trigger: ";loopa",
                replacement: "{{snippet:;loopb}}",
                boundary: .immediate,
                caseMode: .exact
            ),
            CompactIndexEntry(
                trigger: ";loopb",
                replacement: "{{snippet:;loopa}}",
                boundary: .immediate,
                caseMode: .exact
            ),
        ]

        let engine = CompactKeyboardEngine(entries: entries)
        let ctx = AppleMacroContext(dateString: "2026-12-04", timeString: "13:10", clipboardText: "Agenda")

        // App exclusion suppresses matching.
        engine.setActiveApp("com.bank.app")
        XCTAssertNil(try engine.expandByTrigger(";locked", context: ctx))
        engine.setActiveApp("com.apple.Notes")
        XCTAssertEqual(try engine.expandByTrigger(";locked", context: ctx)?.text, "hidden")

        // PropagateCase + nested snippet macro + single-step Backspace undo.
        for ch in ";Greet" {
            XCTAssertNil(try engine.processCharacter(ch, context: ctx))
        }
        let greetHit = try engine.processCharacter(" ", context: ctx)
        XCTAssertNotNil(greetHit)
        XCTAssertEqual(greetHit?.insertText, "Hello world 2026-12-04 13:10 ")
        XCTAssertEqual(greetHit?.deleteCharacters, 7)

        let undo = engine.processBackspace()
        XCTAssertEqual(undo?.restoreText, ";Greet ")
        XCTAssertEqual(undo?.deleteCharacters, 28)

        // `$|` cursor placement + clipboard macro.
        for ch in ";note" {
            _ = try engine.processCharacter(ch, context: ctx)
        }
        let noteHit = try engine.processCharacter(" ", context: ctx)
        XCTAssertEqual(noteHit?.insertText, "Item (Agenda):  tail ")
        XCTAssertEqual(noteHit?.cursorBackCharacters, 5)

        // Secure password fields zero buffered keystrokes and block expansion.
        engine.setSecureField(true)
        for ch in ";who" {
            XCTAssertNil(try engine.processCharacter(ch, context: ctx))
        }
        engine.setSecureField(false)
        XCTAssertNil(try engine.processCharacter(" ", context: ctx))

        // Memory warning clears transient buffer while keeping loaded read-only entries intact.
        engine.handleMemoryWarning()
        XCTAssertEqual(try engine.expandByTrigger(";who", context: ctx)?.text, "world 2026-12-04 13:10")

        // Recursion cycle protection stops circular snippet references.
        XCTAssertThrowsError(try engine.expandByTrigger(";loopa", context: ctx)) { err in
            XCTAssertEqual(
                err as? CompactEngineError,
                .macroRecursionLimit(trigger: ";loopb", maxDepth: CompactKeyboardEngine.maxMacroDepth)
            )
        }
    }

    func testAppleAuthCoordinatorPkceScopesCsrfJwtAndAccountWipe() throws {
        let pkce = try AppleAuthCoordinator.generatePkcePair()
        let expectedDigest = Data(SHA256.hash(data: Data(pkce.codeVerifier.utf8)))
        XCTAssertEqual(AppleAuthCoordinator.base64UrlEncode(expectedDigest), pkce.codeChallenge)

        let url = try AppleAuthCoordinator.buildAuthorizationURL(
            clientID: "apple-client.apps.googleusercontent.com",
            redirectURI: "com.crispvane.snipvane://callback",
            pkce: pkce
        )
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["scope"], "\(AppleAuthCoordinator.openIdScope) \(AppleAuthCoordinator.driveAppDataScope)")

        let restrictedDriveScope = "https://www.googleapis.com/auth/" + "drive"
        XCTAssertThrowsError(
            try AppleAuthCoordinator.validateRequestedScopes(["openid", restrictedDriveScope])
        )
        XCTAssertThrowsError(
            try AppleAuthCoordinator.validateRedirectURI("https://evil.example/cb")
        )
        XCTAssertNoThrow(
            try AppleAuthCoordinator.validateRedirectURI("http://127.0.0.1:54321/callback")
        )

        let code = try AppleAuthCoordinator.parseCallbackAndVerifyCSRF(
            callbackURL: URL(string: "com.crispvane.snipvane://callback?code=ok77&state=\(pkce.state)")!,
            expectedState: pkce.state
        )
        XCTAssertEqual(code, "ok77")

        XCTAssertThrowsError(
            try AppleAuthCoordinator.parseCallbackAndVerifyCSRF(
                callbackURL: URL(string: "com.crispvane.snipvane://callback?code=ok77&state=bad")!,
                expectedState: pkce.state
            )
        ) { err in
            XCTAssertEqual(err as? AppleAuthError, .csrfStateMismatch)
        }

        let form = try AppleAuthCoordinator.buildTokenExchangeForm(
            clientID: "apple-client",
            redirectURI: "com.crispvane.snipvane://callback",
            code: code,
            codeVerifier: pkce.codeVerifier
        )
        XCTAssertEqual(form["code_verifier"], pkce.codeVerifier)
        XCTAssertNil(form["client_secret"])

        let jwtPayload = AppleAuthCoordinator.base64UrlEncode(Data("{\"sub\":\"apple-sub-9\"}".utf8))
        let sub = try AppleAuthCoordinator.extractSubjectFromIdToken("hdr.\(jwtPayload).sig")
        XCTAssertEqual(sub, "apple-sub-9")

        // App Group TXPX write + Keychain secret + 5.1.1(v) full wipe verification.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("txp-apple-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppGroupIndexStore(containerURL: tempDir)
        let keychain = InMemoryKeychainBacking()
        try keychain.setData(Data("secret-token".utf8), forKey: "oauth_refresh")
        try store.writeEntries([CompactIndexEntry(trigger: ";a", replacement: "Alpha")])
        XCTAssertEqual(try store.loadEntries()?.count, 1)

        try AppleAuthCoordinator.performAccountDeletionWipe(keychain: keychain, appGroupStore: store)
        XCTAssertNil(try keychain.getData(forKey: "oauth_refresh"))
        XCTAssertNil(try store.loadEntries())
    }

    @MainActor
    func testVaultViewModelLocalFirstAndAppGroupSync() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("txp-vm-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppGroupIndexStore(containerURL: tempDir)
        let keychain = InMemoryKeychainBacking()
        let vm = AppleVaultViewModel(keychain: keychain, appGroupStore: store)

        vm.triggerDraft = ";test"
        vm.replacementDraft = "Tested cleanly"
        vm.saveDraftSnippet()
        XCTAssertTrue(vm.entries.contains { $0.trigger == ";test" })
        XCTAssertEqual(try store.loadEntries()?.contains { $0.trigger == ";test" }, true)

        vm.deleteAccountAndSyncedData()
        XCTAssertTrue(vm.entries.isEmpty)
        XCTAssertNil(try store.loadEntries())
    }

    @MainActor
    func testMarkdownSnippetStoreIndividualFilesAutoReloadAndFolderSwitch() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("txp-md-test-\(UUID().uuidString)")
        let firstFolder = rootDir.appendingPathComponent("SnipVane", isDirectory: true)
        let secondFolder = rootDir.appendingPathComponent("CustomSnippets", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let appGroupDir = rootDir.appendingPathComponent("group", isDirectory: true)
        let mdStore = MarkdownSnippetStore(folderURL: firstFolder)
        let vm = AppleVaultViewModel(
            keychain: InMemoryKeychainBacking(),
            appGroupStore: AppGroupIndexStore(containerURL: appGroupDir),
            markdownStore: mdStore
        )

        // 1. Folder auto-created with individual starter .md files
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstFolder.path))
        let initialFiles = try FileManager.default.contentsOfDirectory(at: firstFolder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        XCTAssertEqual(initialFiles.count, 2)

        // 2. Saving a snippet creates its own .md file
        vm.triggerDraft = ";hello"
        vm.replacementDraft = "Hello from Markdown!"
        vm.saveDraftSnippet()
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstFolder.appendingPathComponent(";hello.md").path))

        // 3. Adding a brand-new plain .md file directly on disk auto-reloads into the app & engine
        let droppedURL = firstFolder.appendingPathComponent(";dropped.md")
        try "Auto-detected plain markdown snippet\n".write(to: droppedURL, atomically: true, encoding: .utf8)
        vm.reloadFromMarkdownFolder()
        XCTAssertTrue(vm.entries.contains { $0.trigger == ";dropped" && $0.replacement == "Auto-detected plain markdown snippet" })

        let expanded = try vm.engine.expandByTrigger(";dropped", context: .current())
        XCTAssertEqual(expanded?.text, "Auto-detected plain markdown snippet")

        // 4. Switching folder loads .md files from the newly chosen folder
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        try "---\ntrigger: ;custom\n---\nFrom custom folder\n".write(
            to: secondFolder.appendingPathComponent("custom.md"),
            atomically: true,
            encoding: .utf8
        )
        vm.changeSnippetsFolder(to: secondFolder, persistIn: nil)
        XCTAssertEqual(vm.snippetsFolderPath, secondFolder.path)
        XCTAssertEqual(vm.entries.count, 1)
        XCTAssertEqual(vm.entries.first?.trigger, ";custom")
        XCTAssertEqual(vm.entries.first?.replacement, "From custom folder")

        // 5. Inline editing updates the existing .md file and renames the file cleanly when trigger changes
        let existing = try XCTUnwrap(vm.entries.first)
        vm.beginEditing(existing)
        vm.triggerDraft = ";renamed"
        vm.replacementDraft = "Updated inline phrase"
        vm.boundaryDraft = .immediate
        vm.caseModeDraft = .caseInsensitive
        vm.saveDraftSnippet()
        XCTAssertEqual(vm.entries.count, 1)
        XCTAssertEqual(vm.entries.first?.trigger, ";renamed")
        XCTAssertEqual(vm.entries.first?.replacement, "Updated inline phrase")
        XCTAssertEqual(vm.entries.first?.boundary, .immediate)
        XCTAssertEqual(vm.entries.first?.caseMode, .caseInsensitive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondFolder.appendingPathComponent("custom.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondFolder.appendingPathComponent(";renamed.md").path))
        XCTAssertEqual(vm.markdownFileURL(for: existing.id)?.lastPathComponent, ";renamed.md")
    }
}
