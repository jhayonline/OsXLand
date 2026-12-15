import XCTest
import Carbon
@testable import OsXLand

final class SuperKeyPickerTests: XCTestCase {
    private let dropped: [SuperKey] = [
        .tab, .grave, .leftShift, .rightShift, .leftControl, .rightControl
    ]

    // MARK: offered choices

    func testPickerOffersTheAgreedKeysInOrder() {
        XCTAssertEqual(SuperKey.pickerChoices, [
            .capsLock, .backslash,
            .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
            .leftOption, .rightOption, .leftCommand, .rightCommand
        ])
    }

    func testDefaultKeyIsOfferedFirst() {
        XCTAssertEqual(SuperKey.pickerChoices.first, UserConfigDefaults.superKey)
        XCTAssertTrue(UserConfigDefaults.superKey.isOffered)
    }

    func testDroppedKeysAreNotOffered() {
        for key in dropped {
            XCTAssertFalse(key.isOffered, "\(key) should not be offered")
        }
    }

    func testEveryCaseIsEitherOfferedOrDropped() {
        let offered = Set(SuperKey.pickerChoices)
        XCTAssertEqual(offered.count, SuperKey.pickerChoices.count, "no duplicate choices")
        XCTAssertTrue(offered.isDisjoint(with: dropped))
        XCTAssertEqual(offered.union(dropped), Set(SuperKey.allCases))
    }

    // MARK: picker rows

    func testOfferedKeyShowsOnlyTheChoices() {
        for key in SuperKey.pickerChoices {
            XCTAssertEqual(SuperKey.pickerRows(for: key), SuperKey.pickerChoices, "\(key)")
        }
    }

    func testDroppedKeyKeepsOneRowAtTheEnd() {
        for key in dropped {
            let rows = SuperKey.pickerRows(for: key)
            XCTAssertEqual(rows, SuperKey.pickerChoices + [key], "\(key)")
            XCTAssertEqual(rows.filter { $0 == key }.count, 1, "\(key)")
        }
    }

    func testDroppedRowGoesAwayOnceAnotherKeyIsPicked() {
        XCTAssertTrue(SuperKey.pickerRows(for: .tab).contains(.tab))
        XCTAssertFalse(SuperKey.pickerRows(for: .capsLock).contains(.tab))
        XCTAssertFalse(SuperKey.pickerRows(for: .leftOption).contains(.rightShift))
    }

    // MARK: not-recommended note

    func testOfferedKeysHaveNoNotRecommendedNote() {
        for key in SuperKey.pickerChoices {
            XCTAssertNil(key.notRecommendedNote, "\(key)")
        }
    }

    func testDroppedKeysHaveOnePlainSentence() {
        for key in dropped {
            guard let note = key.notRecommendedNote else {
                XCTFail("missing note for \(key)")
                continue
            }
            XCTAssertTrue(note.contains(" is no longer recommended as the SUPER key because "), note)
            XCTAssertTrue(note.hasSuffix("."), note)
            XCTAssertEqual(note.filter { $0 == "." }.count, 1, "one sentence: \(note)")
            XCTAssertNil(key.leftModifierNote, "\(key)")
        }
    }

    func testNoteGivesTheRightReason() {
        for key in [SuperKey.leftShift, .rightShift] {
            XCTAssertTrue(key.notRecommendedNote?.contains("add Shift to SUPER") == true, "\(key)")
        }
        for key in [SuperKey.leftControl, .rightControl] {
            XCTAssertTrue(key.notRecommendedNote?.contains("add Control to SUPER") == true, "\(key)")
        }
        XCTAssertEqual(SuperKey.tab.notRecommendedNote,
                       "Tab is no longer recommended as the SUPER key because it blocks the default SUPER+Tab and SUPER+Shift+Tab shortcuts that cycle workspaces.")
        XCTAssertEqual(SuperKey.grave.notRecommendedNote,
                       "Backtick (`) is no longer recommended as the SUPER key because it blocks the default SUPER+` shortcut that focuses the menu bar.")
    }

