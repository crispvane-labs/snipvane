#if os(macOS)
import AppKit
import ServiceManagement
import SwiftUI
import TextExpanderAppleCore
import TextExpanderAppleUI

public enum AppAppearancePreference: String, CaseIterable, Equatable, Sendable {
    case system
    case light
    case dark

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    public var nsAppearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }
}

/// High-contrast monochrome Black/White palette for Light and Dark modes,
/// preserving only Blue (primary actions/links) and Green (active protection status),
/// with crisp outlines for readability across all cards, editors, badges, and sheets.
public struct SnipVaneMonochromePalette: Sendable, Equatable {
    public let isDark: Bool

    public init(colorScheme: ColorScheme) {
        self.isDark = (colorScheme == .dark)
    }

    public init(isDark: Bool) {
        self.isDark = isDark
    }

    public var canvas: Color { isDark ? .black : .white }
    public var surface: Color { isDark ? .black : .white }
    public var ink: Color { isDark ? .white : .black }
    public var secondaryInk: Color { isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.75) }
    public var outline: Color { isDark ? Color.white.opacity(0.38) : Color.black.opacity(0.35) }
    public var strongOutline: Color { isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.72) }
    public var dividerColor: Color { isDark ? Color.white.opacity(0.28) : Color.black.opacity(0.25) }

    public var accentBlue: Color { .blue }
    public var statusGreen: Color { .green }

    public var nsCanvasColor: NSColor { isDark ? .black : .white }
    public var nsInkColor: NSColor { isDark ? .white : .black }
}

public struct SnipVaneMonochromeGroupBoxStyle: GroupBoxStyle {
    let colorScheme: ColorScheme

    public init(colorScheme: ColorScheme) {
        self.colorScheme = colorScheme
    }

    public func makeBody(configuration: Configuration) -> some View {
        let palette = SnipVaneMonochromePalette(colorScheme: colorScheme)
        VStack(alignment: .leading, spacing: 8) {
            configuration.label
                .font(.headline)
                .foregroundStyle(palette.ink)
            configuration.content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(palette.outline, lineWidth: 1)
        )
    }
}

/// Manages SnipVane's persisted macOS Light/Dark mode preference using native macOS Aqua and Dark Aqua
/// colour schemes (defaulting to macOS System appearance until toggled by the user).
@MainActor
public final class AppAppearanceController: ObservableObject {
    public static let preferenceKey = "com.crispvane.snipvane.appearancePreference"

    @Published public private(set) var preference: AppAppearancePreference
    private let userDefaults: UserDefaults
    private let applySystemAppearance: @MainActor (NSAppearance.Name?) -> Void

    public init(
        userDefaults: UserDefaults = .standard,
        applySystemAppearance: @escaping @MainActor (NSAppearance.Name?) -> Void = { name in
            NSApplication.shared.appearance = name.flatMap { NSAppearance(named: $0) }
        }
    ) {
        self.userDefaults = userDefaults
        self.applySystemAppearance = applySystemAppearance
        if let raw = userDefaults.string(forKey: Self.preferenceKey),
           let saved = AppAppearancePreference(rawValue: raw)
        {
            self.preference = saved
        } else {
            self.preference = .system
        }
    }

    public func applyCurrentAppearance() {
        applySystemAppearance(preference.nsAppearanceName)
    }

    public func setDarkModeEnabled(_ enabled: Bool) {
        setPreference(enabled ? .dark : .light)
    }

    public func setPreference(_ newPreference: AppAppearancePreference) {
        preference = newPreference
        userDefaults.set(newPreference.rawValue, forKey: Self.preferenceKey)
        applySystemAppearance(newPreference.nsAppearanceName)
    }

    public func isDarkModeActive(systemColorScheme: ColorScheme) -> Bool {
        switch preference {
        case .dark: true
        case .light: false
        case .system: systemColorScheme == .dark
        }
    }

    public func toggleLightDarkMode(effectiveDark: Bool? = nil) {
        let currentlyDark: Bool
        switch preference {
        case .dark:
            currentlyDark = true
        case .light:
            currentlyDark = false
        case .system:
            if let effectiveDark {
                currentlyDark = effectiveDark
            } else {
                currentlyDark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            }
        }
        setDarkModeEnabled(!currentlyDark)
    }
}

