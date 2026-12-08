#if os(macOS)
import AppKit
import ServiceManagement
import SwiftUI
import TextExpanderAppleCore
import TextExpanderAppleUI

@main
struct SnipVaneMacApp: App {
    @StateObject private var vaultModel: AppleVaultViewModel
    @StateObject private var expander: GlobalMacExpander
    @StateObject private var folderWatcher: MarkdownFolderWatcher
    @State private var isHelpLegalPresented: Bool = false
    @State private var helpLegalTab: HelpLegalTab = .help

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let vaultDir = appSupport.appendingPathComponent("SnipVane", isDirectory: true)
        let appGroupStore = AppGroupIndexStore(containerURL: vaultDir)

        let snippetsFolder = MarkdownSnippetStore.resolvedInitialFolderURL()
        let mdStore = MarkdownSnippetStore(folderURL: snippetsFolder)
        let model = AppleVaultViewModel(
            keychain: AppleKeychainBacking(),
            appGroupStore: appGroupStore,
            markdownStore: mdStore
        )
        _vaultModel = StateObject(wrappedValue: model)
        _expander = StateObject(wrappedValue: GlobalMacExpander(engine: model.engine))
        _folderWatcher = StateObject(wrappedValue: MarkdownFolderWatcher(store: mdStore) {
            model.reloadFromMarkdownFolder()
        })
    }

    var body: some Scene {
        WindowGroup("SnipVane") {
            SnipVaneMainView(
                model: vaultModel,
                expander: expander,
                folderWatcher: folderWatcher,
                isHelpLegalPresented: $isHelpLegalPresented,
                helpLegalTab: $helpLegalTab
            )
            .frame(minWidth: 800, minHeight: 620)
        }
        .defaultSize(width: 900, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About SnipVane") {
                    helpLegalTab = .about
                    isHelpLegalPresented = true
                }
            }
            CommandGroup(replacing: .help) {
                Button("SnipVane Help & Macros") {
                    helpLegalTab = .help
                    isHelpLegalPresented = true
                }
                .keyboardShortcut("?", modifiers: .command)
                Button("Privacy & Security Notice") {
                    helpLegalTab = .privacy
                    isHelpLegalPresented = true
                }
                Button("Legal, Trademark & Licenses") {
                    helpLegalTab = .legal
                    isHelpLegalPresented = true
                }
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
                Button("Help, Privacy & Legal…") {
                    helpLegalTab = .help
                    isHelpLegalPresented = true
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                Divider()
                Button("Quit SnipVane") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(6)
        }
    }
}

private enum MainFocusField: Hashable {
    case trigger
    case search
}

private struct SnipVaneMainView: View {
    @ObservedObject var model: AppleVaultViewModel
    @ObservedObject var expander: GlobalMacExpander
    @ObservedObject var folderWatcher: MarkdownFolderWatcher
    @Binding var isHelpLegalPresented: Bool
    @Binding var helpLegalTab: HelpLegalTab
    @FocusState private var focusedField: MainFocusField?
    @State private var searchQuery: String = ""
    @State private var testPadText: String = ""
    @State private var testEngine = CompactKeyboardEngine()
    @State private var isSecondDeleteConfirmPresented: Bool = false
    @State private var deleteConfirmationInput: String = ""
    @State private var launchAtLoginEnabled: Bool = (SMAppService.mainApp.status == .enabled)

