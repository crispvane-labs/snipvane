#if os(macOS) && !MAC_APP_STORE
import AppKit
import Carbon.HIToolbox
import XCTest
@testable import SnipVaneMacApp
@testable import TextExpanderAppleCore

/// A text field that handles key events the way an app does. Events are handed over in memory and never posted.
@MainActor
final class SimulatedApp {
    private var text: [Character] = []
    private var caret = 0
    private var anchor = 0
    private var unhandled: [CGEvent] = []

    /// How many key presses the app is behind what was typed.
    var lag = 0 {
        didSet { catchUp() }
    }
    /// Chat apps send the message on Return and insert a line break on Shift-Return.
    var sendsOnReturn = false
    private(set) var sentMessages: [String] = []
    /// In a form, Tab moves to the next field and selects its text.
    var nextFields: [String] = []
    private(set) var previousFields: [String] = []
    /// Many Mac apps turn two hyphens into a dash while you type.
    var usesSmartDashes = false

    /// The text with the caret as `‸`, or with the selected part in brackets.
    var rendered: String {
        let before = String(text[..<min(caret, anchor)])
        let after = String(text[max(caret, anchor)...])
        let selected = String(text[min(caret, anchor)..<max(caret, anchor)])
        return before + (selected.isEmpty ? "‸" : "[\(selected)]") + after
    }

    /// macOS counts text in UTF-16 units, and the expander asks for 64 of them.
    var textBeforeCaret: String {
        String(decoding: String(text[..<min(caret, anchor)]).utf16.suffix(64), as: UTF16.self)
    }

    func setText(_ newText: String, caretOffset: Int? = nil) {
        text = Array(newText)
        caret = caretOffset ?? text.count
        anchor = caret
    }

    func receive(_ event: CGEvent) {
        guard event.type == .keyDown else { return }
        unhandled.append(event)
        catchUp()
    }

    private func catchUp() {
        while unhandled.count > lag {
            handle(unhandled.removeFirst())
        }
    }

    private func handle(_ event: CGEvent) {
        let shift = event.flags.contains(.maskShift)
        switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
        case kVK_Delete:
            if caret == anchor, caret > 0 {
                anchor = caret - 1
                if event.flags.contains(.maskAlternate) {
                    while anchor > 0, !text[anchor - 1].isWhitespace { anchor -= 1 }
                }
            }
            insert("")
        case kVK_ForwardDelete:
            if caret == anchor { anchor = min(text.count, caret + 1) }
            insert("")
        case kVK_LeftArrow:
            caret = max(0, caret - 1)
            if !shift { anchor = caret }
        case kVK_RightArrow:
            caret = min(text.count, caret + 1)
            if !shift { anchor = caret }
        case kVK_Return where sendsOnReturn && !shift:
            sentMessages.append(String(text))
            setText("")
        case kVK_Return, kVK_ANSI_KeypadEnter:
            insert("\n")
        case kVK_Tab where !nextFields.isEmpty:
            previousFields.append(String(text))
            setText(nextFields.removeFirst())
            anchor = 0
        case kVK_Tab:
            insert("\t")
        case kVK_F5:
            break
        default:
            // Each event is decoded on its own, as a terminal does.
            insert(event.typedText)
            if usesSmartDashes, text[..<caret].suffix(2) == ["-", "-"] {
                anchor = caret - 2
                insert("—")
            }
        }
    }

    private func insert(_ newText: String) {
        let start = min(caret, anchor)
        text.replaceSubrange(start..<max(caret, anchor), with: newText)
        text = Array(String(text))
        caret = min(text.count, start + newText.count)
        anchor = caret
    }
}

extension CGEvent {
    var typedText: String {
        var length = 0
        var units = [UniChar](repeating: 0, count: 64)
        keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        return String(decoding: units.prefix(length), as: UTF16.self)
    }
}

/// Types into a `SimulatedApp` through the expander, as the event tap would.
@MainActor
final class SimulatedTyping {
    let app = SimulatedApp()
    let engine: CompactKeyboardEngine
    private(set) var expander: GlobalMacExpander!
    private(set) var permissionRequests = 0
    private(set) var openedURLs: [String] = []

    /// Some apps do not tell macOS what their text fields contain.
    var exposesText = true
    /// Some apps always report the same text, whatever is typed.
    var constantReportedText: String?
    /// How long the app takes to answer when asked for its text. The key press waits for the answer.
    var answerDelay: TimeInterval = 0
    private(set) var timeSpentWaiting: TimeInterval = 0
    var isSecureInputEnabled = false
    var clipboardText: String?
    private(set) var clipboardReads = 0
    /// Seconds between two key presses.
    var keyInterval: TimeInterval = 0.05
    private var clock: TimeInterval = 1_000
    /// Work the expander asked to run later. Set `runsScheduledWork` to `false` to keep it waiting.
    private var scheduled: [@MainActor () -> Void] = []
    var runsScheduledWork = true {
        didSet { runScheduledWork() }
    }
    private var heldModifiers: CGEventFlags = []

    init(_ entries: [CompactIndexEntry]) {
        engine = CompactKeyboardEngine(entries: entries)
        expander = GlobalMacExpander(engine: engine, system: .init(
            isAccessibilityTrusted: { false }, // so that no real event tap is ever created
            requestAccessibility: { [unowned self] in permissionRequests += 1 },
            openURL: { [unowned self] in openedURLs.append($0.absoluteString) },
            isSecureInputEnabled: { [unowned self] in isSecureInputEnabled },
            isOwnAppActive: { false },
            textBeforeCaret: { [unowned self] in
                clock += answerDelay
                timeSpentWaiting += answerDelay
                return exposesText ? constantReportedText ?? app.textBeforeCaret : nil
            },
            clipboardText: { [unowned self] in
                clipboardReads += 1
                return clipboardText
            },
            makeKeyEvent: { [unowned self] keyCode, isDown in
                // New events carry the modifier keys that are physically held down.
                keyEvent(Int(keyCode), isDown: isDown, holding: heldModifiers)
            },
            post: { [unowned self] in app.receive($0) },
            schedule: { [unowned self] in scheduled.append($0) },
            now: { [unowned self] in clock }
        ))
    }

    func type(_ text: String) {
        for character in text {
            press(0, text: String(character))
        }
    }

    func press(_ keyCode: Int, text: String? = nil, holding modifiers: CGEventFlags = []) {
        clock += keyInterval
        let event = keyEvent(keyCode, holding: modifiers)
        if let text {
            let units = Array(text.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        heldModifiers = modifiers
        if expander.handleTapEvent(type: .keyDown, event: event) != nil {
            app.receive(event)
        }
        runScheduledWork()
        heldModifiers = []
    }

    /// The real keyboard may be in use during a test, so modifier keys held on it are taken out first.
    private func keyEvent(_ keyCode: Int, isDown: Bool = true, holding modifiers: CGEventFlags) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: isDown)!
        event.flags.subtract([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        event.flags.formUnion(modifiers)
        return event
    }

    func wait(_ seconds: TimeInterval) {
        clock += seconds
    }

    func click() {
        clock += keyInterval
        let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: .zero,
            mouseButton: .left
        )!
        _ = expander.handleTapEvent(type: .leftMouseDown, event: event)
        runScheduledWork()
    }

    private func runScheduledWork() {
        while runsScheduledWork, !scheduled.isEmpty {
            scheduled.removeFirst()()
        }
    }
}
#endif
