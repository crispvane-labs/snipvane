#if os(macOS)
// Copyright 2026 Crispvane Labs Contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import SwiftUI

/// Every user-configurable app element/function in SnipVane for macOS.
/// On a fresh/vanilla installation, NO shortcut keys are assigned to any action by default.
public enum AppShortcutAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case changeSnippetsFolder
    case clearLiveTestPad
    case clearSearch
    case focusNewSnippetTrigger
    case focusSearch
    case openAbout
    case openHelpAndMacros
    case openLegalAndLicenses
    case openPrivacyAndSecurity
    case openShortcutKeysGuide
    case openShortcutKeysSettings
    case pauseOrResumeExpansion
    case refreshSystemStatus
    case revealSnippetsFolder
    case saveOrUpdateSnippet
    case showMainWindow
    case switchLightDarkModes
    case toggleMasterSearchOperators

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .changeSnippetsFolder: "Change Snippets Folder"
        case .clearLiveTestPad: "Clear Live Test Pad"
        case .clearSearch: "Clear Search"
        case .focusNewSnippetTrigger: "Focus New Snippet Trigger"
        case .focusSearch: "Focus Search Snippets"
        case .openAbout: "Open About & Diagnostics"
        case .openHelpAndMacros: "Open Help & Macros"
        case .openLegalAndLicenses: "Open Legal & Licenses"
        case .openPrivacyAndSecurity: "Open Privacy & Security"
        case .openShortcutKeysGuide: "Open Shortcut Keys Guide"
        case .openShortcutKeysSettings: "Open Shortcut Keys Settings"
        case .pauseOrResumeExpansion: "Pause / Resume Global Expansion"
        case .refreshSystemStatus: "Refresh System Status"
        case .revealSnippetsFolder: "Reveal Snippets Folder in Finder"
        case .saveOrUpdateSnippet: "Save / Update Snippet"
        case .showMainWindow: "Show SnipVane Window"
        case .switchLightDarkModes: "Switch Light/Dark Modes"
        case .toggleMasterSearchOperators: "Toggle Master Search Operators"
        }
    }

    public var area: String {
        switch self {
        case .changeSnippetsFolder, .revealSnippetsFolder: "Snippets Folder"
        case .clearLiveTestPad: "Live Test Pad"
        case .clearSearch, .focusSearch, .toggleMasterSearchOperators: "Search"
        case .focusNewSnippetTrigger, .saveOrUpdateSnippet: "Snippet Editor"
        case .openAbout, .openHelpAndMacros, .openLegalAndLicenses, .openPrivacyAndSecurity, .openShortcutKeysGuide: "Help"
        case .openShortcutKeysSettings, .switchLightDarkModes: "Settings"
        case .pauseOrResumeExpansion, .refreshSystemStatus: "Global Expansion"
        case .showMainWindow: "Window"
        }
    }

    public var summary: String {
        switch self {
        case .changeSnippetsFolder: "Choose a different local folder for Markdown snippet files."
        case .clearLiveTestPad: "Clear all text and reset expansion context in the Live Test Pad."
        case .clearSearch: "Clear the active Search query and show all snippets."
        case .focusNewSnippetTrigger: "Move keyboard focus to the New/Edit Snippet trigger field."
        case .focusSearch: "Move keyboard focus to the Master Search box."
        case .openAbout: "Open the About & Zero-PII Diagnostics tab."
        case .openHelpAndMacros: "Open the Help & Macros guide."
        case .openLegalAndLicenses: "Open the Legal, Trademark & Licenses tab."
        case .openPrivacyAndSecurity: "Open the Privacy & Security notice tab."
        case .openShortcutKeysGuide: "Open the alphabetical Shortcut Keys guide in Help."
        case .openShortcutKeysSettings: "Open Shortcut Keys customization in Settings."
        case .pauseOrResumeExpansion: "Pause or resume system-wide macOS text expansion."
        case .refreshSystemStatus: "Re-check Accessibility permission and global event tap status."
        case .revealSnippetsFolder: "Reveal the active SnipVane snippets folder in Finder."
        case .saveOrUpdateSnippet: "Save a new snippet or update the snippet currently being edited."
        case .showMainWindow: "Bring the main SnipVane window to the front."
        case .switchLightDarkModes: "Switch between SnipVane Light Mode and Dark Mode."
        case .toggleMasterSearchOperators: "Show or hide the Master Search Operators reference popover."
        }
    }

    /// Actions available in the current build (App Store Sandbox builds omit global event tap controls),
    /// sorted strictly alphabetically by display title.
    public static var alphabeticalActions: [AppShortcutAction] {
        allCases
            .filter { action in
#if MAC_APP_STORE
                action != .pauseOrResumeExpansion && action != .refreshSystemStatus
#else
                true
#endif
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

/// Serializable user-configured keyboard shortcut (modifier flags + normalized key token).
public struct AppKeyShortcut: Codable, Equatable, Hashable, Sendable {
    public let key: String
    public let command: Bool
    public let shift: Bool
    public let option: Bool
    public let control: Bool

    public init(
        key: String,
        command: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        self.key = key.lowercased()
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public var hasPrimaryModifier: Bool {
        command || control || option
    }

    public var eventModifiers: EventModifiers {
        var mods: EventModifiers = []
        if command { mods.insert(.command) }
        if shift { mods.insert(.shift) }
        if option { mods.insert(.option) }
        if control { mods.insert(.control) }
        return mods
    }

    public var keyEquivalent: KeyEquivalent? {
        switch key {
        case "return": return .return
        case "escape": return .escape
        case "space": return .space
        case "tab": return .tab
        case "delete": return .delete
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        default:
            guard key.count == 1, let ch = key.first else { return nil }
            return KeyEquivalent(ch)
        }
    }

    public var swiftUIKeyboardShortcut: KeyboardShortcut? {
        guard let equiv = keyEquivalent else { return nil }
        return KeyboardShortcut(equiv, modifiers: eventModifiers)
    }

    public var displayString: String {
        var out = ""
        if control { out.append("⌃") }
        if option { out.append("⌥") }
        if shift { out.append("⇧") }
        if command { out.append("⌘") }
        out.append(Self.displayKeyLabel(for: key))
        return out
    }

    private static func displayKeyLabel(for key: String) -> String {
        switch key {
        case "return": "↩"
        case "escape": "⎋"
        case "space": "Space"
        case "tab": "⇥"
        case "delete": "⌫"
        case "up": "↑"
        case "down": "↓"
        case "left": "←"
        case "right": "→"
        default: key.uppercased()
        }
    }

    /// Converts an AppKit keyDown `NSEvent` into a normalized `AppKeyShortcut`.
    /// Requires at least one primary modifier (`⌘`, `⌃`, or `⌥`) so normal typing is never hijacked.
    public static func from(event: NSEvent) -> AppKeyShortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let opt = flags.contains(.option)
        let ctrl = flags.contains(.control)
        let shft = flags.contains(.shift)

        guard cmd || opt || ctrl else { return nil }

        let token: String?
        switch event.keyCode {
        case 36, 76: token = "return"
        case 48: token = "tab"
        case 49: token = "space"
        case 51, 117: token = "delete"
        case 123: token = "left"
        case 124: token = "right"
        case 125: token = "down"
        case 126: token = "up"
        default:
            if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
                let first = String(chars.prefix(1)).lowercased()
                token = first.trimmingCharacters(in: .controlCharacters).isEmpty ? nil : first
            } else {
                token = nil
            }
        }

        guard let keyToken = token, !keyToken.isEmpty else { return nil }
        return AppKeyShortcut(key: keyToken, command: cmd, shift: shft, option: opt, control: ctrl)
    }
}

/// Manages SnipVane's user-defined keyboard shortcuts.
/// Default state on vanilla installation / first startup is empty (zero shortcuts assigned).
@MainActor
public final class AppShortcutController: ObservableObject {
    public static let preferenceKey = "com.crispvane.snipvane.customShortcuts.v1"

    @Published public private(set) var bindings: [AppShortcutAction: AppKeyShortcut]
    @Published public var lastNotice: String = ""

    private let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        if let data = userDefaults.data(forKey: Self.preferenceKey),
           let decoded = try? JSONDecoder().decode([String: AppKeyShortcut].self, from: data)
        {
            var restored: [AppShortcutAction: AppKeyShortcut] = [:]
            for (rawKey, shortcut) in decoded {
                if let action = AppShortcutAction(rawValue: rawKey) {
                    restored[action] = shortcut
                }
            }
            self.bindings = restored
        } else {
            // Vanilla installation / first startup: no shortcut keys assigned by default.
            self.bindings = [:]
        }
    }

    public func shortcut(for action: AppShortcutAction) -> AppKeyShortcut? {
        bindings[action]
    }

    public func swiftUIShortcut(for action: AppShortcutAction) -> KeyboardShortcut? {
        bindings[action]?.swiftUIKeyboardShortcut
    }

    public func displayText(for action: AppShortcutAction) -> String {
        bindings[action]?.displayString ?? "Unassigned"
    }

    /// Assigns `shortcut` to `action`, automatically clearing any conflicting binding on another action.
    @discardableResult
    public func setShortcut(_ shortcut: AppKeyShortcut, for action: AppShortcutAction) -> AppShortcutAction? {
        var displacedAction: AppShortcutAction?
        for (existingAction, existingShortcut) in bindings where existingAction != action && existingShortcut == shortcut {
            displacedAction = existingAction
            bindings.removeValue(forKey: existingAction)
        }
        bindings[action] = shortcut
        persist()

        if let displacedAction {
            lastNotice = "Assigned \(shortcut.displayString) to \(action.title) (cleared from \(displacedAction.title))."
        } else {
            lastNotice = "Assigned \(shortcut.displayString) to \(action.title)."
        }
        return displacedAction
    }

    public func clearShortcut(for action: AppShortcutAction) {
        guard bindings.removeValue(forKey: action) != nil else { return }
        persist()
        lastNotice = "Cleared shortcut for \(action.title)."
    }

    public func clearAllShortcuts() {
        bindings.removeAll()
        persist()
        lastNotice = "Cleared all shortcuts (restored vanilla unassigned defaults)."
    }

    private func persist() {
        var rawMap: [String: AppKeyShortcut] = [:]
        for (action, shortcut) in bindings {
            rawMap[action.rawValue] = shortcut
        }
        if let data = try? JSONEncoder().encode(rawMap) {
            userDefaults.set(data, forKey: Self.preferenceKey)
        }
    }
}