/// Keeps the mandatory macOS Application menu (index 0) first and sorts every remaining
/// top-level menu on the same menu bar row as `Help` alphabetically.
@MainActor
public enum MenuBarSorter {
    public static func sortTopLevelMenusAlphabetically(in mainMenu: NSMenu? = NSApplication.shared.mainMenu) {
        guard let mainMenu, mainMenu.items.count > 2 else { return }
        let trailingItems = Array(mainMenu.items.dropFirst())
        let sortedItems = trailingItems.sorted { lhs, rhs in
            let leftTitle = lhs.submenu?.title.isEmpty == false ? (lhs.submenu?.title ?? lhs.title) : lhs.title
            let rightTitle = rhs.submenu?.title.isEmpty == false ? (rhs.submenu?.title ?? rhs.title) : rhs.title
            return leftTitle.localizedCaseInsensitiveCompare(rightTitle) == .orderedAscending
        }
        let alreadySorted = zip(trailingItems, sortedItems).allSatisfy { $0 === $1 }
        guard !alreadySorted else { return }
        for item in trailingItems {
            mainMenu.removeItem(item)
        }
        for item in sortedItems {
            mainMenu.addItem(item)
        }
    }
}

@main
struct SnipVaneMacApp: App {
    private static let mainWindowID = "main"

    @Environment(\.openWindow) private var openWindow
    @StateObject private var vaultModel: AppleVaultViewModel
    @StateObject private var expander: GlobalMacExpander
    @StateObject private var folderWatcher: MarkdownFolderWatcher
    @StateObject private var appearance: AppAppearanceController
    @StateObject private var shortcuts: AppShortcutController
    @State private var isMainWindowOpen: Bool = false
    @State private var isHelpLegalPresented: Bool = false
    @State private var isShortcutSettingsPresented: Bool = false
    @State private var helpLegalTab: HelpLegalTab = .help

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let vaultDir = appSupport.appendingPathComponent("SnipVane", isDirectory: true)
        let appGroupStore = AppGroupIndexStore(containerURL: vaultDir)

        let resolvedFolder = MarkdownSnippetStore.resolvedInitialFolder()
        let mdStore = MarkdownSnippetStore(
            folderURL: resolvedFolder.url,
            isSecurityScopedActive: resolvedFolder.isSecurityScopedActive,
            deleteFile: MarkdownSnippetStore.moveToTrash
        )
        let model = AppleVaultViewModel(
            keychain: AppleKeychainBacking(),
            appGroupStore: appGroupStore,
            markdownStore: mdStore
        )
        let appearanceController = AppAppearanceController()
        appearanceController.applyCurrentAppearance()
        _vaultModel = StateObject(wrappedValue: model)
        _expander = StateObject(wrappedValue: GlobalMacExpander(engine: model.engine))
        _folderWatcher = StateObject(wrappedValue: MarkdownFolderWatcher(store: mdStore) {
            model.reloadFromMarkdownFolder()
        })
        _appearance = StateObject(wrappedValue: appearanceController)
        _shortcuts = StateObject(wrappedValue: AppShortcutController())
    }

    var body: some Scene {
        WindowGroup("SnipVane", id: Self.mainWindowID) {
            SnipVaneMainView(
                model: vaultModel,
                expander: expander,
                folderWatcher: folderWatcher,
                appearance: appearance,
                shortcuts: shortcuts,
                isHelpLegalPresented: $isHelpLegalPresented,
                isShortcutSettingsPresented: $isShortcutSettingsPresented,
                helpLegalTab: $helpLegalTab
            )
            .preferredColorScheme(appearance.preference.preferredColorScheme)
            .frame(minWidth: 800, minHeight: 620)
            .onAppear {
                isMainWindowOpen = true
                appearance.applyCurrentAppearance()
                DispatchQueue.main.async {
                    MenuBarSorter.sortTopLevelMenusAlphabetically()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                DispatchQueue.main.async {
                    MenuBarSorter.sortTopLevelMenusAlphabetically()
                }
            }
            .onDisappear { isMainWindowOpen = false }
        }
        .defaultSize(width: 900, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About SnipVane") { showHelp(.about) }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openAbout))
            }
            CommandGroup(replacing: .appSettings) {}
            // One window is enough: a second would show the same snippets and open every sheet and alert twice.
            CommandGroup(replacing: .newItem) {
                Button("Show SnipVane Window") { showMainWindow() }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showMainWindow))
            }
            CommandMenu("Settings") {
                Button("Shortcut Keys…") {
                    showShortcutSettings()
                }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openShortcutKeysSettings))

                Divider()

                Button("Switch Light/Dark modes") {
                    appearance.toggleLightDarkMode()
                }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .switchLightDarkModes))

                Divider()

                Button {
                    appearance.setPreference(.light)
                } label: {
                    Text(appearance.preference == .light ? "✓ Light Mode" : "Light Mode")
                }

                Button {
                    appearance.setPreference(.dark)
                } label: {
                    Text(appearance.preference == .dark ? "✓ Dark Mode" : "Dark Mode")
                }

                Button {
                    appearance.setPreference(.system)
                } label: {
                    Text(appearance.preference == .system ? "✓ Match macOS System" : "Match macOS System")
                }
            }
            CommandGroup(replacing: .help) {
                Button("Shortcut Keys") { showHelp(.shortcuts) }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openShortcutKeysGuide))
                Divider()
                Button("SnipVane Help & Macros") { showHelp(.help) }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openHelpAndMacros))
                Button("Privacy & Security Notice") { showHelp(.privacy) }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openPrivacyAndSecurity))
                Button("Legal, Trademark & Licenses") { showHelp(.legal) }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openLegalAndLicenses))
            }
        }

        MenuBarExtra("SnipVane", systemImage: expander.isPaused ? "pause.circle" : "text.badge.checkmark") {
            VStack(alignment: .leading, spacing: 8) {
                Text("SnipVane — Snippet Vault")
                    .font(.headline)
#if MAC_APP_STORE
                Text("App Sandbox Vault: Active (Click snippet to copy)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
#else
                Text(expander.isTapRunning && !expander.isPaused ? "Global Expansion: Active" : "Global Expansion: Paused / Needs Accessibility")
                    .font(.caption)
                    .foregroundStyle(.secondary)
#endif
                Divider()
                ForEach(vaultModel.entries.prefix(12)) { entry in
                    Button("\(entry.trigger)  →  \(entry.replacement.prefix(28))") {
                        vaultModel.expandAndCopySnippet(trigger: entry.trigger)
                    }
                }
                Divider()
#if !MAC_APP_STORE
                Button(expander.isPaused ? "Resume Global Expansion" : "Pause Global Expansion") {
                    expander.setPaused(!expander.isPaused)
                }
                Button("Open Accessibility Settings…") {
                    expander.openAccessibilitySettings()
                }
#endif
                Button("Show SnipVane Window") { showMainWindow() }
                Button("Help, Privacy & Legal…") { showHelp(.help) }
                Divider()
                Button("Quit SnipVane") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .padding(6)
        }
    }

    private func showHelp(_ tab: HelpLegalTab) {
        isShortcutSettingsPresented = false
        helpLegalTab = tab
        isHelpLegalPresented = true
        showMainWindow()
    }

    private func showShortcutSettings() {
        isHelpLegalPresented = false
        isShortcutSettingsPresented = true
        showMainWindow()
    }

    /// Brings the window to the front, or opens it again if the user closed it. The app keeps running without one.
    private func showMainWindow() {
        let app = NSApplication.shared
        app.unhideWithoutActivation()
        let windows = app.windows.filter { $0.identifier?.rawValue.hasPrefix(Self.mainWindowID) == true }
        // While the app is hidden, its open window is not visible either.
        if isMainWindowOpen, let window = windows.first(where: { $0.isVisible || $0.isMiniaturized }) ?? windows.first {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: Self.mainWindowID)
        }
        app.activate(ignoringOtherApps: true)
    }
}

