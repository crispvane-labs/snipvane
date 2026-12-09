#if canImport(SwiftUI)
import Combine
import Foundation
import SwiftUI
import TextExpanderAppleCore
#if os(macOS)
import AppKit
public typealias SystemPasteboard = NSPasteboard
#elseif canImport(UIKit)
import UIKit
public typealias SystemPasteboard = UIPasteboard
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

    /// The engine remembers 64 typed characters, and a trigger also needs the character before it and the delimiter
    /// after it.
    public static let maxTriggerLength = CompactKeyboardEngine.maxBufferCharacters - 2

    private static let starterSnippets = [
        CompactIndexEntry(trigger: ";date", replacement: "Today is {{date}}"),
        CompactIndexEntry(trigger: ";meet", replacement: "Notes {{date}}:\n- $|"),
    ]

    public let engine = CompactKeyboardEngine()
    private let keychain: any KeychainBacking
    private let appGroupStore: AppGroupIndexStore
    public let markdownStore: MarkdownSnippetStore?
    private let pasteboard: SystemPasteboard
    private var isFolderUnreadable = false

    public init(
        keychain: any KeychainBacking = AppleKeychainBacking(),
        appGroupStore: AppGroupIndexStore = AppGroupIndexStore(
            containerURL: FileManager.default.temporaryDirectory.appendingPathComponent("txp-apple-group")
        ),
        markdownStore: MarkdownSnippetStore? = nil,
        pasteboard: SystemPasteboard = .general
    ) {
        self.keychain = keychain
        self.appGroupStore = appGroupStore
        self.markdownStore = markdownStore
        self.pasteboard = pasteboard

        if let mdStore = markdownStore {
            snippetsFolderPath = mdStore.folderURL.path
            do {
                // The examples are only for a first launch. A folder that is already there may be empty on purpose.
                if !FileManager.default.fileExists(atPath: mdStore.folderURL.path),
                   !FileManager.default.fileExists(atPath: appGroupStore.indexFileURL.path)
                {
                    try mdStore.saveAllEntries(Self.starterSnippets)
                }
                entries = try mdStore.loadEntries()
                try? appGroupStore.writeEntries(entries)
                statusMessage = "Loaded \(entries.count) Markdown snippet(s) from \(mdStore.folderURL.lastPathComponent)."
            } catch {
                entries = (try? appGroupStore.loadEntries()) ?? []
                reportUnreadableFolder(mdStore.folderURL, error)
            }
        } else if let stored = try? appGroupStore.loadEntries(), !stored.isEmpty {
            entries = stored
        } else {
            entries = Self.starterSnippets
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
        guard cleanTrigger.count <= Self.maxTriggerLength else {
            statusMessage = "A trigger can have at most \(Self.maxTriggerLength) characters."
            return
        }
        let existingSameTrigger = entries.first { $0.trigger == cleanTrigger }
        if let editingEntryID, let existingSameTrigger, existingSameTrigger.id != editingEntryID {
            statusMessage = "\(cleanTrigger) is already used by another snippet. Choose a different trigger."
            return
        }
        let targetID = editingEntryID ?? existingSameTrigger?.id ?? UUID()
        let wasEditing = (editingEntryID != nil || existingSameTrigger != nil)
        let newEntry = CompactIndexEntry(
            id: targetID,
            trigger: cleanTrigger,
            replacement: replacementDraft,
            boundary: boundaryDraft,
            caseMode: caseModeDraft,
            appExclusions: entries.first { $0.id == targetID }?.appExclusions ?? []
        )
        if let mdStore = markdownStore {
            do {
                if !FileManager.default.fileExists(atPath: mdStore.folderURL.path) {
                    // The folder is gone, but the list still shows what was in it. Those snippets must not disappear
                    // because a new folder with only this one is created.
                    try mdStore.saveAllEntries(entries)
                }
                let fileURL = try mdStore.saveEntry(newEntry)
                entries = (try? mdStore.loadEntries()) ?? (entries.filter { $0.id != targetID } + [newEntry])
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
                statusMessage = "Could not save \(cleanTrigger). \(error.localizedDescription)"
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
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        do {
            try markdownStore?.deleteEntry(id: id)
        } catch {
            statusMessage = "Could not delete \(entry.trigger). \(error.localizedDescription)"
            return
        }
        entries.removeAll { $0.id == id }
        engine.loadEntries(entries)
        do {
            try appGroupStore.writeEntries(entries)
            statusMessage = "Deleted \(entry.trigger)."
        } catch {
            statusMessage = "Deleted \(entry.trigger), but the keyboard index still contains it. \(error.localizedDescription)"
        }
    }

    /// Reloads all `.md` files from the active Markdown folder (called automatically by the folder watcher).
    public func reloadFromMarkdownFolder() {
        guard let mdStore = markdownStore else { return }
        do {
            let refreshed = try mdStore.loadEntries()
            if refreshed != entries || isFolderUnreadable {
                isFolderUnreadable = false
                entries = refreshed
                engine.loadEntries(entries)
                try? appGroupStore.writeEntries(entries)
                statusMessage = "Auto-synced \(entries.count) Markdown snippet(s) from \(mdStore.folderURL.lastPathComponent)."
            }
        } catch {
            reportUnreadableFolder(mdStore.folderURL, error)
        }
    }

    private func reportUnreadableFolder(_ folder: URL, _ error: any Error) {
        isFolderUnreadable = true
        statusMessage = "Could not read \(folder.path), so the last \(entries.count) known snippet(s) are in use. "
            + error.localizedDescription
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
            statusMessage = "Could not switch to \(newURL.path). \(error.localizedDescription)"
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
        // Every step is attempted, so that one failure does not leave the rest of the data behind.
        let files = Result { try markdownStore?.wipeAllMarkdownFiles() }
        let credentialsAndIndex = Result {
            try AppleAuthCoordinator.performAccountDeletionWipe(keychain: keychain, appGroupStore: appGroupStore)
        }
        entries = (try? markdownStore?.loadEntries()) ?? []
        engine.loadEntries(entries)
        syncPassphrase = ""
        isDeleteConfirmPresented = false
        do {
            try files.get()
            try credentialsAndIndex.get()
            statusMessage = markdownStore != nil
                ? "Deleted all local Markdown snippets, local cache, and Keychain items."
                : "Wiped Keychain credentials and shared App Group TXPX vault."
        } catch {
            statusMessage = "Part of the deletion failed. \(error.localizedDescription)"
        }
    }

    public func expandAndCopySnippet(trigger: String) {
        do {
            // The shared engine refuses to expand while any app has a password field open. That protects typing, but
            // this is an explicit request to copy.
            let expanded = try CompactKeyboardEngine(entries: entries).expandByTrigger(
                trigger,
                context: .current(),
                clipboard: { self.pasteboard.textForMacros }
            )
            if let expanded {
                copyText(expanded.text, to: pasteboard)
                statusMessage = "Copied expanded phrase for \(trigger)."
            }
        } catch {
            statusMessage = "Could not expand \(trigger). \(error.localizedDescription)"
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
                Button("Erase Local Data", role: .destructive) {
                    model.deleteAccountAndSyncedData()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears Keychain tokens, resets local vault state, and erases shared TXPX storage. Data that other devices synced to Google Drive is not deleted.")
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

extension SystemPasteboard {
    /// Text for the `{{clipboard}}` macro. Passwords copied from a password manager are left out, as the privacy
    /// policy promises.
    public var textForMacros: String? {
#if os(macOS)
        let concealed: Set<NSPasteboard.PasteboardType> = [
            .init("org.nspasteboard.ConcealedType"),
            .init("com.agilebits.onepassword"),
        ]
        guard concealed.isDisjoint(with: types ?? []) else { return nil }
        return string(forType: .string)
#else
        return string
#endif
    }
}

private func copyText(_ text: String, to pasteboard: SystemPasteboard) {
#if os(macOS)
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
#elseif canImport(UIKit)
    pasteboard.string = text
#endif
}
#endif
