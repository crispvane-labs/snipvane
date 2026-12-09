#if os(macOS)
import Foundation
import XCTest

/// App Store Connect refuses an app that calls a "required reason" API without giving an approved reason in its
/// privacy manifest (Apple: "Describing use of required reason API"). These tests read the sources and the manifest,
/// so that a new use of such an API cannot go undeclared. They only read files, so running them on the Mac suffices.
final class PrivacyManifestTests: XCTestCase {
    private static let appleFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // TextExpanderAppleCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // apps/apple

    /// Each category, and the calls Apple lists for it.
    private static let categories: [(name: String, pattern: String)] = [
        ("NSPrivacyAccessedAPICategoryUserDefaults", #"\bUserDefaults\b|@AppStorage"#),
        (
            "NSPrivacyAccessedAPICategoryFileTimestamp",
            #"\b[lf]?stat\(|\bfstatat\(|getattrlist|\.modificationDate\b|\.creationDate\b|contentModificationDateKey|creationDateKey"#
        ),
        ("NSPrivacyAccessedAPICategorySystemBootTime", #"\bsystemUptime\b|mach_absolute_time"#),
        ("NSPrivacyAccessedAPICategoryDiskSpace", #"volumeAvailableCapacity|volumeTotalCapacity|systemFreeSize|\bf?statv?fs\("#),
        ("NSPrivacyAccessedAPICategoryActiveKeyboards", #"activeInputModes"#),
    ]

    func testEveryRequiredReasonApiTheCodeUsesIsDeclared() throws {
        let declared = try Self.declaredReasons()
        for category in Self.categories {
            let users = try Self.sourceFiles(matching: category.pattern)
            guard !users.isEmpty else { continue }
            XCTAssertFalse(
                declared[category.name, default: []].isEmpty,
                "\(category.name) is used in \(users.joined(separator: ", ")) but has no reason in PrivacyInfo.xcprivacy"
            )
        }
    }

    func testFileDatesInAFolderTheUserChoseHaveTheirReason() throws {
        // C617.1 only covers files in the app's own containers. A folder the user picked needs 3B52.1.
        let readsFileDates = try !Self.sourceFiles(matching: Self.categories[1].pattern).isEmpty
        let opensFoldersTheUserChose = try !Self.sourceFiles(matching: #"startAccessingSecurityScopedResource"#).isEmpty
        XCTAssertTrue(readsFileDates && opensFoldersTheUserChose, "the premise of this test no longer holds")
        let reasons = try Self.declaredReasons()["NSPrivacyAccessedAPICategoryFileTimestamp", default: []]
        XCTAssertTrue(reasons.contains("3B52.1"), "file timestamp reasons: \(reasons.sorted())")
    }

    private static func declaredReasons() throws -> [String: Set<String>] {
        let url = appleFolder.appendingPathComponent("Sources/TextExpanderAppleCore/Resources/PrivacyInfo.xcprivacy")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let types = (plist as? [String: Any])?["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
        var result: [String: Set<String>] = [:]
        for entry in types {
            guard let name = entry["NSPrivacyAccessedAPIType"] as? String else { continue }
            result[name, default: []].formUnion(entry["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? [])
        }
        return result
    }

    private static func sourceFiles(matching pattern: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        let sources = appleFolder.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" } ?? []
        return try files.compactMap { file in
            let text = try String(contentsOf: file, encoding: .utf8)
            let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            return found ? file.lastPathComponent : nil
        }.sorted()
    }
}
#endif
