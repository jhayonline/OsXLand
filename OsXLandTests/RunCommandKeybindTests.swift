import XCTest
@testable import OsXLand

final class RunCommandKeybindTests: XCTestCase {
    func testRunCommandFilesUnderApps() {
        XCTAssertEqual(
            KeybindCategory.from(.runCommand(label: "x", command: "/usr/bin/true")), .apps)
    }

    func testRowUsesTheLabelWhenThereIsOne() {
        let bind = Keybind(keyCode: 1, modifiers: .superKey,
                           action: .runCommand(label: "  Screenshot  ",
                                               command: "/usr/sbin/screencapture -i"))
        XCTAssertEqual(bind.actionDescription, "Screenshot")
        XCTAssertEqual(bind.actionIcon, "terminal")
    }

    func testRowFallsBackToTheProgramBasename() {
        let bind = Keybind(keyCode: 1, modifiers: .superKey,
                           action: .runCommand(label: "", command: "/usr/sbin/screencapture -i"))
        XCTAssertEqual(bind.actionDescription, "Run screencapture")
    }

    func testRowFallsBackAgainWhenTheCommandCannotBeParsed() {
        let bind = Keybind(keyCode: 1, modifiers: .superKey,
                           action: .runCommand(label: "", command: #"   "unbalanced"#))
        XCTAssertEqual(bind.actionDescription, "Run command")
    }

}
