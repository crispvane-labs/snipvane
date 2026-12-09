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
        // Everything right of the caret: " tail" plus the re-typed space.
        XCTAssertEqual(noteHit?.cursorBackCharacters, 6)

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

    @MainActor
    func testPreInsertionEventTapAndTestPadAllBoundariesUndoAndTrailingNewlineRoundTrip() throws {
        let ctx = AppleMacroContext(dateString: "2026-12-09", timeString: "10:15", clipboardText: nil)

        // Simulates macOS CGEventTap & NSTextView pre-insertion interception (swallowing matching keydown).
        func simulateTyping(_ sequence: String, into engine: CompactKeyboardEngine) throws -> String {
            var doc = ""
            for ch in sequence {
                if ch == "\u{0008}" { // Backspace
                    if let undo = engine.processBackspace() {
                        doc = String(doc.dropLast(min(undo.fullInsertedCount, doc.count))) + undo.restoreText
                    } else if !doc.isEmpty {
                        doc.removeLast()
                    }
                    continue
                }
                if let action = try engine.processCharacter(ch, context: ctx) {
                    let priorDelete = max(0, action.deleteCharacters - 1)
                    doc = String(doc.dropLast(min(priorDelete, doc.count))) + action.insertText
                } else {
                    doc.append((ch == "\r") ? "\n" : ch)
                }
            }
            return doc
        }

        // 1. Word Boundary: "jj " expands to "Alex Citizen " (single space, never double space) + Backspace undo
        let wbEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .wordBoundary)
        ])
        XCTAssertEqual(try simulateTyping("jj ", into: wbEngine), "Alex Citizen ")
        wbEngine.resetContext()
        XCTAssertEqual(try simulateTyping("jj \u{0008}", into: wbEngine), "jj ")

        // Word Boundary with macOS Return ('\r') normalizes cleanly to single '\n'
        wbEngine.resetContext()
        XCTAssertEqual(try simulateTyping("jj\r", into: wbEngine), "Alex Citizen\n")

        // 2. Immediate: "jj" expands to "Alex Citizen" (zero trailing 'j') + Backspace undo
        let immEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .immediate)
        ])
        XCTAssertEqual(try simulateTyping("jj", into: immEngine), "Alex Citizen")
        immEngine.resetContext()
        XCTAssertEqual(try simulateTyping("prefix-jj", into: immEngine), "prefix-Alex Citizen")
        immEngine.resetContext()
        XCTAssertEqual(try simulateTyping("jj\u{0008}", into: immEngine), "jj")

        // 3. Delimiter: "jj" expands ONLY at start of text or after space/newline (never mid-word,
        // never back-to-back after an expansion without space, never after non-whitespace punctuation,
        // and never after clicking/moving caret mid-word).
        let delimEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .delimiter)
        ])
        XCTAssertEqual(try simulateTyping("jj", into: delimEngine), "Alex Citizen")
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("Hi jj", into: delimEngine), "Hi Alex Citizen")
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("Line1\njj", into: delimEngine), "Line1\nAlex Citizen")
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("ajj", into: delimEngine), "ajj")
        // Back-to-back typing without space after expansion must NOT re-trigger mid-word
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("jjjj", into: delimEngine), "Alex Citizenjj")
        // Followed by space + jj DOES trigger cleanly
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("jj jj", into: delimEngine), "Alex Citizen Alex Citizen")
        // Non-whitespace punctuation (e.g. '.' or '/') is NOT a space or newline, so must NOT trigger Delimiter
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("hello.jj", into: delimEngine), "hello.jj")
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("https://jj", into: delimEngine), "https://jj")
        // Syncing caret context mid-word (e.g. clicking after "hello") blocks Delimiter; after "hello " allows it
        delimEngine.syncContextBeforeCursor("hello")
        XCTAssertNil(try delimEngine.processCharacter("j", context: ctx))
        XCTAssertNil(try delimEngine.processCharacter("j", context: ctx))
        delimEngine.syncContextBeforeCursor("hello ")
        XCTAssertNil(try delimEngine.processCharacter("j", context: ctx))
        XCTAssertEqual(try delimEngine.processCharacter("j", context: ctx)?.insertText, "Alex Citizen")
        // Backspace undo restores "jj"
        delimEngine.resetContext()
        XCTAssertEqual(try simulateTyping("jj\u{0008}", into: delimEngine), "jj")

        // 4. Case-insensitive nested {{snippet:...}} lookup
        let nestedEngine = CompactKeyboardEngine(entries: [
            CompactIndexEntry(trigger: ";team", replacement: "Crispvane Team", boundary: .immediate, caseMode: .caseInsensitive),
            CompactIndexEntry(trigger: ";bye", replacement: "Cheers, {{snippet:;TEAM}}", boundary: .immediate, caseMode: .exact),
        ])
        XCTAssertEqual(try nestedEngine.expandByTrigger(";bye", context: ctx)?.text, "Cheers, Crispvane Team")

        // 5. Lossless Markdown round-trip when replacement intentionally ends with a trailing newline
        let trailingNewlineEntry = CompactIndexEntry(
            trigger: ";sigline",
            replacement: "Best regards,\n",
            boundary: .delimiter,
            caseMode: .exact
        )
        let serialized = MarkdownSnippetStore.serializeMarkdown(trailingNewlineEntry)
        let parsed = try XCTUnwrap(
            MarkdownSnippetStore.parseMarkdown(serialized, fileURL: URL(fileURLWithPath: "/tmp/;sigline.md"))
        )
        XCTAssertEqual(parsed.replacement, "Best regards,\n")
        XCTAssertEqual(parsed.boundary, .delimiter)

        // 6. Duplicate trigger protection: saving a new snippet with an existing trigger updates boundary
        // in-place (preventing an old Immediate .md file from shadowing an updated Delimiter .md file).
        let dupDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("txp-dup-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dupDir) }
        let dupStore = MarkdownSnippetStore(folderURL: dupDir)
        let dupVM = AppleVaultViewModel(
            keychain: InMemoryKeychainBacking(),
            appGroupStore: AppGroupIndexStore(containerURL: dupDir.appendingPathComponent("grp")),
            markdownStore: dupStore
        )
        dupVM.triggerDraft = "jj"
        dupVM.replacementDraft = "Alex Citizen"
        dupVM.boundaryDraft = .immediate
        dupVM.saveDraftSnippet()

        // Re-saving "jj" via New Snippet form (without clicking Edit) switches boundary to .delimiter cleanly
        dupVM.triggerDraft = "jj"
        dupVM.replacementDraft = "Alex Citizen"
        dupVM.boundaryDraft = .delimiter
        dupVM.saveDraftSnippet()

        let jjEntries = dupVM.entries.filter { $0.trigger == "jj" }
        XCTAssertEqual(jjEntries.count, 1)
        XCTAssertEqual(jjEntries.first?.boundary, .delimiter)
    }
}
