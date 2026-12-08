#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import TextExpanderAppleCore

/// System-wide macOS CGEventTap text expander backed by `CompactKeyboardEngine`.
/// - Passively checks `AXIsProcessTrusted()` and `IsSecureEventInputEnabled()`.
/// - Automatically suppresses and clears volatile buffers in secure/password fields.
/// - Tags synthetic replacement events (`0x534E4950`) to prevent recursion loops.
@MainActor
public final class GlobalMacExpander: ObservableObject {
    private static let syntheticEventTag: Int64 = 0x534E_4950
    private static let utf16ChunkLimit = 20

    @Published public private(set) var isAccessibilityTrusted: Bool = false
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var isSecureInputActive: Bool = false
    @Published public private(set) var lastExpansionNotice: String = ""

    private let engine: CompactKeyboardEngine
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?

    public init(engine: CompactKeyboardEngine) {
        self.engine = engine
#if MAC_APP_STORE
        self.lastExpansionNotice = "Mac App Store sandbox mode: use the SnipVane Vault or copy snippets to paste."
#else
        refreshSystemStatus()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.engine.setActiveApp(bundleID)
            }
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSystemStatus()
            }
        }
#endif
    }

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
        let trusted = AXIsProcessTrusted()
        let secure = IsSecureEventInputEnabled()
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

    public func openAccessibilitySettings() {
#if !MAC_APP_STORE
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
#endif
    }

    public func startEventTap() {
#if MAC_APP_STORE
        isTapRunning = false
#else
        guard eventTap == nil, AXIsProcessTrusted() else {
            isTapRunning = (eventTap != nil)
            return
        }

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
    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseDown || type == .rightMouseDown {
            engine.resetContext()
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        if isPaused || IsSecureEventInputEnabled() {
            engine.setSecureField(IsSecureEventInputEnabled())
            return Unmanaged.passUnretained(event)
        }

        // Never intercept or double-expand keystrokes inside SnipVane's own windows
        // (Trigger field, Replacement editor, Search box, or Live Test Pad).
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if NSApplication.shared.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == selfPID {
            engine.resetContext()
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) {
            engine.resetContext()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Backspace (Delete = 51): consume keydown when undoing so there is zero race with target app
        if keyCode == Int64(kVK_Delete) {
            if let undo = engine.processBackspace() {
                let deleteCount = undo.fullInsertedCount
                let restoreText = undo.restoreText
                DispatchQueue.main.async { [weak self] in
                    self?.injectReplacement(
                        deleteCount: deleteCount,
                        insertText: restoreText,
                        cursorBack: 0
                    )
                    self?.lastExpansionNotice = "Undid last expansion."
                }
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // Navigation keys reset buffer
        if keyCode == Int64(kVK_Escape)
            || keyCode == Int64(kVK_LeftArrow)
            || keyCode == Int64(kVK_RightArrow)
            || keyCode == Int64(kVK_UpArrow)
            || keyCode == Int64(kVK_DownArrow)
            || keyCode == Int64(kVK_Home)
            || keyCode == Int64(kVK_End)
            || keyCode == Int64(kVK_PageUp)
            || keyCode == Int64(kVK_PageDown)
        {
            engine.resetContext()
            return Unmanaged.passUnretained(event)
        }

        let ch: Character
        if keyCode == Int64(kVK_Return) || keyCode == Int64(kVK_ANSI_KeypadEnter) {
            ch = "\n"
        } else if keyCode == Int64(kVK_Tab) {
            ch = "\t"
        } else {
            var length = 0
            var utf16Chars = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: utf16Chars.count, actualStringLength: &length, unicodeString: &utf16Chars)
            guard length > 0 else {
                return Unmanaged.passUnretained(event)
            }
            let typed = String(utf16CodeUnits: utf16Chars, count: length)
            guard let first = typed.first else {
                return Unmanaged.passUnretained(event)
            }
            ch = first
        }

        syncContextFromFocusedElementIfAvailable()
        let clipboard = NSPasteboard.general.string(forType: .string)
        let context = AppleMacroContext.current(clipboardText: clipboard)
        if let action = try? engine.processCharacter(ch, context: context) {
            // Swallow (return nil) the triggering keydown so it never leaks after the injected
            // replacement (fixing trailing trigger chars in Immediate/Delimiter and double spaces
            // in Word Boundary). Since the triggering key was consumed before reaching the app,
            // delete only the characters already typed prior to this event (`deleteCharacters - 1`).
            let priorDeleteCount = max(0, action.deleteCharacters - 1)
            let insertText = action.insertText
            let cursorBack = action.cursorBackCharacters
            let triggerName = action.trigger
            DispatchQueue.main.async { [weak self] in
                self?.injectReplacement(
                    deleteCount: priorDeleteCount,
                    insertText: insertText,
                    cursorBack: cursorBack
                )
                self?.lastExpansionNotice = "Expanded \(triggerName)"
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func injectReplacement(deleteCount: Int, insertText: String, cursorBack: Int) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }

        // 1. Delete characters already committed in the target app prior to the consumed trigger key
        for _ in 0..<deleteCount {
            postKey(source: source, keyCode: CGKeyCode(kVK_Delete))
        }

        // 2. Insert replacement text: post real Return/Tab virtual keys for '\n' and '\t' so native
        // macOS apps handle multi-line snippets and delimiter newlines reliably, and chunk plain runs
        // in <= 20 UTF-16 code units.
        var segmentBuffer: [UniChar] = []
        func flushSegment() {
            guard !segmentBuffer.isEmpty else { return }
            var offset = 0
            while offset < segmentBuffer.count {
                let end = min(offset + Self.utf16ChunkLimit, segmentBuffer.count)
                let chunk = Array(segmentBuffer[offset..<end])
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                {
                    down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    down.post(tap: .cgAnnotatedSessionEventTap)
                    up.post(tap: .cgAnnotatedSessionEventTap)
                }
                offset = end
            }
            segmentBuffer.removeAll(keepingCapacity: true)
        }

        for scalarChar in insertText {
            if scalarChar == "\n" || scalarChar == "\r\n" || scalarChar == "\r" {
                flushSegment()
                postKey(source: source, keyCode: CGKeyCode(kVK_Return))
            } else if scalarChar == "\t" {
                flushSegment()
                postKey(source: source, keyCode: CGKeyCode(kVK_Tab))
            } else {
                segmentBuffer.append(contentsOf: String(scalarChar).utf16)
            }
        }
        flushSegment()

        // 3. Reposition cursor if `$|` token was used
        for _ in 0..<cursorBack {
            postKey(source: source, keyCode: CGKeyCode(kVK_LeftArrow))
        }
    }

    private func postKey(source: CGEventSource, keyCode: CGKeyCode) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return }
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        down.post(tap: .cgAnnotatedSessionEventTap)
        up.post(tap: .cgAnnotatedSessionEventTap)
    }

    /// Reads up to 64 characters immediately preceding the live caret from the focused macOS
    /// Accessibility text element (when exposed by the target app), so `.delimiter` and `.wordBoundary`
    /// always know whether the caret is genuinely preceded by a space/newline or is mid-word—even
    /// after mouse clicks, arrow keys, pastes, or edits.
    private func syncContextFromFocusedElementIfAvailable() {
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
            return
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
            return
        }
        let rangeVal = unsafeDowncast(rangeRef, to: AXValue.self)
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeVal, .cfRange, &cfRange), cfRange.location >= 0 else {
            return
        }

        if cfRange.location == 0 {
            engine.syncContextBeforeCursor("")
            return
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
            let sliceStr = sliceRef as? String {
                engine.syncContextBeforeCursor(sliceStr)
                return
            }
        }

        var valRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef) == .success,
           let fullStr = valRef as? String
        {
            let ns = fullStr as NSString
            if cfRange.location <= ns.length {
                let sub = ns.substring(with: NSRange(location: startLoc, length: cfRange.location - startLoc))
                engine.syncContextBeforeCursor(sub)
            }
        }
    }
#endif
}
#endif