public extension View {
    @ViewBuilder
    func optionalKeyboardShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        if let shortcut {
            self.keyboardShortcut(shortcut)
        } else {
            self
        }
    }
}

/// Settings sheet allowing users to assign, change, or clear Shortcut Keys for every SnipVane element.
public struct ShortcutKeysSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var shortcuts: AppShortcutController
    let onDismiss: () -> Void

    @State private var recordingAction: AppShortcutAction? = nil
    @State private var keyMonitor: Any? = nil

    private var palette: SnipVaneMonochromePalette {
        SnipVaneMonochromePalette(colorScheme: colorScheme)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings — Shortcut Keys")
                        .font(.title3.bold())
                        .foregroundStyle(palette.ink)
                    Text("All functions start unassigned by default. Click Record to assign a key combo (include ⌘, ⌃, or ⌥; Esc cancels; Delete clears).")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Done") {
                    stopRecording()
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accentBlue)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.canvas)

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(AppShortcutAction.alphabeticalActions) { action in
                        shortcutRow(for: action)
                    }
                }
                .padding(16)
            }

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 1)

            HStack(spacing: 12) {
                if !shortcuts.lastNotice.isEmpty {
                    Text(shortcuts.lastNotice)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                } else {
                    Text("Assigned: \(shortcuts.bindings.count) of \(AppShortcutAction.alphabeticalActions.count)")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button {
                    stopRecording()
                    shortcuts.clearAllShortcuts()
                } label: {
                    Text("Clear All Shortcuts")
                        .font(.callout.bold())
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(palette.strongOutline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(shortcuts.bindings.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.canvas)
        }
        .frame(width: 680, height: 580)
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .tint(palette.accentBlue)
        .onDisappear {
            stopRecording()
        }
    }

    private func shortcutRow(for action: AppShortcutAction) -> some View {
        let isRecording = (recordingAction == action)
        let current = shortcuts.shortcut(for: action)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(action.title)
                        .font(.callout.bold())
                        .foregroundStyle(palette.ink)
                    Text(action.area)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(palette.surface, in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(palette.outline, lineWidth: 1)
                        )
                        .foregroundStyle(palette.secondaryInk)
                }
                Text(action.summary)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()

            Text(isRecording ? "Press keys…" : (current?.displayString ?? "Unassigned"))
                .font(.system(.caption, design: .monospaced).bold())
                .foregroundStyle(isRecording ? palette.accentBlue : palette.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(minWidth: 94)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isRecording ? palette.accentBlue : palette.outline, lineWidth: isRecording ? 1.5 : 1)
                )

            Button(isRecording ? "Cancel" : (current == nil ? "Record…" : "Change…")) {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(for: action)
                }
            }
            .buttonStyle(.bordered)

            if current != nil {
                Button("Clear") {
                    if isRecording { stopRecording() }
                    shortcuts.clearShortcut(for: action)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.ink)
            }
        }
        .padding(8)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isRecording ? palette.accentBlue : palette.outline, lineWidth: 1)
        )
    }

    private func startRecording(for action: AppShortcutAction) {
        stopRecording()
        recordingAction = action
        shortcuts.lastNotice = "Recording shortcut for \(action.title) — press a key combo with ⌘, ⌃, or ⌥ (Esc cancels, Delete clears)."
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Esc cancels recording
            if event.keyCode == 53 {
                stopRecording()
                shortcuts.lastNotice = "Cancelled shortcut recording."
                return nil
            }
            // Bare Delete/Backspace clears shortcut
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if (event.keyCode == 51 || event.keyCode == 117) && !mods.contains(.command) && !mods.contains(.option) && !mods.contains(.control) {
                shortcuts.clearShortcut(for: action)
                stopRecording()
                return nil
            }
            if let captured = AppKeyShortcut.from(event: event) {
                shortcuts.setShortcut(captured, for: action)
                stopRecording()
                return nil
            }
            shortcuts.lastNotice = "Include at least one modifier key (⌘, ⌃, or ⌥) for \(action.title)."
            return nil
        }
    }

    private func stopRecording() {
        recordingAction = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
#endif
