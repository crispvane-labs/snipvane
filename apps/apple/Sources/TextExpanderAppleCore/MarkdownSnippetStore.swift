import Foundation

/// Stores each SnipVane snippet as an individual Markdown (`.md`) file inside a user-configurable folder
/// (defaulting to `~/Documents/SnipVane` on macOS). Supports both structured YAML frontmatter files
/// created by SnipVane and plain `.md` files dropped directly into the folder in Finder or an external editor.
public final class MarkdownSnippetStore: @unchecked Sendable {
    public static let defaultFolderName = "SnipVane"
    public static let folderPreferenceKey = "com.crispvane.snipvane.snippetsFolderPath"
    public static let folderBookmarkPreferenceKey = "com.crispvane.snipvane.snippetsFolderBookmark"
    private static let maxFilenameStemBytes = 180

    private let lock = NSLock()
    private var currentFolderURL: URL
    private var fileByEntryID: [UUID: URL] = [:]
    private var activeSecurityScopedURL: URL?
    private let deleteFile: @Sendable (URL) throws -> Void

    public struct ResolvedInitialFolder: Sendable, Equatable {
        public let url: URL
        public let isSecurityScopedActive: Bool

        public init(url: URL, isSecurityScopedActive: Bool) {
            self.url = url
            self.isSecurityScopedActive = isSecurityScopedActive
        }
    }

    public static func defaultDocumentsSnipVaneURL() -> URL {
        URL.documentsDirectory.appendingPathComponent(defaultFolderName, isDirectory: true)
    }

    public static func resolvedInitialFolder(userDefaults: UserDefaults = .standard) -> ResolvedInitialFolder {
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
                    return ResolvedInitialFolder(url: resolved, isSecurityScopedActive: true)
                }
            }
        }
#endif
        if let savedPath = userDefaults.string(forKey: folderPreferenceKey),
           !savedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return ResolvedInitialFolder(
                url: URL(fileURLWithPath: savedPath, isDirectory: true),
                isSecurityScopedActive: false
            )
        }
        return ResolvedInitialFolder(url: defaultDocumentsSnipVaneURL(), isSecurityScopedActive: false)
    }

    public static func resolvedInitialFolderURL(userDefaults: UserDefaults = .standard) -> URL {
        resolvedInitialFolder(userDefaults: userDefaults).url
    }

    /// `deleteFile` decides what deleting one snippet does to its file.
    public init(
        folderURL: URL,
        isSecurityScopedActive: Bool = false,
        deleteFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) {
        self.currentFolderURL = folderURL
        self.activeSecurityScopedURL = isSecurityScopedActive ? folderURL : nil
        self.deleteFile = deleteFile
    }

#if os(macOS)
    /// Deletes a file so that it can be put back from the Trash. Drives without a Trash delete it for good.
    @Sendable
    public static func moveToTrash(_ url: URL) throws {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            try FileManager.default.removeItem(at: url)
        }
    }
