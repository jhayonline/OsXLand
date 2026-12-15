import Carbon
import XCTest
@testable import OsXLand

final class KeybindEditingTests: XCTestCase {
    private let toggle = Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: .superKey, action: .toggleFloating)
    private let cycle = Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: [.superKey, .shift], action: .focusFloating)
    private var cycleWithoutShift: Keybind {
        Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: .superKey, action: .focusFloating)
    }

    func testTheDefaultsHoldBothFloatingBinds() {
        XCTAssertTrue(Keybind.defaults.contains(toggle))
        XCTAssertTrue(Keybind.defaults.contains(cycle))
    }

    @MainActor
    func testDroppingShiftOntoAnotherBindsChordIsAConflict() {
        let vm = KeybindEditorViewModel()
        vm.load(cycle)
        vm.useShift = false

        XCTAssertEqual(vm.conflict(in: Keybind.defaults, editing: cycle, system: [], superKey: .capsLock), .osXLand(toggle))
    }

    @MainActor
    func testAnEditThatKeepsItsOwnChordIsNotAConflict() {
        let vm = KeybindEditorViewModel()
        vm.load(cycle)
        vm.selectedAction = .toggleTiling

        XCTAssertNil(vm.conflict(in: Keybind.defaults, editing: cycle, system: [], superKey: .capsLock))
    }

    @MainActor
    func testANewBindOnATakenChordIsAConflict() {
        let vm = KeybindEditorViewModel()
        vm.recordedKeyCode = UInt16(kVK_ANSI_T)
        vm.selectedAction = .closeWindow

        XCTAssertEqual(vm.conflict(in: Keybind.defaults, editing: nil, system: [], superKey: .capsLock), .osXLand(toggle))
    }

    func testAnEditReplacesTheEditedBindNotTheFirstOneOnItsChord() {
        let binds = [toggle, cycleWithoutShift]

        let edited = binds.replacingBind(cycleWithoutShift, with: cycle)

        XCTAssertEqual(edited, [toggle, cycle], "toggle floating survives the edit")
    }

    func testDeletingABindLeavesAnotherBindOnTheSameChord() {
        let binds = [toggle, cycleWithoutShift, cycleWithoutShift]

        XCTAssertEqual(binds.removingBind(cycleWithoutShift), [toggle])
    }
}