private enum MainFocusField: Hashable {
    case trigger
    case search
}

private struct SnipVaneMainView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: AppleVaultViewModel
    @ObservedObject var expander: GlobalMacExpander
    @ObservedObject var folderWatcher: MarkdownFolderWatcher
    @ObservedObject var appearance: AppAppearanceController
    @ObservedObject var shortcuts: AppShortcutController
    @Binding var isHelpLegalPresented: Bool
    @Binding var isShortcutSettingsPresented: Bool
    @Binding var helpLegalTab: HelpLegalTab
    @FocusState private var focusedField: MainFocusField?
    @State private var searchQuery: String = ""
    @State private var isSearchOperatorsPopoverPresented: Bool = false
    @State private var testPadText: String = ""
    @State private var testEngine = CompactKeyboardEngine()
    @State private var isSecondDeleteConfirmPresented: Bool = false
    @State private var deleteConfirmationInput: String = ""
    @State private var launchAtLoginEnabled: Bool = (SMAppService.mainApp.status == .enabled)

    private var parsedSearchQuery: ParsedSnippetSearchQuery {
        SnippetSearchEngine.parse(searchQuery)
    }

    private var filteredEntries: [CompactIndexEntry] {
        let parsed = parsedSearchQuery
        guard !parsed.isEmpty else { return model.entries }
        let basePath = model.snippetsFolderPath.hasSuffix("/") ? model.snippetsFolderPath : model.snippetsFolderPath + "/"
        let dateFormatter = Self.isoDateFormatter
        return model.entries.filter { entry in
            var relPath = ""
            var updatedISO = ""
            if let fileURL = model.markdownFileURL(for: entry.id) {
                let fullPath = fileURL.path
                if !model.snippetsFolderPath.isEmpty && fullPath.hasPrefix(basePath) {
                    relPath = String(fullPath.dropFirst(basePath.count))
                } else {
                    relPath = fileURL.lastPathComponent
                }
                if let modified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    updatedISO = dateFormatter.string(from: modified)
                }
            }
            let doc = SnippetSearchDocument(
                entry: entry,
                relativePath: relPath,
                updatedDateISO: updatedISO
            )
            return parsed.matches(doc)
        }
    }

    private static let isoDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func insertSearchOperatorTemplate(_ template: String) {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            searchQuery = template
        } else if searchQuery.hasSuffix(" ") {
            searchQuery += template
        } else {
            searchQuery += " " + template
        }
        focusedField = .search
        isSearchOperatorsPopoverPresented = false
    }

    private var palette: SnipVaneMonochromePalette {
        SnipVaneMonochromePalette(colorScheme: colorScheme)
    }

    private var searchPlaceholderText: String {
        if let shortcut = shortcuts.shortcut(for: .focusSearch) {
            return "Search snippets… (AND, OR, -, \"phrase\", tag:, match: — \(shortcut.displayString))"
        }
        return "Search snippets… (AND, OR, -, \"phrase\", tag:, match:)"
    }

    private var searchBarSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField(searchPlaceholderText, text: $searchQuery)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(palette.outline, lineWidth: 1)
                    )
                    .focused($focusedField, equals: .search)
                    .onExitCommand {
                        if !searchQuery.isEmpty {
                            searchQuery = ""
                        }
                    }
                if !searchQuery.isEmpty {
                    Text("\(filteredEntries.count)/\(model.entries.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.ink)
                    }
                    .buttonStyle(.borderless)
                    .help("Clear search (Esc)")
                    .accessibilityLabel("Clear search query")
                }
                Button {
                    isSearchOperatorsPopoverPresented.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(palette.ink)
                }
                .buttonStyle(.borderless)
                .help("Master Search Operators & Commands Reference")
                .accessibilityLabel("Show master search operators")
                .popover(isPresented: $isSearchOperatorsPopoverPresented, arrowEdge: .bottom) {
                    searchOperatorsPopover
                }
            }
            if let firstNotice = parsedSearchQuery.unsupportedNotices.first {
                Text(firstNotice)
                    .font(.caption2)
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(palette.strongOutline, lineWidth: 1)
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var searchOperatorsPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Master Search Operators")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("Full Guide") {
                    isSearchOperatorsPopoverPresented = false
                    helpLegalTab = .help
                    isHelpLegalPresented = true
                }
                .buttonStyle(.link)
                .tint(palette.accentBlue)
                .font(.caption)
            }
            Text("Click any operator to insert it into Search. Precedence: ( ) → - / NOT → AND → OR / |")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(SnippetSearchOperatorCatalog.categoryOrder, id: \.self) { category in
                        searchOperatorCategorySection(category)
                    }
                }
            }
            .frame(width: 400, height: 340)
        }
        .padding(12)
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .preferredColorScheme(appearance.preference.preferredColorScheme)
    }

    @ViewBuilder
    private func searchOperatorCategorySection(_ category: String) -> some View {
        let items = SnippetSearchOperatorCatalog.operators.filter { $0.category == category }
        if !items.isEmpty {
            Text(category)
                .font(.caption.bold())
                .foregroundStyle(palette.ink)
            ForEach(items) { item in
                searchOperatorRowButton(item)
            }
        }
    }

    private func searchOperatorRowButton(_ item: SnippetSearchOperatorHelpEntry) -> some View {
        Button {
            insertSearchOperatorTemplate(item.insertTemplate)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.syntax)
                    .font(.system(.caption, design: .monospaced).bold())
                    .foregroundStyle(palette.ink)
                Text("\(item.behavior) Example: \(item.example)")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(palette.outline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Status Header
            HStack(spacing: 12) {
#if MAC_APP_STORE
                Image(systemName: "checkmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(palette.statusGreen)
#else
                Image(systemName: expander.isTapRunning && !expander.isPaused ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                    .font(.title2)
                    .foregroundStyle(expander.isTapRunning && !expander.isPaused ? palette.statusGreen : palette.ink)
#endif
                VStack(alignment: .leading, spacing: 2) {
                    Text("SnipVane")
                        .font(.title3.bold())
                        .foregroundStyle(palette.ink)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
#if !MAC_APP_STORE
                if !expander.isAccessibilityTrusted {
                    Button("Enable Global Expansion…") {
                        expander.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accentBlue)
                }
                Button(expander.isPaused ? "Resume" : "Pause") {
                    expander.setPaused(!expander.isPaused)
                }
                .buttonStyle(.bordered)
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .pauseOrResumeExpansion))
                Button("Refresh") {
                    expander.refreshSystemStatus()
                }
                .buttonStyle(.bordered)
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .refreshSystemStatus))
#endif
                Button {
                    helpLegalTab = .help
                    isHelpLegalPresented = true
                } label: {
                    Label("Help & Legal", systemImage: "questionmark.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Open Help, Privacy, and Legal information")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(palette.canvas)

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 1)

            HSplitView {
                // Left Pane: Snippet Creator + List
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox(model.editingEntryID == nil ? "New Snippet" : "Edit Snippet") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Trigger (e.g. ;sig, ;date, ;meet)", text: $model.triggerDraft)
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(palette.canvas, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(palette.outline, lineWidth: 1)
                                )
                                .focused($focusedField, equals: .trigger)
                            ZStack(alignment: .topLeading) {
                                TextEditor(text: $model.replacementDraft)
                                    .font(.system(.body, design: .monospaced))
                                    .scrollContentBackground(.hidden)
                                    .foregroundStyle(palette.ink)
                                    .background(palette.canvas)
                                    .frame(minHeight: 72, maxHeight: 112)
                                    .padding(4)
                                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(palette.outline, lineWidth: 1)
                                    )
                                if model.replacementDraft.isEmpty {
                                    Text("Replacement phrase (multi-line supported; {{date}}, {{time}}, {{clipboard}}, $|)")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 9)
                                        .allowsHitTesting(false)
                                }
                            }
                            HStack(spacing: 8) {
                                Picker("Match", selection: $model.boundaryDraft) {
                                    Text("Word Boundary (Space)").tag(AppleTriggerBoundary.wordBoundary)
                                    Text("Delimiter (After Space)").tag(AppleTriggerBoundary.delimiter)
                                    Text("Immediate (Anywhere)").tag(AppleTriggerBoundary.immediate)
                                }
                                .pickerStyle(.menu)
                                .frame(maxWidth: 215)
                                Button {
                                    helpLegalTab = .help
                                    isHelpLegalPresented = true
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("Learn the difference between Word Boundary, Delimiter, and Immediate")
                                .accessibilityLabel("Open Match Modes guide in Help and Macros")
                                Picker("Case", selection: $model.caseModeDraft) {
                                    Text("Exact").tag(AppleCaseMode.exact)
                                    Text("Ignore Case").tag(AppleCaseMode.caseInsensitive)
                                    Text("Match Case").tag(AppleCaseMode.propagateCase)
                                }
                                .pickerStyle(.menu)
                                .frame(maxWidth: 155)
                            }
                            Text(HelpAndLegalView.shortMatchHint(for: model.boundaryDraft))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button(model.editingEntryID == nil ? "Save Snippet" : "Update Snippet") {
                                    model.saveDraftSnippet()
                                    testEngine.loadEntries(model.entries)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.accentBlue)
                                if model.editingEntryID != nil {
                                    Button("Cancel Edit") {
                                        model.cancelEditing()
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Spacer()
                                Text("\(model.entries.count) active")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                            }
                        }
                        .padding(4)
                    }

                    searchBarSection

                    List {
                        ForEach(filteredEntries) { entry in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.trigger)
                                            .font(.system(.headline, design: .monospaced))
                                            .foregroundStyle(palette.ink)
                                        Text(boundaryBadgeText(entry.boundary))
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(palette.surface, in: Capsule())
                                            .overlay(
                                                Capsule()
                                                    .stroke(palette.outline, lineWidth: 1)
                                            )
                                            .foregroundStyle(palette.ink)
                                    }
                                    Text(entry.replacement)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Button("Copy") {
                                    model.expandAndCopySnippet(trigger: entry.trigger)
                                }
                                .buttonStyle(.bordered)
                                Button {
                                    model.beginEditing(entry)
                                    focusedField = .trigger
                                } label: {
                                    Image(systemName: "pencil")
                                        .foregroundStyle(palette.ink)
                                }
                                .buttonStyle(.borderless)
                                .help("Edit snippet")
                                .accessibilityLabel("Edit snippet \(entry.trigger)")
                                Button {
                                    if let fileURL = model.markdownFileURL(for: entry.id) {
                                        NSWorkspace.shared.open(fileURL)
                                    }
                                } label: {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(palette.ink)
                                }
                                .buttonStyle(.borderless)
                                .help("Open .md file in default editor")
                                .accessibilityLabel("Open Markdown file for \(entry.trigger)")
                                Button {
                                    model.deleteEntry(id: entry.id)
                                    testEngine.loadEntries(model.entries)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(palette.ink)
                                }
                                .buttonStyle(.borderless)
                                .help("Move snippet to Trash")
                                .accessibilityLabel("Delete snippet \(entry.trigger)")
                            }
                            .padding(.vertical, 3)
                            .listRowBackground(palette.canvas)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(palette.outline, lineWidth: 1)
                    )
                    .listStyle(.inset(alternatesRowBackgrounds: false))
                }
                .padding(14)
                .frame(minWidth: 380)
                .background(palette.canvas)

                // Right Pane: Interactive Test Pad + System Export + Privacy
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox("Live Test Pad (Supports Word Boundary, Immediate, Delimiter & Backspace Undo)") {
                        VStack(alignment: .leading, spacing: 8) {
                            LiveTestPadTextView(text: $testPadText, engine: testEngine, colorScheme: colorScheme)
                                .frame(minHeight: 140)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(palette.outline, lineWidth: 1)
                                )
                            HStack {
#if MAC_APP_STORE
                                Text("Works completely offline inside App Sandbox with live macro expansion.")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
#else
                                Text("Works immediately offline even before granting Accessibility.")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
#endif
                                Spacer()
                                Button("Clear") {
                                    testPadText = ""
                                    testEngine.resetContext()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(4)
                    }

                    GroupBox("Snippets Folder (Markdown Files)") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.snippetsFolderPath)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(palette.ink)
                                .textSelection(.enabled)
                                .lineLimit(2)
                            HStack(spacing: 8) {
                                Button("Change Folder…") {
                                    chooseSnippetsFolder()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.accentBlue)
                                Button("Reveal in Finder") {
                                    if let url = model.markdownStore?.folderURL {
                                        if FileManager.default.fileExists(atPath: url.path) {
                                            NSWorkspace.shared.activateFileViewerSelecting([url])
                                        } else {
                                            model.statusMessage = "\(url.path) does not exist."
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                Spacer()
                            }
                            Text("Each snippet is saved as an individual .md file. Adding or editing any .md file in this folder automatically updates SnipVane.")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .padding(4)
                    }

                    GroupBox("App Settings, System Integration & Privacy") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Toggle("Dark Mode", isOn: Binding(
                                    get: { appearance.isDarkModeActive(systemColorScheme: colorScheme) },
                                    set: { appearance.setDarkModeEnabled($0) }
                                ))
                                .accessibilityLabel("Toggle Dark Mode using macOS light and dark colour schemes")
                                Spacer()
                                if appearance.preference != .system {
                                    Button("Match System") {
                                        appearance.setPreference(.system)
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.caption)
                                    .foregroundStyle(palette.accentBlue)
                                } else {
                                    Text("Matching macOS")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                }
                            }

                            HStack {
                                Text("Shortcut Keys")
                                    .font(.callout)
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                Button("Customize…") {
                                    isShortcutSettingsPresented = true
                                }
                                .buttonStyle(.bordered)
                            }

                            Toggle("Launch SnipVane at Login", isOn: Binding(
                                get: { launchAtLoginEnabled },
                                set: { updateLaunchAtLogin($0) }
                            ))

                            Rectangle()
                                .fill(palette.dividerColor)
                                .frame(height: 1)

                            Text(model.statusMessage)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)

                            if !expander.lastExpansionNotice.isEmpty {
                                Text(expander.lastExpansionNotice)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                            }

                            HStack {
                                Spacer()
                                Button {
                                    model.isDeleteConfirmPresented = true
                                } label: {
                                    Text("Delete All Local Snippets & Cache")
                                        .font(.callout.bold())
                                        .foregroundStyle(palette.ink)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(palette.strongOutline, lineWidth: 1.25)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(4)
                    }

                    Spacer()
                }
                .padding(14)
                .frame(minWidth: 320)
                .background(palette.canvas)
            }
        }
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .tint(palette.accentBlue)
        .groupBoxStyle(SnipVaneMonochromeGroupBoxStyle(colorScheme: colorScheme))
        .onAppear {
            testEngine.loadEntries(model.entries)
            expander.refreshSystemStatus()
        }
        .onChange(of: model.entries) { _, updated in
            testEngine.loadEntries(updated)
        }
        .background {
            Group {
                Button("") { focusedField = .trigger }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .focusNewSnippetTrigger))
                Button("") { focusedField = .search }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .focusSearch))
                Button("") { searchQuery = "" }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .clearSearch))
                Button("") { isSearchOperatorsPopoverPresented.toggle() }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .toggleMasterSearchOperators))
                Button("") {
                    model.saveDraftSnippet()
                    testEngine.loadEntries(model.entries)
                }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .saveOrUpdateSnippet))
                Button("") {
                    testPadText = ""
                    testEngine.resetContext()
                }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .clearLiveTestPad))
                Button("") { chooseSnippetsFolder() }
                    .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .changeSnippetsFolder))
                Button("") {
                    if let url = model.markdownStore?.folderURL, FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .revealSnippetsFolder))
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
        .sheet(isPresented: $isHelpLegalPresented) {
            HelpAndLegalView(
                model: model,
                expander: expander,
                shortcuts: shortcuts,
                selectedTab: $helpLegalTab,
                onOpenShortcutSettings: {
                    isHelpLegalPresented = false
                    isShortcutSettingsPresented = true
                },
                onDismiss: { isHelpLegalPresented = false }
            )
            .preferredColorScheme(appearance.preference.preferredColorScheme)
        }
        .sheet(isPresented: $isShortcutSettingsPresented) {
            ShortcutKeysSettingsView(
                shortcuts: shortcuts,
                onDismiss: { isShortcutSettingsPresented = false }
            )
            .preferredColorScheme(appearance.preference.preferredColorScheme)
        }
        .alert("Delete All Local Snippets & Cache?", isPresented: $model.isDeleteConfirmPresented) {
            Button("Continue…", role: .destructive) {
                deleteConfirmationInput = ""
                isSecondDeleteConfirmPresented = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete all .md snippet files in \(model.snippetsFolderPath), clear the local cache, and remove any stored Keychain items. You will be asked to confirm in a second step.")
        }
        .sheet(isPresented: $isSecondDeleteConfirmPresented) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.ink)
                    Text("Final Confirmation Required")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                }

                Text("Type \"Delete\" (case sensitive) below to permanently execute Delete All Local Snippets & Cache. All .md files in your selected SnipVane folder and local cache will be erased and cannot be undone.")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                Text(model.snippetsFolderPath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(palette.outline, lineWidth: 1)
                    )

                TextField("Type Delete (case sensitive)", text: $deleteConfirmationInput)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(palette.outline, lineWidth: 1)
                    )

                HStack {
                    Button("Cancel") {
                        deleteConfirmationInput = ""
                        isSecondDeleteConfirmPresented = false
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button {
                        guard deleteConfirmationInput == "Delete" else { return }
                        model.deleteAccountAndSyncedData()
                        testEngine.loadEntries([])
                        deleteConfirmationInput = ""
                        isSecondDeleteConfirmPresented = false
                    } label: {
                        Text("Delete All Local Snippets & Cache")
                            .font(.callout.bold())
                            .foregroundStyle(deleteConfirmationInput == "Delete" ? palette.canvas : palette.secondaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                deleteConfirmationInput == "Delete" ? palette.ink : palette.surface,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(palette.strongOutline, lineWidth: 1.25)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(deleteConfirmationInput != "Delete")
                }
            }
            .padding(20)
            .frame(width: 460)
            .background(palette.canvas)
            .foregroundStyle(palette.ink)
            .tint(palette.accentBlue)
            .preferredColorScheme(appearance.preference.preferredColorScheme)
        }
    }

    private func boundaryBadgeText(_ boundary: AppleTriggerBoundary) -> String {
        switch boundary {
        case .wordBoundary: "Word"
        case .delimiter: "Delimiter"
        case .immediate: "Immediate"
        }
    }

    private var statusSubtitle: String {
#if MAC_APP_STORE
        return "Local-First Markdown Vault ready — App Sandbox compliant & offline"
#else
        if expander.isSecureInputActive {
            return "Password / Secure Input detected — expansion paused automatically"
        }
        if expander.isPaused {
            return "Paused — local vault & Test Pad remain available"
        }
        if expander.isTapRunning {
            return "Global macOS expansion active (password-field protected)"
        }
        return "Local-First Vault ready — grant Accessibility in System Settings for system-wide expansion"
#endif
    }

    private func chooseSnippetsFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose SnipVane Snippets Folder"
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let currentURL = model.markdownStore?.folderURL {
            panel.directoryURL = currentURL
        }
        if panel.runModal() == .OK, let selectedURL = panel.url {
            model.changeSnippetsFolder(to: selectedURL)
            folderWatcher.restartWatching()
        }
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        let loginItem = SMAppService.mainApp
        do {
            if enabled {
                try loginItem.register()
                model.statusMessage = loginItem.status == .requiresApproval
                    ? "To launch SnipVane at login, allow it in System Settings → General → Login Items."
                    : "Enabled Launch at Login."
            } else {
                try loginItem.unregister()
                model.statusMessage = "Disabled Launch at Login."
            }
        } catch {
            model.statusMessage = "Launch at Login requires running SnipVane from Applications: \(error.localizedDescription)"
        }
        launchAtLoginEnabled = loginItem.status == .enabled
    }
}