#endif

    deinit {
#if os(macOS)
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
#endif
    }

    public var folderURL: URL {
        lock.withLock { currentFolderURL }
    }

    internal var activeSecurityScopedFolderURL: URL? {
        lock.withLock { activeSecurityScopedURL }
    }

    /// The folder files are read from and written to. A symbolic link to a folder cannot be listed, so it is
    /// followed first, and every file URL is built from this one path.
    private var resolvedFolderURL: URL {
        folderURL.resolvingSymlinksInPath()
    }

    public func fileURL(for id: UUID) -> URL? {
        lock.withLock { fileByEntryID[id] }
    }

    public func setFolderURL(_ newURL: URL, persistIn userDefaults: UserDefaults? = .standard) throws {
#if os(macOS)
        let didStart = newURL.startAccessingSecurityScopedResource()
#endif
        do {
            try FileManager.default.createDirectory(at: newURL, withIntermediateDirectories: true)
        } catch {
#if os(macOS)
            if didStart {
                newURL.stopAccessingSecurityScopedResource()
            }
#endif
            throw error
        }
        lock.withLock {
#if os(macOS)
            activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
            activeSecurityScopedURL = didStart ? newURL : nil
#endif
            currentFolderURL = newURL
            fileByEntryID.removeAll()
        }
        userDefaults?.set(newURL.path, forKey: Self.folderPreferenceKey)
#if os(macOS)
        // Without a bookmark for the new folder, the old one has to go, or the next launch would open the old folder.
        let bookmarkData = try? newURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        userDefaults?.set(bookmarkData, forKey: Self.folderBookmarkPreferenceKey)
#endif
    }

    public func ensureFolderExists() throws {
        let dir = folderURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Computes a lightweight fingerprint of all `.md` files (filename + modification date + byte size)
    /// so external additions, edits, renames, and deletions are detected reliably.
    public func directoryFingerprint() -> String {
        guard let files = try? Self.snippetFiles(in: resolvedFolderURL) else {
            return "unreadable"
        }
        return files
            .map { "\($0.name)|\($0.size)|\($0.modified)" }
            .joined(separator: "\n")
    }

    /// Loads every `.md` file in the configured folder into `CompactIndexEntry` records.
    /// Reads every snippet in the folder. A missing folder is an error: it may have been moved, or be on a drive that is
    /// not connected, and creating an empty one would be in the way when it comes back.
    public func loadEntries() throws -> [CompactIndexEntry] {
        // Sort newest-modified first so if duplicate .md files exist for the same trigger,
        // the most recently updated snippet settings (e.g. updated boundary mode) win cleanly.
        let files = try Self.snippetFiles(in: resolvedFolderURL).sorted { lhs, rhs in
            if lhs.modified != rhs.modified {
                return lhs.modified > rhs.modified
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        var loaded: [LoadedFile] = []
        var seenTriggers = Set<String>()
        for file in files {
            guard let text = Self.readText(at: file.url),
                  let entry = Self.parseMarkdown(text, fileURL: file.url),
                  !file.name.hasPrefix(".") || Self.isSnippetHiddenByVersion102(file, text: text, trigger: entry.trigger),
                  seenTriggers.insert(entry.trigger).inserted
            else { continue }
            loaded.append(LoadedFile(file: file, entry: entry))
        }
        loaded = Self.separatingSharedIDs(loaded, knownFiles: lock.withLock { fileByEntryID })
        loaded.sort { $0.entry.trigger.localizedStandardCompare($1.entry.trigger) == .orderedAscending }

        lock.withLock {
            fileByEntryID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.entry.id, $0.file.url) })
        }
        return loaded.map(\.entry)
    }

    /// Saves a single snippet as its own Markdown file inside the active folder.
    /// If an existing snippet's trigger was renamed, migrates the file to the new trigger filename cleanly.
    @discardableResult
    public func saveEntry(_ entry: CompactIndexEntry) throws -> URL {
        try ensureFolderExists()
        let existingURL = lock.withLock { fileByEntryID[entry.id] }
        let existingText = existingURL.flatMap(Self.readText)

        let targetURL: URL
        if let existingURL, let existingText, !existingURL.lastPathComponent.hasPrefix("."),
           Self.parseMarkdown(existingText, fileURL: existingURL)?.trigger == entry.trigger
        {
            targetURL = existingURL
        } else {
            targetURL = Self.availableFileURL(for: entry, in: resolvedFolderURL, replacing: existingURL)
        }

        let markdown = Self.serializeMarkdown(
            entry,
            otherFrontmatter: existingText.map { Self.frontmatterOfOtherApps(in: Self.splitFrontmatter($0).lines) } ?? []
        )
        // An atomic write replaces a symbolic link with a file, so write to the file it points to.
        try markdown.write(to: targetURL.resolvingSymlinksInPath(), atomically: true, encoding: .utf8)
        if let existingURL, !Self.isSameFile(existingURL, targetURL) {
            try? FileManager.default.removeItem(at: existingURL)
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
        guard let url = lock.withLock({ fileByEntryID[id] }) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            try deleteFile(url)
        }
        // Forget the file only now, so that a failed attempt can be repeated.
        lock.withLock { fileByEntryID[id] = nil }
    }

    /// Removes all `.md` snippet files inside the active folder (used by Delete Local Vault).
    public func wipeAllMarkdownFiles() throws {
        let folder = resolvedFolderURL
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        var firstError: (any Error)?
        for file in try Self.snippetFiles(in: folder) {
            do {
                try FileManager.default.removeItem(at: file.url)
            } catch {
                firstError = firstError ?? error
            }
        }
        lock.withLock {
            fileByEntryID.removeAll()
        }
        if let firstError {
            throw firstError
        }
    }

    // MARK: - Files

    private struct SnippetFile {
        let url: URL
        let name: String
        let size: Int64
        /// Nanoseconds since 1970.
        let modified: Int64
    }

    private struct LoadedFile {
        let file: SnippetFile
        var entry: CompactIndexEntry
    }

    /// Lists the `.md` files in `folder` by name. Folders and the `._name` files that macOS adds on some drives are
    /// left out. This runs every 1.5 seconds, and `stat` is much cheaper than URL resource values.
    private static func snippetFiles(in folder: URL) throws -> [SnippetFile] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.lowercased().hasSuffix(".md") && !$0.hasPrefix("._") }
            .sorted()
            .compactMap { name in
                let url = folder.appendingPathComponent(name, isDirectory: false)
                var info = stat()
                guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
                return SnippetFile(
                    url: url,
                    name: name,
                    size: Int64(info.st_size),
                    modified: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
                )
            }
    }

    /// Reads UTF-8, or UTF-16 with a byte order mark. Other encodings are skipped: a wrong guess would corrupt the
    /// text the next time the snippet is saved.
    private static func readText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        return String(data: data, encoding: isUTF16 ? .utf16 : .utf8)
    }

    /// Version 1.0.2 saved a trigger such as `.sig` as the hidden file `.sig.md` and then never read it again.
    /// Those snippets are still loaded. All other hidden files are ignored.
    private static func isSnippetHiddenByVersion102(_ file: SnippetFile, text: String, trigger: String) -> Bool {
        trigger.hasPrefix(".")
            && splitFrontmatter(text).lines.contains { frontmatterKey(of: $0) == "trigger" }
            && ("_" + file.name.dropFirst()).hasPrefix(sanitizedFilenameStem(from: trigger))
    }

    /// Duplicating a file in Finder also duplicates the ID inside it, and two entries with one ID would edit and
    /// delete each other's file. The file already known by that ID keeps it. Every other copy gets its own.
    private static func separatingSharedIDs(_ loaded: [LoadedFile], knownFiles: [UUID: URL]) -> [LoadedFile] {
        var owners: [UUID: SnippetFile] = [:]
        for item in loaded {
            if let owner = owners[item.entry.id] {
                let knownFile = knownFiles[item.entry.id]
                guard owner.url != knownFile, item.file.url == knownFile || item.file.name < owner.name else { continue }
            }
            owners[item.entry.id] = item.file
        }
        guard owners.count < loaded.count else { return loaded }

        var usedIDs = Set(owners.keys)
        return loaded.map { item in
            if owners[item.entry.id]?.url == item.file.url {
                return item
            }
            var seed = item.file.name
            while !usedIDs.insert(deterministicUUID(for: seed)).inserted {
                seed += "+"
            }
            var separated = item
            separated.entry = CompactIndexEntry(
                id: deterministicUUID(for: seed),
                trigger: item.entry.trigger,
                replacement: item.entry.replacement,
                boundary: item.entry.boundary,
                caseMode: item.entry.caseMode,
                appExclusions: item.entry.appExclusions
            )
            return separated
        }
    }

    /// The first unused file name for a snippet. `existing` is the snippet's current file, which may be reused.
    private static func availableFileURL(for entry: CompactIndexEntry, in folder: URL, replacing existing: URL?) -> URL {
        let stem = sanitizedFilenameStem(from: entry.trigger)
        let shortID = entry.id.uuidString.prefix(8).lowercased()
        var name = stem
        var attempt = 1
        while true {
            let candidate = folder.appendingPathComponent("\(name).md", isDirectory: false)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            if let existing, isSameFile(existing, candidate) {
                return candidate
            }
            name = attempt == 1 ? "\(stem)-\(shortID)" : "\(stem)-\(shortID)-\(attempt)"
            attempt += 1
        }
    }

    /// Compares files rather than paths: one file can be reached through several paths, and deleting the "old" path
    /// after a save must never delete the file that was just written.
    private static func isSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        var left = stat()
        var right = stat()
        return lstat(lhs.path, &left) == 0 && lstat(rhs.path, &right) == 0
            && left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    // MARK: - Markdown Serialization & Parsing

    private static let ownFrontmatterKeys: Set<String> = ["id", "trigger", "boundary", "casemode"]

    /// `otherFrontmatter` holds lines that belong to other apps and are written back unchanged.
    public static func serializeMarkdown(_ entry: CompactIndexEntry, otherFrontmatter: [String] = []) -> String {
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
        let lines = [
            "---",
            "id: \(entry.id.uuidString)",
            "trigger: \(frontmatterValue(for: entry.trigger))",
            "boundary: \(boundaryName)",
            "caseMode: \(caseModeName)",
        ] + otherFrontmatter + [
            "---",
            entry.replacement,
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    public static func parseMarkdown(_ raw: String, fileURL: URL) -> CompactIndexEntry? {
        var values: [String: String] = [:]
        var (frontmatter, body) = splitFrontmatter(raw)
        for line in frontmatter {
            // SnipVane's own keys come first, so a nested key of the same name in another app's data is ignored.
            guard let key = frontmatterKey(of: line), values[key] == nil, let colon = line.firstIndex(of: ":") else { continue }
            values[key] = stripMatchingQuotes(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        let boundary: AppleTriggerBoundary = switch values["boundary"]?.lowercased() {
        case "immediate": .immediate
        case "delimiter": .delimiter
        default: .wordBoundary
        }
        let caseMode: AppleCaseMode = switch values["casemode"]?.lowercased() {
        case "caseinsensitive": .caseInsensitive
        case "propagatecase": .propagateCase
        default: .exact
        }

        // Trim a single trailing newline introduced by text editors, while preserving intentional inner newlines.
        if body.hasSuffix("\n") {
            body.removeLast()
        }

        let resolvedTrigger = (values["trigger"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? fileURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !resolvedTrigger.isEmpty, !body.isEmpty else {
            return nil
        }

        return CompactIndexEntry(
            id: values["id"].flatMap(UUID.init(uuidString:)) ?? deterministicUUID(for: fileURL.lastPathComponent),
            trigger: resolvedTrigger,
            replacement: body,
            boundary: boundary,
            caseMode: caseMode
        )
    }

    /// Splits a file into its `---` delimited frontmatter lines and the text below them.
    private static func splitFrontmatter(_ raw: String) -> (lines: [String], body: String) {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if text.unicodeScalars.first == "\u{FEFF}" {
            text.unicodeScalars.removeFirst()
        }
        func isMarker(_ line: Substring) -> Bool {
            line.hasPrefix("---") && line.dropFirst(3).allSatisfy(\.isWhitespace)
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, isMarker(first), let end = lines.dropFirst().firstIndex(where: isMarker) else {
            return ([], text)
        }
        let frontmatter = lines[1..<end].map(String.init)
        // Text that merely starts with a horizontal rule has no keys between its rules.
        guard frontmatter.isEmpty || frontmatter.contains(where: { frontmatterKey(of: $0) != nil }) else {
            return ([], text)
        }
        return (frontmatter, lines[(end + 1)...].joined(separator: "\n"))
    }

    /// The lowercased key of a `key: value` line, or `nil` for comments, list items and plain text.
    private static func frontmatterKey(of line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = line[line.index(after: colon)...]
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              ownFrontmatterKeys.contains(key) || value.first?.isWhitespace != false
        else { return nil }
        return key
    }

    /// Lines other apps keep in the frontmatter, such as Obsidian's `tags` and `aliases`.
    private static func frontmatterOfOtherApps(in lines: [String]) -> [String] {
        var keepsNestedLines = false
        return lines.filter { line in
            if line.hasPrefix("#") {
                return true
            }
            if line.first?.isWhitespace == false, let key = frontmatterKey(of: line) {
                keepsNestedLines = !ownFrontmatterKeys.contains(key)
            }
            return keepsNestedLines
        }
    }

    /// A trigger as it can be written on one frontmatter line and read back unchanged.
    private static func frontmatterValue(for trigger: String) -> String {
        let singleLine = trigger.components(separatedBy: .newlines).joined(separator: " ")
        // Quotes around a value are removed when it is read, so a trigger that has its own gets an extra pair.
        guard stripMatchingQuotes(singleLine) != singleLine else { return singleLine }
        let quote = singleLine.hasPrefix("\"") ? "'" : "\""
        return quote + singleLine + quote
    }

    public static func sanitizedFilenameStem(from trigger: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\*?\"<>|\0").union(.newlines)
        var cleaned = trigger
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .replacingOccurrences(of: "..", with: "_")
        if cleaned.isEmpty || cleaned == "." {
            return "snippet"
        }
        // A leading dot would make the file hidden.
        if cleaned.hasPrefix(".") {
            cleaned = "_" + cleaned.dropFirst()
        }
        // File names are limited to 255 bytes, and an ID, the extension and a temporary suffix are added to this.
        while cleaned.utf8.count > maxFilenameStemBytes {
            cleaned.removeLast()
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
