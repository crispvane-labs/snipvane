#if canImport(SwiftUI)
import Combine
import Foundation
import SwiftUI
import TextExpanderAppleCore
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Local-first SwiftUI observable model obeying App Store Guideline 4.8 (zero upfront login wall)
/// and Guideline 5.1.1(v) (one-tap key + App Group wipe), exporting atomic `TXPX` indices
/// for low-RAM offline keyboard extensions.
@MainActor
public final class AppleVaultViewModel: ObservableObject {
    @Published public private(set) var entries: [CompactIndexEntry] = []
    @Published public var triggerDraft: String = ""
    @Published public var replacementDraft: String = ""
    @Published public var boundaryDraft: AppleTriggerBoundary = .wordBoundary
    @Published public var caseModeDraft: AppleCaseMode = .exact
    @Published public private(set) var editingEntryID: UUID? = nil
    @Published public var oauthClientID: String = ""
    @Published public var syncPassphrase: String = ""
    @Published public var statusMessage: String = "Local-First Vault active (offline keyboard ready)"
    @Published public var isDeleteConfirmPresented: Bool = false
    @Published public private(set) var snippetsFolderPath: String = ""

    public let engine = CompactKeyboardEngine()
    private let keychain: any KeychainBacking
    private let appGroupStore: AppGroupIndexStore
    public let markdownStore: MarkdownSnippetStore?

    public init(
        keychain: any KeychainBacking = AppleKeychainBacking(),
        appGroupStore: AppGroupIndexStore = AppGroupIndexStore(
            containerURL: FileManager.default.temporaryDirectory.appendingPathComponent("txp-apple-group")
        ),
        markdownStore: MarkdownSnippetStore? = nil
    ) {
        self.keychain = keychain
        self.appGroupStore = appGroupStore
        self.markdownStore = markdownStore

        if let mdStore = markdownStore {
            snippetsFolderPath = mdStore.folderURL.path
            try? mdStore.ensureFolderExists()
            if let mdEntries = try? mdStore.loadEntries(), !mdEntries.isEmpty {
                entries = mdEntries
            } else {
                let starters = [
                    CompactIndexEntry(trigger: ";date", replacement: "Today is {{date}}"),
                    CompactIndexEntry(trigger: ";meet", replacement: "Notes {{date}}:\n- $|"),
                ]
                try? mdStore.saveAllEntries(starters)
                entries = (try? mdStore.loadEntries()) ?? starters
            }
            statusMessage = "Loaded \(entries.count) Markdown snippet(s) from \(mdStore.folderURL.lastPathComponent)."
        } else if let stored = try? appGroupStore.loadEntries(), !stored.isEmpty {
            entries = stored
        } else {
            entries = [
                CompactIndexEntry(trigger: ";date", replacement: "Today is {{date}}"),
                CompactIndexEntry(trigger: ";meet", replacement: "Notes {{date}}:\n- $|"),
            ]
        }
        engine.loadEntries(entries)
    }

    public func beginEditing(_ entry: CompactIndexEntry) {
        editingEntryID = entry.id
        triggerDraft = entry.trigger
        replacementDraft = entry.replacement
        boundaryDraft = entry.boundary
        caseModeDraft = entry.caseMode
        statusMessage = "Editing \(entry.trigger)…"
    }

    public func cancelEditing() {
        editingEntryID = nil
        triggerDraft = ""
        replacementDraft = ""
        boundaryDraft = .wordBoundary
        caseModeDraft = .exact
        statusMessage = "Cancelled editing."
    }

    public func markdownFileURL(for id: UUID) -> URL? {
        markdownStore?.fileURL(for: id)
    }

