#if os(macOS)
// Copyright 2026 Crispvane Labs Contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import SwiftUI
import XCTest
@testable import SnipVaneMacApp

@MainActor
final class AppShortcutRegistryTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "com.crispvane.snipvane.shortcuts.tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testVanillaInstallHasZeroShortcutsAssignedByDefault() {
        let controller = AppShortcutController(userDefaults: defaults)

        XCTAssertTrue(controller.bindings.isEmpty)
        for action in AppShortcutAction.allCases {
            XCTAssertNil(controller.shortcut(for: action), "Expected \(action.title) to be unassigned by default")
            XCTAssertNil(controller.swiftUIShortcut(for: action))
            XCTAssertEqual(controller.displayText(for: action), "Unassigned")
        }
    }

    func testAlphabeticalActionsAreSortedStrictlyAscending() {
        let actions = AppShortcutAction.alphabeticalActions
        XCTAssertFalse(actions.isEmpty)
        let titles = actions.map(\.title)
        let sortedTitles = titles.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        XCTAssertEqual(titles, sortedTitles)
    }

    func testAssignPersistReassignConflictAndClearShortcuts() {
        let controller = AppShortcutController(userDefaults: defaults)
        let cmdShiftL = AppKeyShortcut(key: "l", command: true, shift: true)
        let cmdF = AppKeyShortcut(key: "f", command: true)

        XCTAssertEqual(cmdShiftL.displayString, "⇧⌘L")
        XCTAssertNotNil(cmdShiftL.swiftUIKeyboardShortcut)

        // Assign to Switch Light/Dark Modes
        XCTAssertNil(controller.setShortcut(cmdShiftL, for: .switchLightDarkModes))
        XCTAssertEqual(controller.shortcut(for: .switchLightDarkModes), cmdShiftL)
        XCTAssertEqual(controller.displayText(for: .switchLightDarkModes), "⇧⌘L")

        // Assign another shortcut to Focus Search
        XCTAssertNil(controller.setShortcut(cmdF, for: .focusSearch))
        XCTAssertEqual(controller.shortcut(for: .focusSearch), cmdF)

        // Relaunch restores persisted bindings
        let relaunched = AppShortcutController(userDefaults: defaults)
        XCTAssertEqual(relaunched.shortcut(for: .switchLightDarkModes), cmdShiftL)
        XCTAssertEqual(relaunched.shortcut(for: .focusSearch), cmdF)
        XCTAssertNil(relaunched.shortcut(for: .openHelpAndMacros))

        // Reassigning an already-used key combo automatically clears the previous owner
        let displaced = relaunched.setShortcut(cmdShiftL, for: .openShortcutKeysGuide)
        XCTAssertEqual(displaced, .switchLightDarkModes)
        XCTAssertNil(relaunched.shortcut(for: .switchLightDarkModes))
        XCTAssertEqual(relaunched.shortcut(for: .openShortcutKeysGuide), cmdShiftL)

        // Clear single shortcut
        relaunched.clearShortcut(for: .openShortcutKeysGuide)
        XCTAssertNil(relaunched.shortcut(for: .openShortcutKeysGuide))
        XCTAssertEqual(relaunched.shortcut(for: .focusSearch), cmdF)

        // Clear all restores vanilla unassigned defaults
        relaunched.clearAllShortcuts()
        XCTAssertTrue(relaunched.bindings.isEmpty)
        let afterClearAll = AppShortcutController(userDefaults: defaults)
        XCTAssertTrue(afterClearAll.bindings.isEmpty)
    }
}
#endif
