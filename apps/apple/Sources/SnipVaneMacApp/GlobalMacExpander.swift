#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import TextExpanderAppleCore
import TextExpanderAppleUI

/// System-wide macOS CGEventTap text expander backed by `CompactKeyboardEngine`.
/// - Passively checks `AXIsProcessTrusted()` and `IsSecureEventInputEnabled()`.
/// - Automatically suppresses and clears volatile buffers in secure/password fields.
/// - Tags synthetic replacement events (`0x534E4950`) to prevent recursion loops.
@MainActor
public final class GlobalMacExpander: ObservableObject {
#if !MAC_APP_STORE
    private static let syntheticEventTag: Int64 = 0x534E_4950
    private static let utf16ChunkLimit = 20
    /// How long an app may take to handle the keys it has been sent. Until then, the text it reports can be out of date.
    private static let longestLag: TimeInterval = 1
    /// Every key press waits while an app is asked for its text. One that takes longer than this is then left alone
    /// for a while, and one that takes longer than the timeout gets no answer in.
    private static let slowAnswer: TimeInterval = 0.05
    private static let pauseAfterSlowAnswer: TimeInterval = 5
    private static let answerTimeout: Float = 0.1
#endif

    @Published public private(set) var isAccessibilityTrusted: Bool = false
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var isSecureInputActive: Bool = false
    @Published public private(set) var lastExpansionNotice: String = ""

    private let engine: CompactKeyboardEngine

#if !MAC_APP_STORE
    /// Everything the expander reads from the system or sends to it. Tests supply their own, so they never see the
    /// user's keys, clipboard or other apps, and never type into them.
    struct SystemAccess {
        var isAccessibilityTrusted: @MainActor () -> Bool
        var requestAccessibility: @MainActor () -> Void
        var openURL: @MainActor (URL) -> Void
        var isSecureInputEnabled: @MainActor () -> Bool
        var isOwnAppActive: @MainActor () -> Bool
        var textBeforeCaret: @MainActor () -> String?
        var clipboardText: @MainActor () -> String?
        var makeKeyEvent: @MainActor (_ keyCode: CGKeyCode, _ isDown: Bool) -> CGEvent?
        var post: @MainActor (CGEvent) -> Void
        var schedule: @MainActor (@escaping @MainActor () -> Void) -> Void
        /// Seconds on a clock that never jumps.
        var now: @MainActor () -> TimeInterval

        static let live = SystemAccess(
            isAccessibilityTrusted: { AXIsProcessTrusted() },
            requestAccessibility: {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            },
            openURL: { NSWorkspace.shared.open($0) },
            isSecureInputEnabled: { IsSecureEventInputEnabled() },
            isOwnAppActive: {
                NSApplication.shared.isActive
                    || NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            },
            textBeforeCaret: { GlobalMacExpander.textBeforeCaretInFocusedElement() },
            clipboardText: { NSPasteboard.general.textForMacros },
            makeKeyEvent: { keyCode, isDown in
                CGEvent(
                    keyboardEventSource: CGEventSource(stateID: .hidSystemState),
                    virtualKey: keyCode,
                    keyDown: isDown
                )
            },
            post: { $0.post(tap: .cgAnnotatedSessionEventTap) },
            schedule: { work in DispatchQueue.main.async { work() } },
            now: { ProcessInfo.processInfo.systemUptime }
        )
    }

    private let system: SystemAccess
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?

    /// What was before the caret when each of the latest keys was pressed.
    private var recentContexts: [(text: String, time: TimeInterval)] = []
    private var lastReportedText: String?
    private var ignoresReportedTextUntil: TimeInterval = 0
    /// The Return, Enter or Tab press that completed the last expansion.
    private var lastDelimiterKey: CGEvent?
    private var pendingReplacement: (@MainActor () -> Void)?

    public convenience init(engine: CompactKeyboardEngine) {
        self.init(engine: engine, system: .live)
    }

    init(engine: CompactKeyboardEngine, system: SystemAccess) {
        self.engine = engine
        self.system = system
        refreshSystemStatus()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.resetContext()
                self?.engine.setActiveApp(bundleID)
            }
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSystemStatus()
            }
        }
    }
#else
    public init(engine: CompactKeyboardEngine) {
        self.engine = engine
        self.lastExpansionNotice = "Mac App Store sandbox mode: use the SnipVane Vault or copy snippets to paste."
    }
#endif

    public func shutdown() {
#if !MAC_APP_STORE
        stopEventTap()
        pollTimer?.invalidate()
        pollTimer = nil
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceObserver = nil
        }
