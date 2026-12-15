import Carbon
import XCTest
@testable import OsXLand

final class KeyConflictTests: XCTestCase {
    private let workspace3 = Keybind(keyCode: UInt16(kVK_ANSI_3), modifiers: .superKey, action: .switchWorkspace(3))
    private let spotlight = SystemShortcut(keyCode: UInt16(kVK_Space), modifiers: .command, name: "Show Spotlight search")

    private func check(_ keyCode: Int, _ modifiers: ModifierFlags,
                       editing: Keybind? = nil,
                       binds: [Keybind]? = nil,
                       system: [SystemShortcut]? = [],
                       superKey: SuperKey = .capsLock) -> KeyConflict? {
        KeyConflict.check(keyCode: UInt16(keyCode), modifiers: modifiers, editing: editing,
                          binds: binds ?? [workspace3], system: system, superKey: superKey)
    }

    private func apiEntry(_ keyCode: Int, _ carbon: Int, enabled: Bool = true) -> [String: Any] {
        [kHISymbolicHotKeyCode as String: keyCode,
         kHISymbolicHotKeyModifiers as String: carbon,
         kHISymbolicHotKeyEnabled as String: enabled]
    }

    func testAOsXLandClashNamesTheChordAndTheAction() {
        let conflict = check(kVK_ANSI_3, .superKey)
        XCTAssertEqual(conflict, .osXLand(workspace3))
        XCTAssertEqual(conflict?.message, "Taken by SUPER+3: Switch to Workspace 3")
    }

