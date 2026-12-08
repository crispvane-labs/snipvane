import Foundation

/// Stores each SnipVane snippet as an individual Markdown (`.md`) file inside a user-configurable folder
/// (defaulting to `~/Documents/SnipVane` on macOS). Supports both structured YAML frontmatter files
/// created by SnipVane and plain `.md` files dropped directly into the folder in Finder or an external editor.
public final class MarkdownSnippetStore: @unchecked Sendable {
    public static let defaultFolderName = "SnipVane"
    public static let folderPreferenceKey = "com.crispvane.snipvane.snippetsFolderPath"
    public static let folderBookmarkPreferenceKey = "com.crispvane.snipvane.snippetsFolderBookmark"

    private let lock = NSLock()
    private var currentFolderURL: URL
    private var fileByEntryID: [UUID: URL] = [:]
    private var activeSecurityScopedURL: URL?

    public static func defaultDocumentsSnipVaneURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        return docs.appendingPathComponent(defaultFolderName, isDirectory: true)
    }

    public static func resolvedInitialFolderURL(userDefaults: UserDefaults = .standard) -> URL {
#if os(macOS)
        if let bookmarkData = userDefaults.data(forKey: folderBookmarkPreferenceKey) {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if resolved.startAccessingSecurityScopedResource() {
                    if isStale, let refreshed = try? resolved.bookmarkData(
                        options: [.withSecurityScope],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        userDefaults.set(refreshed, forKey: folderBookmarkPreferenceKey)
                    }
                    return resolved
                }
            }
        }
#endif
        if let savedPath = userDefaults.string(forKey: folderPreferenceKey),
           !savedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return URL(fileURLWithPath: savedPath, isDirectory: true)
        }
        return defaultDocumentsSnipVaneURL()
    }

    public init(folderURL: URL) {
        self.currentFolderURL = folderURL
    }

    deinit {
#if os(macOS)
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
#endif
    }

    public var folderURL: URL {
        lock.withLock { currentFolderURL }
    }

    public func fileURL(for id: UUID) -> URL? {
        lock.withLock { fileByEntryID[id] }
    }

    public func setFolderURL(_ newURL: URL, persistIn userDefaults: UserDefaults? = .standard) throws {
#if os(macOS)
        let didStart = newURL.startAccessingSecurityScopedResource()
#endif
        try FileManager.default.createDirectory(at: newURL, withIntermediateDirectories: true)
        lock.withLock {
#if os(macOS)
            if let previous = activeSecurityScopedURL, previous != newURL {
                previous.stopAccessingSecurityScopedResource()
            }
            activeSecurityScopedURL = didStart ? newURL : nil
#endif
            currentFolderURL = newURL
            fileByEntryID.removeAll()
        }
        userDefaults?.set(newURL.path, forKey: Self.folderPreferenceKey)
#if os(macOS)
        if let bookmarkData = try? newURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            userDefaults?.set(bookmarkData, forKey: Self.folderBookmarkPreferenceKey)
        }