#endif
    }

    public func refreshSystemStatus() {
#if MAC_APP_STORE
        isAccessibilityTrusted = false
        isTapRunning = false
        isSecureInputActive = false
#else
        let trusted = system.isAccessibilityTrusted()
        let secure = system.isSecureInputEnabled()
        isAccessibilityTrusted = trusted
        isSecureInputActive = secure
        engine.setSecureField(secure)

        if trusted && !isPaused && eventTap == nil {
            startEventTap()
        } else if !trusted && eventTap != nil {
            stopEventTap()
        }
#endif
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        engine.setPaused(paused)
#if MAC_APP_STORE
        lastExpansionNotice = paused
            ? "SnipVane paused."
            : "Mac App Store sandbox mode: use the SnipVane Vault or copy snippets to paste."
#else
        if paused {
            lastExpansionNotice = "Global expansion paused."
        } else {
            refreshSystemStatus()
            lastExpansionNotice = isTapRunning
                ? "Global expansion active."
                : "Enable Accessibility permission to activate system-wide expansion."
        }
#endif
    }

    /// Opens the Accessibility list in System Settings. macOS adds SnipVane to it when SnipVane asks for permission.
    public func openAccessibilitySettings() {
#if !MAC_APP_STORE
        system.requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            system.openURL(url)
        }
#endif
    }

    public func startEventTap() {
#if MAC_APP_STORE
        isTapRunning = false
#else
        guard eventTap == nil, system.isAccessibilityTrusted() else {
            isTapRunning = (eventTap != nil)
            return
        }

        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.answerTimeout)

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userInfo in
                guard let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let expander = Unmanaged<GlobalMacExpander>.fromOpaque(userInfo).takeUnretainedValue()
                return expander.handleTapEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            isTapRunning = false
            lastExpansionNotice = "Could not start global event tap. Check Accessibility permission."
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        isTapRunning = true
        lastExpansionNotice = "Global expansion active (password-field protected)."
#endif
    }

    public func stopEventTap() {
#if !MAC_APP_STORE
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
#endif
        isTapRunning = false
    }