    public func saveDraftSnippet() {
        let cleanTrigger = triggerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTrigger.isEmpty, !replacementDraft.isEmpty else {
            statusMessage = "Enter both a trigger keyword and replacement phrase."
            return
        }
        let existingSameTrigger = entries.first { $0.trigger == cleanTrigger }
        let targetID = editingEntryID ?? existingSameTrigger?.id ?? UUID()
        let wasEditing = (editingEntryID != nil || existingSameTrigger != nil)
        let newEntry = CompactIndexEntry(
            id: targetID,
            trigger: cleanTrigger,
            replacement: replacementDraft,
            boundary: boundaryDraft,
            caseMode: caseModeDraft
        )
        if let mdStore = markdownStore {
            do {
                let fileURL = try mdStore.saveEntry(newEntry)
                entries = (try? mdStore.loadEntries()) ?? (entries + [newEntry])
                engine.loadEntries(entries)
                editingEntryID = nil
                triggerDraft = ""
                replacementDraft = ""
                boundaryDraft = .wordBoundary
                caseModeDraft = .exact
                try? appGroupStore.writeEntries(entries)
                statusMessage = wasEditing
                    ? "Updated \(fileURL.lastPathComponent) in \(mdStore.folderURL.lastPathComponent)."
                    : "Saved \(fileURL.lastPathComponent) in \(mdStore.folderURL.lastPathComponent)."
                return
            } catch {
                statusMessage = "Failed saving Markdown snippet: \(error)"
                return
            }
        }
        entries.removeAll { $0.id == targetID }
        entries.append(newEntry)
        entries.sort { $0.trigger < $1.trigger }
        engine.loadEntries(entries)
        editingEntryID = nil
        triggerDraft = ""
        replacementDraft = ""
        boundaryDraft = .wordBoundary
        caseModeDraft = .exact
        exportCompactIndexToAppGroup()
    }

    public func deleteEntry(id: UUID) {
        if let mdStore = markdownStore {
            try? mdStore.deleteEntry(id: id)
        }
        entries.removeAll { $0.id == id }
        engine.loadEntries(entries)
        exportCompactIndexToAppGroup()
    }

    /// Reloads all `.md` files from the active Markdown folder (called automatically by the folder watcher).
    public func reloadFromMarkdownFolder() {
        guard let mdStore = markdownStore else { return }
        do {
            let refreshed = try mdStore.loadEntries()
            if refreshed != entries {
                entries = refreshed
                engine.loadEntries(entries)
                try? appGroupStore.writeEntries(entries)
                statusMessage = "Auto-synced \(entries.count) Markdown snippet(s) from \(mdStore.folderURL.lastPathComponent)."
            }
        } catch {
            statusMessage = "Failed reloading Markdown folder: \(error)"
        }
    }

    /// Switches the active Markdown snippets folder, persists the choice, and loads (or initializes) its `.md` files.
    public func changeSnippetsFolder(to newURL: URL, persistIn userDefaults: UserDefaults? = .standard) {
        guard let mdStore = markdownStore else { return }
        do {
            try mdStore.setFolderURL(newURL, persistIn: userDefaults)
            snippetsFolderPath = newURL.path
            let loaded = try mdStore.loadEntries()
            entries = loaded
            engine.loadEntries(entries)
            try? appGroupStore.writeEntries(entries)
            statusMessage = "Snippets folder changed to \(newURL.path) (\(entries.count) snippet(s))."
        } catch {
            statusMessage = "Could not switch snippets folder: \(error)"
        }
    }

    public func exportCompactIndexToAppGroup() {
        do {
            try appGroupStore.writeEntries(entries)
            statusMessage = "Synced \(entries.count) snippet(s) to shared App Group TXPX index."
        } catch {
            statusMessage = "Failed writing TXPX compact index: \(error)"
        }
    }

    public func buildDrivePKCEURL(redirectURI: String = "com.crispvane.snipvane://callback") -> URL? {
        do {
            let pkce = try AppleAuthCoordinator.generatePkcePair()
            return try AppleAuthCoordinator.buildAuthorizationURL(
                clientID: oauthClientID,
                redirectURI: redirectURI,
                pkce: pkce
            )
        } catch {
            statusMessage = "OAuth setup incomplete: \(error)"
            return nil
        }
    }

