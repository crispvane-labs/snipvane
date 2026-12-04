import Foundation

/// Exports snippets into Apple's XML System Text Replacement `.plist` format
/// (`[{"shortcut": "...", "phrase": "..."}]`) for iPadOS & visionOS Bluetooth keyboard interoperability.
public enum SystemTextReplacementPlistExporter {
    public static func exportPlistData(
        entries: [CompactIndexEntry],
        includeMacroTemplates: Bool = false
    ) throws -> Data {
        let filtered = entries.filter { entry in
            guard !entry.trigger.isEmpty else { return false }
            if !includeMacroTemplates {
                return !entry.replacement.contains("{{") && !entry.replacement.contains("$|")
            }
            return true
        }

        let dictionaries: [[String: String]] = filtered.map { entry in
            [
                "phrase": entry.replacement,
                "shortcut": entry.trigger,
            ]
        }

        return try PropertyListSerialization.data(
            fromPropertyList: dictionaries,
            format: .xml,
            options: 0
        )
    }
}