    func testTheChordTextNamesEveryModifier() {
        let bind = Keybind(keyCode: UInt16(kVK_Space), modifiers: [.control, .option], action: .toggleFloating)
        XCTAssertEqual(bind.chordText, "Ctrl+Opt+Space")
        let send = Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: [.superKey, .shift], action: .moveToScratchpad)
        XCTAssertEqual(send.chordText, "SUPER+Shift+S")
    }

    func testOsXLandIsCheckedBeforeMacOS() {
        let cmdSpace = Keybind(keyCode: UInt16(kVK_Space), modifiers: .command, action: .toggleFloating)
        XCTAssertEqual(check(kVK_Space, .command, binds: [cmdSpace], system: [spotlight]), .osXLand(cmdSpace))
    }

    func testAMacOSClashNamesTheShortcut() {
        let conflict = check(kVK_Space, .command, system: [spotlight])
        XCTAssertEqual(conflict, .macOS(name: "Show Spotlight search"))
        XCTAssertEqual(conflict?.message, "Taken by macOS: Show Spotlight search")
    }

    func testAnUnnamedMacOSShortcutStillBlocks() {
        let unnamed = SystemShortcut(keyCode: UInt16(kVK_Tab), modifiers: .command, name: nil)
        let conflict = check(kVK_Tab, .command, system: [unnamed])
        XCTAssertEqual(conflict, .macOS(name: nil))
        XCTAssertEqual(conflict?.message, "Taken by a macOS shortcut")
    }

    func testTheReaderNamesAShortcutOnItsDefaultChord() {
        let system = SystemShortcuts.parse(apiEntries: [apiEntry(kVK_Space, cmdKey)], userEntries: nil)
        XCTAssertEqual(system, [spotlight])
    }

    func testTheReaderNamesAShortcutTheUserMoved() {
        let user: [String: Any] = ["64": ["enabled": true,
                                          "value": ["parameters": [115, kVK_ANSI_S, (1 << 18) | (1 << 19)],
                                                    "type": "standard"]]]
        let system = SystemShortcuts.parse(apiEntries: [apiEntry(kVK_ANSI_S, controlKey | optionKey)],
                                           userEntries: user)
        XCTAssertEqual(check(kVK_ANSI_S, [.control, .option], system: system),
                       .macOS(name: "Show Spotlight search"))
    }

    func testArrowsIgnoreTheFnBitAndOtherKeysNeedFn() {
        let fn = Int(kEventKeyModifierFnMask)
        let system = SystemShortcuts.parse(apiEntries: [
            apiEntry(kVK_UpArrow, controlKey | fn),
            apiEntry(kVK_ANSI_F, controlKey | fn),
        ], userEntries: nil)
        XCTAssertEqual(check(kVK_UpArrow, .control, system: system), .macOS(name: "Mission Control"))
        XCTAssertNil(check(kVK_ANSI_F, .control, system: system))
    }

    func testAGlobeTileDoesNotNamePlainControlArrow() {
        let fn = Int(kEventKeyModifierFnMask)
        let ctrlFnLeft = ["enabled": true,
                          "value": ["parameters": [65535, kVK_LeftArrow, (1 << 23) | (1 << 18)],
                                    "type": "standard"]] as [String: Any]
        let user: [String: Any] = ["79": ["enabled": false], "240": ctrlFnLeft]
        let system = SystemShortcuts.parse(apiEntries: [apiEntry(kVK_LeftArrow, controlKey | fn)],
                                           userEntries: user)
        XCTAssertEqual(check(kVK_LeftArrow, .control, system: system), .macOS(name: nil))
    }

    func testAShortcutWithNoKeyIsSkipped() {
        XCTAssertEqual(SystemShortcuts.parse(apiEntries: [apiEntry(0xFFFF, 0)], userEntries: nil), [])
    }

    func testADisabledMacOSShortcutIsFree() {
        let system = SystemShortcuts.parse(apiEntries: [apiEntry(kVK_Space, cmdKey, enabled: false)],
                                           userEntries: nil)
        XCTAssertEqual(system, [])
        XCTAssertNil(check(kVK_Space, .command, system: system))
    }

    func testADisabledShortcutDoesNotLendItsName() {
        let user: [String: Any] = ["64": ["enabled": false]]
        let system = SystemShortcuts.parse(apiEntries: [apiEntry(kVK_Space, cmdKey)], userEntries: user)
        XCTAssertEqual(check(kVK_Space, .command, system: system), .macOS(name: nil))
    }

    func testKeepingTheEditedBindsChordIsNotAConflict() {
        XCTAssertNil(check(kVK_ANSI_3, .superKey, editing: workspace3))
    }

    func testASavedBindOnAMacOSChordIsNotCheckedAgain() {
        let saved = Keybind(keyCode: UInt16(kVK_Space), modifiers: .command, action: .toggleFloating)
        XCTAssertNil(check(kVK_Space, .command, editing: saved, binds: [saved], system: [spotlight]))
    }

    func testASavedDuplicateChordIsLeftAlone() {
        let other = Keybind(keyCode: UInt16(kVK_ANSI_3), modifiers: .superKey, action: .toggleSplit)
        XCTAssertNil(check(kVK_ANSI_3, .superKey, editing: other, binds: [workspace3, other]))
    }

    func testMovingTheEditedBindOntoATakenChordIsAConflict() {
        let other = Keybind(keyCode: UInt16(kVK_ANSI_4), modifiers: .superKey, action: .switchWorkspace(4))
        XCTAssertEqual(check(kVK_ANSI_3, .superKey, editing: other, binds: [workspace3, other]), .osXLand(workspace3))
    }

    func testAnUnreadableReadReturnsNil() {
        XCTAssertNil(SystemShortcuts.read(apiEntries: { nil }, userEntries: { nil }))
    }

    func testAnUnreadableReadFallsBackToOsXLandOnly() {
        XCTAssertNil(check(kVK_Space, .command, system: nil))
        XCTAssertNil(check(kVK_ANSI_Q, .command, system: nil), "the app menu list is part of the macOS read")
        XCTAssertEqual(check(kVK_ANSI_3, .superKey, system: nil), .osXLand(workspace3))
    }

    func testAReadableReadAddsTheAppMenuShortcuts() {
        let system = SystemShortcuts.read(apiEntries: { [] }, userEntries: { nil })
        XCTAssertEqual(check(kVK_ANSI_Q, .command, system: system), .macOS(name: "Quit"))
        XCTAssertEqual(check(kVK_Escape, [.command, .option], system: system), .macOS(name: "Force Quit"))
    }

    func testASuperChordCantClashWithMacOSWhenSuperIsNotAModifier() {
        let cmdSpace = SystemShortcut(keyCode: UInt16(kVK_Space), modifiers: [.command, .shift], name: "x")
        XCTAssertNil(check(kVK_Space, [.superKey, .shift], system: [cmdSpace]))
    }

    func testAModifierSuperKeyStandsInForThatModifier() {
        XCTAssertEqual(check(kVK_Space, .superKey, system: [spotlight], superKey: .leftCommand),
                       .macOS(name: "Show Spotlight search"))
    }

    func testABareLetterNeedsAModifier() {
        XCTAssertEqual(check(kVK_ANSI_G, []), .needsModifier)
        XCTAssertEqual(check(kVK_ANSI_G, .shift), .needsModifier)
        XCTAssertNil(check(kVK_ANSI_G, .option))
    }

    func testABareFKeyIsAllowed() {
        XCTAssertNil(check(kVK_F13, []))
    }

    @MainActor
    func testTheKeybindEditorRefusesAMacOSChord() {
        let vm = KeybindEditorViewModel()
        vm.recordedKeyCode = UInt16(kVK_Space)
        vm.useSuper = false
        vm.useCommand = true
        XCTAssertEqual(vm.conflict(in: [], editing: nil, system: [spotlight], superKey: .capsLock),
                       .macOS(name: "Show Spotlight search"))
    }

    func testEveryNamedIdIsListedOnce() {
        let ids = SystemShortcuts.named.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)
    }
}
