#if os(macOS) && !MAC_APP_STORE
import AppKit
import Carbon.HIToolbox
import XCTest
@testable import SnipVaneMacApp
@testable import TextExpanderAppleCore

@MainActor
final class GlobalMacExpanderTests: XCTestCase {
    private let hello = CompactIndexEntry(trigger: ";hi", replacement: "Hello", boundary: .immediate)
    private let note = CompactIndexEntry(trigger: ";note", replacement: "Item: $| tail", boundary: .wordBoundary)
    private let signature = CompactIndexEntry(trigger: ";sig", replacement: "Regards", boundary: .wordBoundary)

    // MARK: - Basics

    func testTheTriggerIsReplacedInTheApp() {
        let typing = SimulatedTyping([hello, signature])
        typing.type("Say ;hi, ;sig bye")
        XCTAssertEqual(typing.app.rendered, "Say Hello, Regards bye‸")
    }

    func testEnablingAsksForPermissionAndOpensTheSettings() {
        // macOS lists an app under Accessibility only after it has asked.
        let typing = SimulatedTyping([])
        XCTAssertEqual(typing.permissionRequests, 0, "launching must not bring up a system dialog")
        typing.expander.openAccessibilitySettings()
        XCTAssertEqual(typing.permissionRequests, 1)
        XCTAssertEqual(
            typing.openedURLs,
            ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]
        )
    }

    func testNothingExpandsWhileAPasswordFieldIsActive() {
        let typing = SimulatedTyping([hello])
        typing.isSecureInputEnabled = true
        typing.type(";hi")
        XCTAssertEqual(typing.app.rendered, ";hi‸")
    }

    func testTheExpandersOwnKeysAreNotProcessedAgain() throws {
        let typing = SimulatedTyping([hello])
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        event.setIntegerValueField(.eventSourceUserData, value: 0x534E_4950)
        for character in ";hi" {
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array(String(character).utf16))
            XCTAssertNotNil(typing.expander.handleTapEvent(type: .keyDown, event: event))
        }
        XCTAssertEqual(typing.app.rendered, "‸")
    }

    func testEmojiAreNeverSplitAcrossTwoEvents() {
        for padding in 0..<4 {
            let text = String(repeating: "a", count: padding) + String(repeating: "👍🏽", count: 12) + "👨‍👩‍👧‍👦👨‍👩‍👧‍👦"
            let typing = SimulatedTyping([CompactIndexEntry(trigger: ";e", replacement: text, boundary: .immediate)])
            typing.type(";e")
            XCTAssertEqual(typing.app.rendered, text + "‸")
        }
    }

    // MARK: - Modifier keys

    func testAHeldShiftKeyDoesNotTurnCaretPlacementIntoASelection() {
        // "!" is typed with Shift, which is still down while the replacement is typed.
        let typing = SimulatedTyping([note])
        typing.type(";note")
        typing.press(0, text: "!", holding: .maskShift)
        XCTAssertEqual(typing.app.rendered, "Item: ‸ tail!")
    }

    func testShiftReturnStaysShiftReturn() {
        // In chat apps a plain Return would send the message.
        let typing = SimulatedTyping([signature])
        typing.app.sendsOnReturn = true
        typing.type("Hi ;sig")
        typing.press(kVK_Return, holding: .maskShift)
        XCTAssertEqual(typing.app.sentMessages, [])
        XCTAssertEqual(typing.app.rendered, "Hi Regards\n‸")
    }

    func testReturnStillSendsTheMessageAfterTheReplacement() {
        let typing = SimulatedTyping([signature])
        typing.app.sendsOnReturn = true
        typing.type("Hi ;sig")
        typing.press(kVK_Return)
        XCTAssertEqual(typing.app.sentMessages, ["Hi Regards"])
    }

    func testCharactersTypedWithOptionCanBePartOfATrigger() {
        // German, French and many other keyboards need Option for "@", "{", "|" or "~".
        for exposesText in [true, false] {
            let typing = SimulatedTyping([CompactIndexEntry(trigger: "@me", replacement: "Mia Example", boundary: .immediate)])
            typing.exposesText = exposesText
            typing.press(kVK_ANSI_L, text: "@", holding: .maskAlternate)
            typing.type("me")
            XCTAssertEqual(typing.app.rendered, "Mia Example‸", "app reports its text: \(exposesText)")
        }
    }

    func testOptionDeleteForgetsWhatWasTyped() {
        let typing = SimulatedTyping([hello])
        typing.exposesText = false
        typing.type("x ;h")
        typing.press(kVK_Delete, holding: .maskAlternate)
        typing.type("i")
        XCTAssertEqual(typing.app.rendered, "x i‸")
    }

    // MARK: - Context

    func testTriggersWorkRightAfterLeavingAPasswordField() {
        let typing = SimulatedTyping([hello])
        typing.isSecureInputEnabled = true
        typing.expander.refreshSystemStatus()
        typing.isSecureInputEnabled = false
        typing.type(";hi")
        XCTAssertEqual(typing.app.rendered, "Hello‸")
    }

    func testWhatWasTypedBeforeTheTapWasDisabledIsForgotten() throws {
        let typing = SimulatedTyping([hello])
        typing.exposesText = false
        typing.type(";h")
        // macOS switches a slow tap off. Keys typed meanwhile go straight to the app.
        let missed = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        missed.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array("o".utf16))
        typing.app.receive(missed)
        _ = typing.expander.handleTapEvent(type: .tapDisabledByTimeout, event: missed)
        typing.type("i")
        XCTAssertEqual(typing.app.rendered, ";hoi‸")
    }

    func testForwardDeleteDoesNotInterruptATrigger() {
        let typing = SimulatedTyping([hello])
        typing.exposesText = false
        typing.type(";h")
        typing.press(kVK_ForwardDelete, text: "\u{7F}")
        typing.type("i")
        XCTAssertEqual(typing.app.rendered, "Hello‸")
    }

    func testAnEventWithSeveralCharactersIsNotMistakenForItsFirst() {
        let typing = SimulatedTyping([CompactIndexEntry(trigger: "ac", replacement: "WRONG", boundary: .immediate)])
        typing.exposesText = false
        typing.press(0, text: "ab")
        typing.type("c")
        XCTAssertEqual(typing.app.rendered, "abc‸")
    }

    // MARK: - Apps that are slower than the typist

    func testFastTypingInASlowAppStillExpands() {
        for lag in 1...4 {
            let typing = SimulatedTyping([signature])
            typing.app.lag = lag
            typing.type("Hi ;sig ok")
            typing.app.lag = 0
            XCTAssertEqual(typing.app.rendered, "Hi Regards ok‸", "\(lag) keys behind")
        }
    }

    func testASlowAppDoesNotExpandTwice() {
        for lag in 1...12 {
            let typing = SimulatedTyping([CompactIndexEntry(trigger: "jj", replacement: "Alex", boundary: .immediate)])
            typing.app.lag = lag
            typing.type("a jjj b")
            typing.app.lag = 0
            XCTAssertEqual(typing.app.rendered, "a Alexj b‸", "\(lag) keys behind")
        }
    }

    func testCorrectingATypoInASlowAppStillExpands() {
        for lag in 1...4 {
            let typing = SimulatedTyping([signature])
            typing.app.lag = lag
            typing.type("Hi ;sg")
            typing.press(kVK_Delete)
            typing.type("ig ok")
            typing.app.lag = 0
            XCTAssertEqual(typing.app.rendered, "Hi Regards ok‸", "\(lag) keys behind")
        }
    }

    func testAnAppThatNeverReportsWhatWasTypedStillExpands() {
        let typing = SimulatedTyping([signature])
        typing.constantReportedText = ""
        typing.type("This sentence takes more than a second to type ;sig ok")
        XCTAssertEqual(typing.app.rendered, "This sentence takes more than a second to type Regards ok‸")
    }

    func testDelimiterDoesNotExpandHelloJJInAppWithConstantEmptyAXTextOrAfterMouseClick() {
        let delim = CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .delimiter)

        // 1. App that constantly reports "" via AX (Chromium/Electron contenteditable): "hellojj" must not expand.
        let webTyping = SimulatedTyping([delim])
        webTyping.constantReportedText = ""
        webTyping.type("hellojj")
        XCTAssertEqual(webTyping.app.rendered, "hellojj‸")
        webTyping.type(" jj")
        XCTAssertEqual(webTyping.app.rendered, "hellojj Alex Citizen‸")
        // Waiting > 1s after expansion and typing "jj" without whitespace must not re-fire mid-word.
        webTyping.wait(2)
        webTyping.type("jj")
        XCTAssertEqual(webTyping.app.rendered, "hellojj Alex Citizenjj‸")

        // 2. AX-opaque app where user clicks at the end of existing "hello" and types "jj": must not expand mid-word.
        let opaqueTyping = SimulatedTyping([delim])
        opaqueTyping.exposesText = false
        opaqueTyping.type("hello")
        opaqueTyping.click()
        opaqueTyping.type("jj")
        XCTAssertEqual(opaqueTyping.app.rendered, "hellojj‸")
        opaqueTyping.type(" jj")
        XCTAssertEqual(opaqueTyping.app.rendered, "hellojj Alex Citizen‸")

        // 3. Native AX app: clearing back to empty field within 1s still allows start-of-field Delimiter.
        let nativeTyping = SimulatedTyping([delim])
        nativeTyping.type("hi")
        nativeTyping.press(kVK_Delete)
        nativeTyping.press(kVK_Delete)
        nativeTyping.type("jj")
        XCTAssertEqual(nativeTyping.app.rendered, "Alex Citizen‸")

        // 4. Chromium/Electron partial leaf-node AX ("j" or "" mid-word) must NOT truncate "helloj" for Delimiter or Word Boundary.
        for boundary in [AppleTriggerBoundary.delimiter, AppleTriggerBoundary.wordBoundary] {
            let entry = CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: boundary)
            let leafTyping = SimulatedTyping([entry])
            leafTyping.type("hello")
            leafTyping.constantReportedText = ""
            leafTyping.type("j")
            leafTyping.constantReportedText = "j"
            leafTyping.type("j")
            if boundary == .wordBoundary {
                leafTyping.type(" ")
                XCTAssertEqual(leafTyping.app.rendered, "hellojj ‸")
            } else {
                XCTAssertEqual(leafTyping.app.rendered, "hellojj‸")
            }
        }

        // 5. Clicking at the end of "hello" in an AX-opaque app must NOT allow Word Boundary "jj " to expand mid-word.
        let wbOpaque = SimulatedTyping([CompactIndexEntry(trigger: "jj", replacement: "Alex Citizen", boundary: .wordBoundary)])
        wbOpaque.exposesText = false
        wbOpaque.type("hello")
        wbOpaque.click()
        wbOpaque.type("jj ")
        XCTAssertEqual(wbOpaque.app.rendered, "hellojj ‸")
        wbOpaque.type("jj ")
        XCTAssertEqual(wbOpaque.app.rendered, "hellojj Alex Citizen ‸")
    }

    func testAnAppThatAnswersSlowlyIsNotAskedForEveryKey() {
        let typing = SimulatedTyping([signature])
        typing.answerDelay = 0.1
        typing.type("Typing must stay fluent ;sig ok")
        XCTAssertEqual(typing.app.rendered, "Typing must stay fluent Regards ok‸")
        XCTAssertLessThan(typing.timeSpentWaiting, 0.35, "31 keys")
    }

    func testTextTheAppRewroteIsNotMistakenForTheTrigger() {
        // The app turned "--" into one character, so deleting the trigger as typed would remove too much.
        let typing = SimulatedTyping([CompactIndexEntry(trigger: "--sig", replacement: "Regards", boundary: .immediate)])
        typing.app.usesSmartDashes = true
        typing.type("Hi --sig")
        XCTAssertEqual(typing.app.rendered, "Hi —sig‸")
    }

    func testAFunctionKeyStartsAfresh() {
        let typing = SimulatedTyping([hello])
        typing.exposesText = false
        typing.type(";h")
        typing.press(kVK_F5, text: "\u{10}")
        typing.type("i ;hi")
        XCTAssertEqual(typing.app.rendered, ";hi Hello‸")
    }

    func testTextChangedByTheAppIsNoticed() {
        let typing = SimulatedTyping([hello])
        typing.type("x ;h")
        // For example, the app clears the field, or the caret is moved with a device the tap does not see.
        typing.app.setText("")
        typing.wait(2)
        typing.type("i")
        XCTAssertEqual(typing.app.rendered, "i‸")
    }

    func testKeysTypedBeforeTheReplacementKeepTheirOrder() {
        let typing = SimulatedTyping([hello])
        typing.runsScheduledWork = false
        typing.type(";hi there")
        typing.runsScheduledWork = true
        XCTAssertEqual(typing.app.rendered, "Hello there‸")
    }

    // MARK: - Undo

    func testBackspaceUndoesAnExpansion() {
        let typing = SimulatedTyping([signature, note])
        typing.type("a ;sig ")
        typing.press(kVK_Delete)
        XCTAssertEqual(typing.app.rendered, "a ;sig ‸")
    }

    func testBackspaceUndoesAnExpansionThatPlacedTheCaret() {
        let typing = SimulatedTyping([note])
        typing.type("a ;note ")
        XCTAssertEqual(typing.app.rendered, "a Item: ‸ tail ")
        typing.press(kVK_Delete)
        XCTAssertEqual(typing.app.rendered, "a ;note ‸")
    }

    func testBackspaceUndoesInASlowApp() {
        let typing = SimulatedTyping([signature])
        typing.app.lag = 5
        typing.type("a ;sig ")
        typing.press(kVK_Delete)
        typing.app.lag = 0
        XCTAssertEqual(typing.app.rendered, "a ;sig ‸")
    }

    func testBackspaceUndoesInLongTextWithEmoji() {
        let typing = SimulatedTyping([signature])
        typing.type("A long line with one 😀 in it, so that 64 units are not 64 characters ;sig ")
        typing.wait(2)
        typing.press(kVK_Delete)
        XCTAssertEqual(
            typing.app.rendered,
            "A long line with one 😀 in it, so that 64 units are not 64 characters ;sig ‸"
        )
    }

    func testUndoDoesNotSendAMessage() {
        // Shift-Return completed the trigger. Restoring it must not press a plain Return.
        let typing = SimulatedTyping([signature])
        typing.app.sendsOnReturn = true
        typing.type("Hi ;sig")
        typing.press(kVK_Return, holding: .maskShift)
        typing.press(kVK_Delete)
        XCTAssertEqual(typing.app.sentMessages, [])
        XCTAssertEqual(typing.app.rendered, "Hi ;sig\n‸")
    }

    func testBackspaceAfterSendingAMessageSendsNothing() {
        for exposesText in [true, false] {
            let typing = SimulatedTyping([signature])
            typing.exposesText = exposesText
            typing.app.sendsOnReturn = true
            typing.type("Hi ;sig")
            typing.press(kVK_Return)
            typing.press(kVK_Delete)
            XCTAssertEqual(typing.app.sentMessages, ["Hi Regards"], "app reports its text: \(exposesText)")
            XCTAssertEqual(typing.app.rendered, "‸")
        }
    }

    func testBackspaceAfterTabbingToAnotherFieldOnlyAffectsThatField() {
        for exposesText in [true, false] {
            let typing = SimulatedTyping([signature])
            typing.exposesText = exposesText
            typing.app.nextFields = ["Second", "Third"]
            typing.type("Hi ;sig")
            typing.press(kVK_Tab)
            XCTAssertEqual(typing.app.rendered, "[Second]")
            typing.press(kVK_Delete)
            XCTAssertEqual(typing.app.previousFields, ["Hi Regards"], "app reports its text: \(exposesText)")
            XCTAssertEqual(typing.app.rendered, "‸")
        }
    }

    func testForwardDeleteAfterPlacingTheCaretEndsTheChanceToUndo() {
        let typing = SimulatedTyping([note])
        typing.app.setText("a \nNext line", caretOffset: 2)
        typing.type(";note ")
        XCTAssertEqual(typing.app.rendered, "a Item: ‸ tail \nNext line")
        typing.press(kVK_ForwardDelete, text: "\u{7F}")
        typing.press(kVK_Delete)
        XCTAssertEqual(typing.app.rendered, "a Item:‸tail \nNext line")
    }

    func testBackspaceDeletesOneCharacterOnceTheCaretIsSomewhereElse() {
        let typing = SimulatedTyping([signature])
        typing.app.setText("Important text\n")
        typing.type(";sig ")
        XCTAssertEqual(typing.app.rendered, "Important text\nRegards ‸")
        typing.app.setText("Important text\nRegards ", caretOffset: 14)
        typing.wait(2)
        typing.press(kVK_Delete)
        XCTAssertEqual(typing.app.rendered, "Important tex‸\nRegards ")
    }

    // MARK: - Privacy and feedback

    func testTheClipboardIsOnlyReadForSnippetsThatUseIt() {
        let quote = CompactIndexEntry(trigger: ";q", replacement: "> {{clipboard}}", boundary: .immediate)
        let typing = SimulatedTyping([hello, quote])
        typing.clipboardText = "copied"
        typing.type("ordinary typing ;hi ")
        XCTAssertEqual(typing.clipboardReads, 0)
        typing.type(";q")
        XCTAssertEqual(typing.clipboardReads, 1)
        XCTAssertEqual(typing.app.rendered, "ordinary typing Hello > copied‸")
    }

    func testASnippetThatContainsItselfIsReported() {
        let typing = SimulatedTyping([CompactIndexEntry(trigger: ";a", replacement: "{{snippet:;a}}", boundary: .immediate)])
        typing.type(";a")
        XCTAssertEqual(typing.app.rendered, ";a‸")
        XCTAssertTrue(typing.expander.lastExpansionNotice.contains(";a"), typing.expander.lastExpansionNotice)
    }
}
#endif
