#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import SnipVaneMacApp

@MainActor
final class AppAppearanceTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "com.crispvane.snipvane.appearance.tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDefaultsToMacOSSystemAppearanceAndTracksSystemColorScheme() {
        var applied: [NSAppearance.Name?] = []
        let controller = AppAppearanceController(userDefaults: defaults) { applied.append($0) }

        XCTAssertEqual(controller.preference, .system)
        XCTAssertNil(controller.preference.preferredColorScheme)
        XCTAssertNil(controller.preference.nsAppearanceName)
        XCTAssertFalse(controller.isDarkModeActive(systemColorScheme: .light))
        XCTAssertTrue(controller.isDarkModeActive(systemColorScheme: .dark))

        controller.applyCurrentAppearance()
        XCTAssertEqual(applied, [nil])
    }

    func testDarkModeTogglePersistsAndAppliesMacOSLightAndDarkAquaSchemes() {
        var applied: [NSAppearance.Name?] = []
        let controller = AppAppearanceController(userDefaults: defaults) { applied.append($0) }

        // Toggle Dark Mode ON -> macOS Dark Aqua
        controller.setDarkModeEnabled(true)
        XCTAssertEqual(controller.preference, .dark)
        XCTAssertEqual(controller.preference.preferredColorScheme, .dark)
        XCTAssertEqual(controller.preference.nsAppearanceName, .darkAqua)
        XCTAssertTrue(controller.isDarkModeActive(systemColorScheme: .light))
        XCTAssertEqual(applied.last ?? nil, .darkAqua)

        // Relaunch restores persisted Dark Mode preference
        let relaunchedDark = AppAppearanceController(userDefaults: defaults) { _ in }
        XCTAssertEqual(relaunchedDark.preference, .dark)

        // Toggle Dark Mode OFF -> macOS Light Aqua
        controller.setDarkModeEnabled(false)
        XCTAssertEqual(controller.preference, .light)
        XCTAssertEqual(controller.preference.preferredColorScheme, .light)
        XCTAssertEqual(controller.preference.nsAppearanceName, .aqua)
        XCTAssertFalse(controller.isDarkModeActive(systemColorScheme: .dark))
        XCTAssertEqual(applied.last ?? nil, .aqua)

        // Relaunch restores persisted Light Mode preference
        let relaunchedLight = AppAppearanceController(userDefaults: defaults) { _ in }
        XCTAssertEqual(relaunchedLight.preference, .light)

        // Reset back to Match System
        controller.setPreference(.system)
        XCTAssertEqual(controller.preference, .system)
        XCTAssertNil(controller.preference.preferredColorScheme)
        XCTAssertNil(applied.last ?? .aqua)
    }
}
#endif