    public func deleteAccountAndSyncedData() {
        do {
            try AppleAuthCoordinator.performAccountDeletionWipe(
                keychain: keychain,
                appGroupStore: appGroupStore
            )
            try markdownStore?.wipeAllMarkdownFiles()
            entries = []
            engine.loadEntries([])
            syncPassphrase = ""
            isDeleteConfirmPresented = false
            statusMessage = markdownStore != nil
                ? "Deleted all local Markdown snippets, local cache, and Keychain items."
                : "Wiped Keychain credentials and shared App Group TXPX vault."
        } catch {
            statusMessage = "Deletion failed: \(error)"
        }
    }

    public func expandAndCopySnippet(trigger: String) {
        do {
            if let expanded = try engine.expandByTrigger(trigger, context: .current()) {
                copyTextToSystemPasteboard(expanded.text)
                statusMessage = "Copied expanded phrase for \(trigger)."
            }
        } catch {
            statusMessage = "Failed expanding \(trigger): \(error)"
        }
    }
}

/// Shared cross-platform SwiftUI Vault view (iOS, iPadOS, macOS, visionOS).
public struct TextExpanderVaultView: View {
    @ObservedObject private var model: AppleVaultViewModel

    public init(model: AppleVaultViewModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Status") {
                    Text(model.statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Create Snippet") {
                    TextField("Trigger (e.g. ;sig)", text: $model.triggerDraft)
                    TextField("Replacement (supports {{date}}, $|)", text: $model.replacementDraft)
                    Button("Save & Update Compact TXPX Index") {
                        model.saveDraftSnippet()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Section("Active Snippets (\(model.entries.count))") {
                    ForEach(model.entries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.trigger)
                                    .font(.system(.headline, design: .monospaced))
                                Text(entry.replacement)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Copy") {
                                model.expandAndCopySnippet(trigger: entry.trigger)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Section("Cloud Sync & Privacy (Optional)") {
                    TextField("Google OAuth Client ID (drive.appdata + openid)", text: $model.oauthClientID)
                    SecureField("E2EE Passphrase (Argon2id + XChaCha20)", text: $model.syncPassphrase)
                    Button("Delete Account & Synced Data", role: .destructive) {
                        model.isDeleteConfirmPresented = true
                    }
                }
            }
            .navigationTitle("Snippet Vault")
            .alert("Delete Account & Synced Data?", isPresented: $model.isDeleteConfirmPresented) {
                Button("Erase Local & Cloud Data", role: .destructive) {
                    model.deleteAccountAndSyncedData()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears Keychain tokens, resets local vault state, and erases shared TXPX storage.")
            }
        }
    }
}

/// Lightweight floating Snippet Picker window designed for visionOS & iPadOS Split View.
public struct SpatialSnippetPickerView: View {
    @ObservedObject private var model: AppleVaultViewModel
    @State private var filterText: String = ""

    public init(model: AppleVaultViewModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Snippet Picker")
                .font(.headline)
            TextField("Filter snippets...", text: $filterText)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(filteredEntries) { entry in
                        Button {
                            model.expandAndCopySnippet(trigger: entry.trigger)
                        } label: {
                            HStack {
                                Text(entry.trigger)
                                    .font(.system(.body, design: .monospaced))
                                    .bold()
                                Spacer()
                                Text("Copy")
                                    .font(.caption)
                            }
                            .padding(8)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            Text(model.statusMessage)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private var filteredEntries: [CompactIndexEntry] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return model.entries }
        return model.entries.filter {
            $0.trigger.lowercased().contains(q) || $0.replacement.lowercased().contains(q)
        }
    }
}

private func copyTextToSystemPasteboard(_ text: String) {
#if os(macOS)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
#elseif canImport(UIKit)
    UIPasteboard.general.string = text
#endif
}
#endif