    // the tab and backtick notes name these binds, so they must stay defaults
    func testBindsNamedByTheTabAndBacktickNotesAreDefaults() {
        let defaults = Keybind.defaults
        XCTAssertTrue(defaults.contains(Keybind(keyCode: UInt16(kVK_Tab), modifiers: .superKey,
                                                action: .cycleWorkspace(1))))
        XCTAssertTrue(defaults.contains(Keybind(keyCode: UInt16(kVK_Tab), modifiers: [.superKey, .shift],
                                                action: .cycleWorkspace(-1))))
        XCTAssertTrue(defaults.contains(Keybind(keyCode: UInt16(kVK_ANSI_Grave), modifiers: .superKey,
                                                action: .focusMenuBar)))
    }

    // MARK: left-hand modifier note

    func testOnlyLeftOptionAndLeftCommandGetTheLeftModifierNote() {
        for key in SuperKey.allCases {
            if key == .leftOption || key == .leftCommand {
                XCTAssertNotNil(key.leftModifierNote, "\(key)")
            } else {
                XCTAssertNil(key.leftModifierNote, "\(key)")
            }
        }
    }

    func testLeftModifierNoteIsShortAndPointsToTheRightKey() {
        for (key, glyph) in [(SuperKey.leftOption, "⌥"), (.leftCommand, "⌘")] {
            let note = key.leftModifierNote ?? ""
            XCTAssertTrue(note.hasPrefix("With the left \(glyph) as SUPER, "), note)
            XCTAssertTrue(note.hasSuffix("Use the right \(glyph) for them."), note)
            XCTAssertEqual(note.filter { $0 == "." }.count, 2, "two sentences: \(note)")
            XCTAssertFalse(note.contains("no longer recommended"), note)
        }
    }

    // the named examples must be keys the defaults bind with plain SUPER,
    // or the note would promise a clash that isn't there
    func testLeftModifierExamplesAreBoundByTheDefaults() {
        let superOnly = Set(Keybind.defaults.filter { $0.modifiers == .superKey }.map(\.keyCode))
        let optionExamples: [(String, Int)] = [("⌥←", kVK_LeftArrow), ("⌥→", kVK_RightArrow)]
        let commandExamples: [(String, Int)] = [
            ("⌘S", kVK_ANSI_S), ("⌘T", kVK_ANSI_T), ("⌘W", kVK_ANSI_W),
            ("⌘1–9", kVK_ANSI_1), ("⌘1–9", kVK_ANSI_5), ("⌘1–9", kVK_ANSI_9)
        ]
        for (key, examples) in [(SuperKey.leftOption, optionExamples), (.leftCommand, commandExamples)] {
            let note = key.leftModifierNote ?? ""
            for (label, keyCode) in examples {
                XCTAssertTrue(note.contains(label), "\(label) missing from \(note)")
                XCTAssertTrue(superOnly.contains(UInt16(keyCode)), "\(label) is not a default SUPER bind")
            }
        }
    }

    // MARK: config decoding

    func testDroppedKeysKeepTheirRawValues() {
        XCTAssertEqual(dropped.map(\.rawValue), [
            "tab", "grave", "leftShift", "rightShift", "leftControl", "rightControl"
        ])
    }

    func testDroppedKeysStillDecodeAndRoundTrip() throws {
        for key in dropped {
            let json = """
            {"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true,"hyprKey":"\(key.rawValue)"}
            """
            let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
            XCTAssertEqual(saved.superKey, key)

            let encoded = try JSONEncoder().encode(saved)
            XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains("\"hyprKey\":\"\(key.rawValue)\""))
            let again = try JSONDecoder().decode(SavedConfig.self, from: encoded)
            XCTAssertEqual(again.superKey, key)
        }
    }

    // paused, a key that types or toggles goes back to macOS (#94); the
    // rest have no other job and keep SUPER+P working
    func testOnlyKeysWithNoOtherJobKeepShortcutsWhilePaused() {
        let givenBack: Set<SuperKey> = [.capsLock, .tab, .grave, .backslash]
        for key in SuperKey.allCases {
            XCTAssertEqual(key.keepsShortcutsWhilePaused, !givenBack.contains(key), key.rawValue)
        }
    }

    // why the cases stay: an unknown value falls back to the default SUPER
    // key, so removing a case would quietly move its users to Caps Lock
    func testUnknownSuperKeyFallsBackToTheDefaultKey() throws {
        let json = """
        {"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true,"hyprKey":"leftHyper"}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertNil(saved.superKey)
        XCTAssertEqual(saved.superKey ?? UserConfigDefaults.superKey, .capsLock)
    }
}