/// Native AppKit `NSTextView` wrapper for the Live Test Pad that intercepts `insertText`,
/// `insertNewline`, `insertTab`, and `deleteBackward` BEFORE `NSTextStorage` mutates, eliminating
/// SwiftUI `TextEditor.onChange` re-entrancy bugs (such as trailing trigger characters in
/// `Immediate`/`Delimiter` modes and double spaces in `Word Boundary` mode), while supporting
/// mid-document expansion, `$|` cursor placement, and single-Backspace undo.
private struct LiveTestPadTextView: NSViewRepresentable {
    @Binding var text: String
    let engine: CompactKeyboardEngine
    let colorScheme: ColorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let palette = SnipVaneMonochromePalette(colorScheme: colorScheme)
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = palette.nsCanvasColor

        let textView = TestPadNSTextView()
        textView.engine = engine
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textColor = palette.nsInkColor
        textView.insertionPointColor = palette.nsInkColor
        textView.backgroundColor = palette.nsCanvasColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let palette = SnipVaneMonochromePalette(colorScheme: colorScheme)
        scrollView.backgroundColor = palette.nsCanvasColor
        guard let textView = scrollView.documentView as? TestPadNSTextView else { return }
        textView.engine = engine
        textView.textColor = palette.nsInkColor
        textView.insertionPointColor = palette.nsInkColor
        textView.backgroundColor = palette.nsCanvasColor
        if textView.string != text {
            textView.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if text.wrappedValue != tv.string {
                text.wrappedValue = tv.string
            }
        }
    }
}