#if !MAC_APP_STORE
    func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passOn = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Keys pressed in the meantime went straight to the app, so what was typed before them is out of date.
            typePendingReplacement()
            resetContext()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return passOn
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return passOn
        }

        // Nothing the user does next may overtake a replacement that is still waiting to be typed.
        typePendingReplacement()

        if type == .leftMouseDown || type == .rightMouseDown {
            resetContext()
            return passOn
        }

        guard type == .keyDown else {
            return passOn
        }

        let isSecure = system.isSecureInputEnabled()
        engine.setSecureField(isSecure)
        if isPaused || isSecure {
            return passOn
        }

        // Never intercept or double-expand keystrokes inside SnipVane's own windows
        // (Trigger field, Replacement editor, Search box, or Live Test Pad).
        if system.isOwnAppActive() {
            resetContext()
            return passOn
        }

        // Option is not in this list because many keyboards need it to type characters such as "@" or "{".
        if !event.flags.isDisjoint(with: [.maskCommand, .maskControl]) {
            resetContext()
            return passOn
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch keyCode {
        case kVK_Delete where event.flags.contains(.maskAlternate),
             kVK_Escape, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown:
            resetContext()
            return passOn
        case kVK_Delete:
            return undoLastExpansion() ? nil : passOn
        case kVK_ForwardDelete:
            engine.discardUndo()
            return passOn
        default:
            return expandTrigger(completedBy: event, keyCode: keyCode) ? nil : passOn
        }
    }

    /// Handles a key that types something. Returns `true` if it completed a trigger, so the app must not see it.
    private func expandTrigger(completedBy event: CGEvent, keyCode: Int) -> Bool {
        let typed = Self.typedText(of: event, keyCode: keyCode)
        guard let character = typed.first, let scalar = typed.unicodeScalars.first else {
            return false
        }
        if character != "\n", character != "\t",
           scalar.properties.generalCategory == .control || (0xF700...0xF747).contains(scalar.value)
        {
            // Function keys report control or private-use characters. They type nothing, but can do anything.
            resetContext()
            return false
        }

        syncContextWithApp()
        lastDelimiterKey = nil
        guard typed.count == 1 else {
            // Some keyboards and other programs send several characters in one event.
            engine.appendWithoutExpanding(typed)
            return false
        }

        let action: AppleExpansionAction?
        do {
            action = try engine.processCharacter(character, context: .current(), clipboard: { self.system.clipboardText() })
        } catch {
            lastExpansionNotice = "Could not expand the last trigger. \(error.localizedDescription)"
            return false
        }
        guard let action else {
            return false
        }

        // Swallow (return nil) the triggering keydown so it never leaks after the injected
        // replacement (fixing trailing trigger chars in Immediate/Delimiter and double spaces
        // in Word Boundary). Since the triggering key was consumed before reaching the app,
        // delete only the characters already typed prior to this event (`deleteCharacters - 1`).
        if action.trailingDelimiter != nil, [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab].contains(keyCode) {
            lastDelimiterKey = event.copy()
        }
        let delimiterKey = lastDelimiterKey
        typeSoon { [weak self] in
            self?.type(
                deleting: max(0, action.deleteCharacters - 1),
                action.insertText,
                endingWith: delimiterKey,
                thenMovingLeft: action.cursorBackCharacters
            )
            self?.lastExpansionNotice = "Expanded \(action.trigger)"
        }
        return true
    }

    /// Handles Backspace. Returns `true` if it undid an expansion, so the app must not see it.
    private func undoLastExpansion() -> Bool {
        let delimiterKey = lastDelimiterKey
        lastDelimiterKey = nil
        if delimiterKey == nil {
            syncContextWithApp()
        } else if let text = system.textBeforeCaret() {
            // Return may have sent a message, and Tab may have moved to another field. Undoing there would change other
            // text, so this only goes ahead if the app shows the expansion right before the caret.
            engine.syncContextBeforeCursor(text)
        } else {
            resetContext()
        }

        guard let undo = engine.processBackspace() else {
            return false
        }
        typeSoon { [weak self] in
            self?.type(
                movingRight: undo.textAfterCaret.count,
                deleting: undo.fullInsertedCount,
                undo.restoreText,
                endingWith: delimiterKey
            )
            self?.lastExpansionNotice = "Undid last expansion."
        }
        return true
    }

    /// The text a key press types. Keys such as Caps Lock and dead keys type none.
    private static func typedText(of event: CGEvent, keyCode: Int) -> String {
        switch keyCode {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return "\n"
        case kVK_Tab:
            return "\t"
        default:
            var length = 0
            var units = [UniChar](repeating: 0, count: 64)
            event.keyboardGetUnicodeString(
                maxStringLength: units.count,
                actualStringLength: &length,
                unicodeString: &units
            )
            return String(decoding: units.prefix(length), as: UTF16.self)
        }
    }

    // MARK: - Keeping up with the app

    private func resetContext() {
        engine.resetContext(isStartOfField: false)
        recentContexts = []
        lastReportedText = nil
        ignoresReportedTextUntil = 0
        lastDelimiterKey = nil
    }

    /// Passes the text before the caret on to the engine, if the app reports it.
    ///
    /// An app can be several keys behind the typist, and some always report the same text. Neither may make the engine
    /// forget what was typed.
    private func syncContextWithApp() {
        let now = system.now()
        recentContexts.removeAll { now - $0.time > Self.longestLag }
        if now >= ignoresReportedTextUntil {
            let text = system.textBeforeCaret()
            if system.now() - now > Self.slowAnswer {
                ignoresReportedTextUntil = now + Self.pauseAfterSlowAnswer
            }
            if let text, text != lastReportedText {
                lastReportedText = text
                engine.syncContextBeforeCursor(
                    text,
                    olderContexts: recentContexts.map(\.text),
                    allowShorteningBuffer: false
                )
            }
        }
        recentContexts.append((engine.contextBeforeCursor, now))
        recentContexts = recentContexts.suffix(CompactKeyboardEngine.maxBufferCharacters / 2)
    }

    // MARK: - Typing into the app

    /// Types once the current key press has been dealt with, but before the next one.
    private func typeSoon(_ replacement: @escaping @MainActor () -> Void) {
        pendingReplacement = replacement
        system.schedule { [weak self] in
            self?.typePendingReplacement()
        }
    }

    private func typePendingReplacement() {
        guard let replacement = pendingReplacement else { return }
        pendingReplacement = nil
        replacement()
        // While the app works through these keys, it reports text that is neither the old nor the new one.
        let now = system.now()
        if lastReportedText != "" {
            lastReportedText = nil
        }
        recentContexts = [(engine.contextBeforeCursor, now)]
        ignoresReportedTextUntil = max(ignoresReportedTextUntil, now + Self.longestLag)
    }

    /// Presses the keys that turn the text at the caret into `text`.
    ///
    /// - Parameter delimiterKey: The user's own key press for the last character of `text`. Chat apps tell Return from
    ///   Shift-Return, so it is repeated exactly as it was.
    private func type(
        movingRight charactersAfterCaret: Int = 0,
        deleting deleteCount: Int,
        _ text: String,
        endingWith delimiterKey: CGEvent?,
        thenMovingLeft cursorBack: Int = 0
    ) {
        for _ in 0..<charactersAfterCaret {
            postKey(kVK_RightArrow)
        }
        for _ in 0..<deleteCount {
            postKey(kVK_Delete)
        }
        type(delimiterKey == nil ? text : String(text.dropLast()))
        if let delimiterKey {
            repeatKey(delimiterKey)
        }
        for _ in 0..<cursorBack {
            postKey(kVK_LeftArrow)
        }
    }

    /// Posts real Return/Tab virtual keys for '\n' and '\t' so native macOS apps handle multi-line snippets reliably,
    /// and everything else in chunks of at most 20 UTF-16 code units, the most one event can carry.
    private func type(_ text: String) {
        var chunk: [UniChar] = []
        func postChunk() {
            guard !chunk.isEmpty else { return }
            postKey(0, text: chunk)
            chunk.removeAll(keepingCapacity: true)
        }

        for character in text {
            if character == "\n" || character == "\r\n" || character == "\r" {
                postChunk()
                postKey(kVK_Return)
            } else if character == "\t" {
                postChunk()
                postKey(kVK_Tab)
            } else {
                // Half an emoji is garbage to apps that look at each event on its own.
                if chunk.count + character.utf16.count > Self.utf16ChunkLimit {
                    postChunk()
                }
                for scalar in character.unicodeScalars {
                    if chunk.count + scalar.utf16.count > Self.utf16ChunkLimit {
                        postChunk()
                    }
                    chunk.append(contentsOf: scalar.utf16)
                }
            }
        }
        postChunk()
    }

    /// Presses and releases a key. With `text`, the app receives that text instead of the key's own character.
    private func postKey(_ keyCode: Int, text: [UniChar] = []) {
        for isDown in [true, false] {
            guard let event = system.makeKeyEvent(CGKeyCode(keyCode), isDown) else { continue }
            // The user may still hold a key such as Shift, which would turn moving the caret into selecting.
            event.flags.subtract([.maskShift, .maskControl, .maskAlternate, .maskCommand])
            if !text.isEmpty {
                event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text)
            }
            post(event)
        }
    }

    private func repeatKey(_ key: CGEvent) {
        for type in [CGEventType.keyDown, .keyUp] {
            guard let event = key.copy() else { continue }
            event.type = type
            post(event)
        }
    }

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        system.post(event)
    }

    /// Reads up to 64 characters immediately preceding the live caret from the focused macOS
    /// Accessibility text element (when exposed by the target app), so `.delimiter` and `.wordBoundary`
    /// always know whether the caret is genuinely preceded by a space/newline or is mid-word—even
    /// after mouse clicks, arrow keys, pastes, or edits.
    private static func textBeforeCaretInFocusedElement() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        ) == .success,
        let focusedRef,
        CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else {
            return nil
        }
        let element = unsafeDowncast(focusedRef, to: AXUIElement.self)

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success,
        let rangeRef,
        CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else {
            return nil
        }
        let rangeVal = unsafeDowncast(rangeRef, to: AXValue.self)
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeVal, .cfRange, &cfRange), cfRange.location >= 0 else {
            return nil
        }

        if cfRange.location == 0 {
            // Chromium, Electron, and WebKit rich-text editors frequently report `location == 0` on
            // sub-node transitions even while text exists before the caret. Only treat `location == 0`
            // as verified start-of-field when the element also confirms zero characters (or empty value).
            var countRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(
                element,
                kAXNumberOfCharactersAttribute as CFString,
                &countRef
            ) == .success,
               let count = countRef as? Int
            {
                return count == 0 ? "" : nil
            }
            var valRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef) == .success,
               let fullStr = valRef as? String
            {
                return fullStr.isEmpty ? "" : nil
            }
            return nil
        }

        let startLoc = max(0, cfRange.location - CompactKeyboardEngine.maxBufferCharacters)
        var sliceRange = CFRange(location: startLoc, length: cfRange.location - startLoc)
        if let paramVal = AXValueCreate(.cfRange, &sliceRange) {
            var sliceRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                paramVal,
                &sliceRef
            ) == .success,
            let sliceStr = sliceRef as? String,
            !sliceStr.isEmpty {
                return sliceStr
            }
        }

        var valRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef) == .success,
           let fullStr = valRef as? String
        {
            let ns = fullStr as NSString
            if cfRange.location <= ns.length {
                let sub = ns.substring(with: NSRange(location: startLoc, length: cfRange.location - startLoc))
                if !sub.isEmpty {
                    return sub
                }
            }
        }
        return nil
    }
#endif
}
#endif