    private var filteredEntries: [CompactIndexEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return model.entries }
        return model.entries.filter {
            $0.trigger.lowercased().contains(q) || $0.replacement.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Status Header
            HStack(spacing: 12) {
#if MAC_APP_STORE
                Image(systemName: "checkmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
#else
                Image(systemName: expander.isTapRunning && !expander.isPaused ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                    .font(.title2)
                    .foregroundStyle(expander.isTapRunning && !expander.isPaused ? .green : .orange)
#endif
                VStack(alignment: .leading, spacing: 2) {
                    Text("SnipVane")
                        .font(.title3.bold())
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
#if !MAC_APP_STORE
                if !expander.isAccessibilityTrusted {
                    Button("Enable Global Expansion…") {
                        expander.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button(expander.isPaused ? "Resume" : "Pause") {
                    expander.setPaused(!expander.isPaused)
                }
                .buttonStyle(.bordered)
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Refresh") {
                    expander.refreshSystemStatus()
                }
                .buttonStyle(.bordered)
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
            .background(.bar)

            Divider()

            HSplitView {
                // Left Pane: Snippet Creator + List
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox(model.editingEntryID == nil ? "New Snippet" : "Edit Snippet") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Trigger (e.g. ;sig, ;date, ;meet)", text: $model.triggerDraft)
                                .textFieldStyle(.roundedBorder)
                                .focused($focusedField, equals: .trigger)
                            ZStack(alignment: .topLeading) {
                                TextEditor(text: $model.replacementDraft)
                                    .font(.system(.body, design: .monospaced))
                                    .frame(minHeight: 72, maxHeight: 112)
                                    .padding(4)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(.separator, lineWidth: 1)
                                    )
                                if model.replacementDraft.isEmpty {
                                    Text("Replacement phrase (multi-line supported; {{date}}, {{time}}, {{clipboard}}, $|)")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 9)
                                        .allowsHitTesting(false)
                                }
                            }
                            HStack(spacing: 10) {
                                Picker("Match", selection: $model.boundaryDraft) {
                                    Text("Word Boundary").tag(AppleTriggerBoundary.wordBoundary)
                                    Text("Immediate").tag(AppleTriggerBoundary.immediate)
                                    Text("Delimiter").tag(AppleTriggerBoundary.delimiter)
                                }
                                .pickerStyle(.menu)
                                .frame(maxWidth: 185)
                                Picker("Case", selection: $model.caseModeDraft) {
                                    Text("Exact").tag(AppleCaseMode.exact)
                                    Text("Ignore Case").tag(AppleCaseMode.caseInsensitive)
                                    Text("Match Case").tag(AppleCaseMode.propagateCase)
                                }
                                .pickerStyle(.menu)
                                .frame(maxWidth: 165)
                            }
                            HStack {
                                Button(model.editingEntryID == nil ? "Save Snippet" : "Update Snippet") {
                                    model.saveDraftSnippet()
                                    testEngine.loadEntries(model.entries)
                                }
                                .buttonStyle(.borderedProminent)
                                if model.editingEntryID != nil {
                                    Button("Cancel Edit") {
                                        model.cancelEditing()
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Spacer()
                                Text("\(model.entries.count) active")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(6)
                    }

                    TextField("Search snippets… (⌘F)", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .search)

                    List {
                        ForEach(filteredEntries) { entry in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.trigger)
                                        .font(.system(.headline, design: .monospaced))
                                    Text(entry.replacement)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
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
                                }
                                .buttonStyle(.borderless)
                                .help("Open .md file in default editor")
                                .accessibilityLabel("Open Markdown file for \(entry.trigger)")
                                Button(role: .destructive) {
                                    model.deleteEntry(id: entry.id)
                                    testEngine.loadEntries(model.entries)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("Delete snippet")
                                .accessibilityLabel("Delete snippet \(entry.trigger)")
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
                .padding(14)
                .frame(minWidth: 380)

                // Right Pane: Interactive Test Pad + System Export + Privacy
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox("Live Test Pad (Supports Word Boundary, Immediate, Delimiter & Backspace Undo)") {
                        VStack(alignment: .leading, spacing: 8) {
                            LiveTestPadTextView(text: $testPadText, engine: testEngine)
                                .frame(minHeight: 140)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(.separator, lineWidth: 1)
                                )
                            HStack {
#if MAC_APP_STORE
                                Text("Works completely offline inside App Sandbox with live macro expansion.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
#else
                                Text("Works immediately offline even before granting Accessibility.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
#endif
                                Spacer()
                                Button("Clear") {
                                    testPadText = ""
                                    testEngine.resetContext()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(6)
                    }

                    GroupBox("Snippets Folder (Markdown Files)") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.snippetsFolderPath)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(2)
                            HStack(spacing: 8) {
                                Button("Change Folder…") {
                                    chooseSnippetsFolder()
                                }
                                .buttonStyle(.borderedProminent)
                                Button("Reveal in Finder") {
                                    if let url = model.markdownStore?.folderURL {
                                        try? model.markdownStore?.ensureFolderExists()
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                }
                                .buttonStyle(.bordered)
                                Spacer()
                            }
                            Text("Each snippet is saved as an individual .md file. Adding or editing any .md file in this folder automatically updates SnipVane.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(6)
                    }

                    GroupBox("macOS System Integration & Privacy") {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("Launch SnipVane at Login", isOn: $launchAtLoginEnabled)
                                .onChange(of: launchAtLoginEnabled) { _, enabled in
                                    updateLaunchAtLogin(enabled)
                                }

                            Divider()

                            Text(model.statusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if !expander.lastExpansionNotice.isEmpty {
                                Text(expander.lastExpansionNotice)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            HStack {
                                Spacer()
                                Button("Delete All Local Snippets & Cache", role: .destructive) {
                                    model.isDeleteConfirmPresented = true
                                }
                            }
                        }
                        .padding(6)
                    }

                    Spacer()
                }
                .padding(14)
                .frame(minWidth: 320)
            }
        }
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
                    .keyboardShortcut("n", modifiers: .command)
                Button("") { focusedField = .search }
                    .keyboardShortcut("f", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
        .sheet(isPresented: $isHelpLegalPresented) {
            HelpAndLegalView(
                model: model,
                expander: expander,
                selectedTab: $helpLegalTab,
                onDismiss: { isHelpLegalPresented = false }
            )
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
                        .foregroundStyle(.red)
                    Text("Final Confirmation Required")
                        .font(.headline)
                }

                Text("Type \"Delete\" (case sensitive) below to permanently execute Delete All Local Snippets & Cache. All .md files in your selected SnipVane folder and local cache will be erased and cannot be undone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(model.snippetsFolderPath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))

                TextField("Type Delete (case sensitive)", text: $deleteConfirmationInput)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Button("Cancel") {
                        deleteConfirmationInput = ""
                        isSecondDeleteConfirmPresented = false
                    }
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button("Delete All Local Snippets & Cache", role: .destructive) {
                        guard deleteConfirmationInput == "Delete" else { return }
                        model.deleteAccountAndSyncedData()
                        testEngine.loadEntries([])
                        deleteConfirmationInput = ""
                        isSecondDeleteConfirmPresented = false
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(deleteConfirmationInput != "Delete")
                }
            }
            .padding(20)
            .frame(width: 460)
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
        do {
            if enabled {
                try SMAppService.mainApp.register()
                model.statusMessage = "Enabled Launch at Login."
            } else {
                try SMAppService.mainApp.unregister()
                model.statusMessage = "Disabled Launch at Login."
            }
        } catch {
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            model.statusMessage = "Launch at Login requires running SnipVane from Applications: \(error.localizedDescription)"
        }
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

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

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
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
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
        guard let textView = scrollView.documentView as? TestPadNSTextView else { return }
        textView.engine = engine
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

private final class TestPadNSTextView: NSTextView {
    var engine: CompactKeyboardEngine?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        syncEngineWithTextBeforeCaret()
    }

    override func doCommand(by selector: Selector) {
        super.doCommand(by: selector)
        if selector == #selector(moveLeft(_:))
            || selector == #selector(moveRight(_:))
            || selector == #selector(moveUp(_:))
            || selector == #selector(moveDown(_:))
            || selector == #selector(moveToBeginningOfLine(_:))
            || selector == #selector(moveToEndOfLine(_:))
            || selector == #selector(cancelOperation(_:))
        {
            syncEngineWithTextBeforeCaret()
        }
    }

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
        let sel = selectedRange()
        if !hasMarkedText(), sel.length == 0, let engine, let undo = engine.processBackspace() {
            applyReplacement(
                priorCharacterDeleteCount: undo.fullInsertedCount,
                insertText: undo.restoreText,
                cursorBackCharacters: 0
            )
            return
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
        let clipboard = NSPasteboard.general.string(forType: .string)
        let context = AppleMacroContext.current(clipboardText: clipboard)
        guard let action = try? engine.processCharacter(ch, context: context) else {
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
        let targetNSRange = NSRange(startIdx..<caretIdx, in: current)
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