final class TestPadNSTextView: NSTextView {
    var engine: CompactKeyboardEngine?
    var clipboardText: () -> String? = { NSPasteboard.general.textForMacros }

    override func insertNewline(_ sender: Any?) {
        if handleSingleCharacter("\n") {
            return
        }
        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        if handleSingleCharacter("\t") {
            return
        }
        super.insertTab(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText(), selectedRange().length == 0, let engine {
            // The caret can have been moved in many ways, and undo only fits the place where the expansion was typed.
            syncEngineWithTextBeforeCaret()
            if let undo = engine.processBackspace(), textAfterCaret.hasPrefix(undo.textAfterCaret) {
                applyReplacement(
                    priorCharacterDeleteCount: undo.fullInsertedCount - undo.textAfterCaret.count,
                    textAfterCaret: undo.textAfterCaret,
                    insertText: undo.restoreText,
                    cursorBackCharacters: 0
                )
                return
            }
        }
        super.deleteBackward(sender)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let str: String? = switch string {
        case let s as String: s
        case let attr as NSAttributedString: attr.string
        default: nil
        }

        if !hasMarkedText(),
           let str,
           str.count == 1,
           let ch = str.first,
           selectedRange().length == 0,
           handleSingleCharacter(ch)
        {
            return
        }

        if let str, str.count > 1 {
            super.insertText(string, replacementRange: replacementRange)
            syncEngineWithTextBeforeCaret()
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    private var textAfterCaret: String {
        (string as NSString).substring(from: selectedRange().location)
    }

    private func syncEngineWithTextBeforeCaret() {
        guard let engine else { return }
        let current = self.string
        let sel = selectedRange()
        guard let caretRange = Range(NSRange(location: sel.location, length: 0), in: current) else {
            return
        }
        let prefix = String(current[..<caretRange.lowerBound].suffix(CompactKeyboardEngine.maxBufferCharacters))
        engine.syncContextBeforeCursor(prefix)
    }

    private func handleSingleCharacter(_ ch: Character) -> Bool {
        guard let engine else { return false }
        syncEngineWithTextBeforeCaret()
        guard let action = try? engine.processCharacter(ch, context: .current(), clipboard: clipboardText) else {
            return false
        }
        let priorDelete = max(0, action.deleteCharacters - 1)
        applyReplacement(
            priorCharacterDeleteCount: priorDelete,
            insertText: action.insertText,
            cursorBackCharacters: action.cursorBackCharacters
        )
        return true
    }

    private func applyReplacement(
        priorCharacterDeleteCount: Int,
        textAfterCaret: String = "",
        insertText: String,
        cursorBackCharacters: Int
    ) {
        let current = self.string
        let sel = selectedRange()
        guard let caretRange = Range(NSRange(location: sel.location, length: 0), in: current) else {
            return
        }
        let caretIdx = caretRange.lowerBound
        var startIdx = caretIdx
        for _ in 0..<priorCharacterDeleteCount where startIdx > current.startIndex {
            startIdx = current.index(before: startIdx)
        }
        var targetNSRange = NSRange(startIdx..<caretIdx, in: current)
        targetNSRange.length += textAfterCaret.utf16.count
        guard shouldChangeText(in: targetNSRange, replacementString: insertText) else {
            return
        }
        textStorage?.replaceCharacters(in: targetNSRange, with: insertText)
        didChangeText()

        var cursorIdx = insertText.endIndex
        for _ in 0..<cursorBackCharacters where cursorIdx > insertText.startIndex {
            cursorIdx = insertText.index(before: cursorIdx)
        }
        let prefixUTF16 = insertText[..<cursorIdx].utf16.count
        setSelectedRange(NSRange(location: targetNSRange.location + prefixUTF16, length: 0))
    }
}
#endif