#endif
    }

    public func ensureFolderExists() throws {
        let dir = folderURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Computes a lightweight fingerprint of all `.md` files (filename + modification date + byte size)
    /// so external additions, edits, renames, and deletions are detected reliably.
    public func directoryFingerprint() -> String {
        let dir = folderURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ""
        }
        let parts = urls
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url -> String in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let size = values?.fileSize ?? 0
                return "\(url.lastPathComponent)|\(size)|\(mtime)"
            }
        return parts.joined(separator: "\n")
    }

    /// Loads every `.md` file in the configured folder into `CompactIndexEntry` records.
    public func loadEntries() throws -> [CompactIndexEntry] {
        try ensureFolderExists()
        let dir = folderURL
        let urls = try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        let mdFiles = urls
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { lhs, rhs in
                // Sort newest-modified first so if duplicate .md files exist for the same trigger,
                // the most recently updated snippet settings (e.g. updated boundary mode) win cleanly.
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lDate != rDate {
                    return lDate > rDate
                }
                return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }

        var loaded: [CompactIndexEntry] = []
        var seenTriggers = Set<String>()
        var mapping: [UUID: URL] = [:]

        for url in mdFiles {
            guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                continue
            }
            if let entry = Self.parseMarkdown(content, fileURL: url) {
                if seenTriggers.contains(entry.trigger) {
                    continue
                }
                seenTriggers.insert(entry.trigger)
                loaded.append(entry)
                mapping[entry.id] = url
            }
        }

        loaded.sort { $0.trigger.localizedStandardCompare($1.trigger) == .orderedAscending }
        lock.withLock {
            fileByEntryID = mapping
        }
        return loaded
    }

    /// Saves a single snippet as its own Markdown file inside the active folder.
    /// If an existing snippet's trigger was renamed, migrates the file to the new trigger filename cleanly.
    @discardableResult
    public func saveEntry(_ entry: CompactIndexEntry) throws -> URL {
        try ensureFolderExists()
        let dir = folderURL
        let existingURL = lock.withLock { fileByEntryID[entry.id] }
        let desiredStem = Self.sanitizedFilenameStem(from: entry.trigger)
        let targetURL: URL
        var oldURLToRemove: URL? = nil

        if let existingURL {
            let currentStem = existingURL.deletingPathExtension().lastPathComponent
            if currentStem == desiredStem {
                targetURL = existingURL
            } else {
                targetURL = uniqueFileURL(for: entry, in: dir)
                if targetURL != existingURL {
                    oldURLToRemove = existingURL
                }
            }
        } else {
            targetURL = uniqueFileURL(for: entry, in: dir)
        }

        let markdown = Self.serializeMarkdown(entry)
        try markdown.write(to: targetURL, atomically: true, encoding: .utf8)
        if let oldURLToRemove, FileManager.default.fileExists(atPath: oldURLToRemove.path) {
            try? FileManager.default.removeItem(at: oldURLToRemove)
        }
        lock.withLock {
            fileByEntryID[entry.id] = targetURL
        }
        return targetURL
    }

    /// Ensures all given entries exist as individual `.md` files (used for initial seeding or migration).
    public func saveAllEntries(_ entries: [CompactIndexEntry]) throws {
        try ensureFolderExists()
        for entry in entries {
            try saveEntry(entry)
        }
    }

    /// Deletes the Markdown file associated with `id` (if present).
    public func deleteEntry(id: UUID) throws {
        let url = lock.withLock { fileByEntryID.removeValue(forKey: id) }
        if let url, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Removes all `.md` snippet files inside the active folder (used by Delete Local Vault).
    public func wipeAllMarkdownFiles() throws {
        let dir = folderURL
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        for url in urls where url.pathExtension.lowercased() == "md" {
            try FileManager.default.removeItem(at: url)
        }
        lock.withLock {
            fileByEntryID.removeAll()
        }
    }

    // MARK: - Markdown Serialization & Parsing

    public static func serializeMarkdown(_ entry: CompactIndexEntry) -> String {
        let boundaryName: String = switch entry.boundary {
        case .immediate: "immediate"
        case .delimiter: "delimiter"
        case .wordBoundary: "wordBoundary"
        }
        let caseModeName: String = switch entry.caseMode {
        case .exact: "exact"
        case .caseInsensitive: "caseInsensitive"
        case .propagateCase: "propagateCase"
        }
        return """
        ---
        id: \(entry.id.uuidString)
        trigger: \(entry.trigger)
        boundary: \(boundaryName)
        caseMode: \(caseModeName)
        ---
        \(entry.replacement)
        """ + "\n"
    }

    public static func parseMarkdown(_ raw: String, fileURL: URL) -> CompactIndexEntry? {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var id: UUID?
        var trigger: String?
        var boundary: AppleTriggerBoundary = .wordBoundary
        var caseMode: AppleCaseMode = .exact
        var body = normalized

        if normalized.hasPrefix("---\n") {
            let afterOpen = normalized.index(normalized.startIndex, offsetBy: 4)
            if let closeRange = normalized[afterOpen...].range(of: "\n---\n") {
                let header = String(normalized[afterOpen..<closeRange.lowerBound])
                body = String(normalized[closeRange.upperBound...])
                for line in header.split(separator: "\n", omittingEmptySubsequences: true) {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    switch key {
                    case "id":
                        id = UUID(uuidString: val)
                    case "trigger":
                        trigger = stripMatchingQuotes(val)
                    case "boundary":
                        switch val.lowercased() {
                        case "immediate": boundary = .immediate
                        case "delimiter": boundary = .delimiter
                        default: boundary = .wordBoundary
                        }
                    case "casemode":
                        switch val.lowercased() {
                        case "caseinsensitive": caseMode = .caseInsensitive
                        case "propagatecase": caseMode = .propagateCase
                        default: caseMode = .exact
                        }
                    default:
                        break
                    }
                }
            }
        }

        // Trim a single trailing newline introduced by text editors, while preserving intentional inner newlines.
        if body.hasSuffix("\n") {
            body.removeLast()
        }

        let resolvedTrigger = (trigger?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? fileURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !resolvedTrigger.isEmpty, !body.isEmpty else {
            return nil
        }

        let resolvedID = id ?? deterministicUUID(for: fileURL.lastPathComponent)
        return CompactIndexEntry(
            id: resolvedID,
            trigger: resolvedTrigger,
            replacement: body,
            boundary: boundary,
            caseMode: caseMode
        )
    }

    private func uniqueFileURL(for entry: CompactIndexEntry, in dir: URL) -> URL {
        let base = Self.sanitizedFilenameStem(from: entry.trigger)
        let candidate = dir.appendingPathComponent("\(base).md", isDirectory: false)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let shortID = String(entry.id.uuidString.prefix(8)).lowercased()
        return dir.appendingPathComponent("\(base)-\(shortID).md", isDirectory: false)
    }

    public static func sanitizedFilenameStem(from trigger: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\*?\"<>|\0")
        let cleaned = trigger
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .replacingOccurrences(of: "..", with: "_")
        if cleaned.isEmpty || cleaned == "." {
            return "snippet"
        }
        return cleaned
    }

    private static func stripMatchingQuotes(_ value: String) -> String {
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")),
           value.count >= 2
        {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func deterministicUUID(for seed: String) -> UUID {
        // Stable deterministic UUIDv5-like hash from filename so plain dropped `.md` files keep consistent IDs.
        var bytes = [UInt8](repeating: 0, count: 16)
        var h1: UInt64 = 14_695_981_039_346_656_037
        var h2: UInt64 = 1_099_511_628_211
        for b in seed.utf8 {
            h1 ^= UInt64(b)
            h1 &*= 1_099_511_628_211
            h2 ^= UInt64(b) &+ 0x9e37_79b9
            h2 &*= 1_099_511_628_211
        }
        for i in 0..<8 {
            bytes[i] = UInt8((h1 >> (i * 8)) & 0xFF)
            bytes[i + 8] = UInt8((h2 >> (i * 8)) & 0xFF)
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
