import XCTest
@testable import HyprOsX

final class ExternalCommandTests: XCTestCase {

    private func parse(_ s: String) -> ExternalCommand? {
        URL(string: s).flatMap(ExternalCommand.parse)
    }

    // MARK: - status bar links

    func testStatusLinksParse() {
        XCTAssertEqual(parse("hyprosx://workspace?n=4"), .workspace(4))
        XCTAssertEqual(parse("hyprosx://workspace/?n=10"), .workspace(10))
        XCTAssertEqual(parse("HYPROSX://Focus?workspace=1"), .focus(1))
        XCTAssertEqual(parse("hyprosx://focus?workspace=7&x=1"), .focus(7))
        for bad in ["hyprosx://workspace?n=0", "hyprosx://workspace?n=11", "hyprosx://workspace?n=-1",
                    "hyprosx://workspace?n=+4", "hyprosx://workspace?n=4.0", "hyprosx://workspace?n=",
                    "hyprosx://workspace?n=abc", "hyprosx://workspace?n=4&n=5", "hyprosx://workspace",
                    "hyprosx://workspace?workspace=4", "hyprosx://focus?n=4", "hyprosx://close?n=4",
                    "hyprosx://workspace/extra?n=4", "https://workspace?n=4",
                    "hyprosx://workspace?n=99999999999999999999"] {
            XCTAssertNil(parse(bad), bad)
        }
    }

    // MARK: - action links

    func testEveryActionLinkParses() {
        let cases: [(String, Action)] = [
            ("focusDirection?dir=left", .focusDirection(.left)),
            ("swapDirection?dir=right", .swapDirection(.right)),
            ("resizeDirection?dir=up", .resizeDirection(.up)),
            ("moveWindowToMonitor?dir=down", .moveWindowToMonitor(.down)),
            ("switchWorkspace?n=3", .switchWorkspace(3)),
            ("moveToWorkspace?n=10", .moveToWorkspace(10)),
            ("moveToWorkspaceAndFollow?n=1", .moveToWorkspaceAndFollow(1)),
            ("cycleWorkspace?delta=1", .cycleWorkspace(1)),
            ("cycleWorkspace?delta=-1", .cycleWorkspace(-1)),
            ("cycleWindowFocus?delta=1", .cycleWindowFocus(1)),
            ("cycleWindowFocus?delta=-1", .cycleWindowFocus(-1)),
            ("toggleFloating", .toggleFloating),
            ("toggleSplit", .toggleSplit),
            ("showKeybinds", .showKeybinds),
            ("showWorkspaceOverview", .showWorkspaceOverview),
            ("focusMenuBar", .focusMenuBar),
            ("focusFloating", .focusFloating),
            ("moveToNextEmptyWorkspace", .moveToNextEmptyWorkspace),
            ("toggleMaximize", .toggleMaximize),
            ("closeWindow", .closeWindow),
            ("toggleScratchpad", .toggleScratchpad),
            ("moveToScratchpad", .moveToScratchpad),
            ("toggleTiling", .toggleTiling),
            ("restoreLayout", .restoreLayout),
            ("retileAll", .retileAll),
        ]
        for (link, action) in cases {
            XCTAssertEqual(parse("hyprosx://action/\(link)"), .action(action), link)
        }
        // names and direction values ignore case; unknown query keys are ignored
        XCTAssertEqual(parse("hyprosx://ACTION/CycleWorkspace?delta=1"), .action(.cycleWorkspace(1)))
        XCTAssertEqual(parse("hyprosx://action/focusDirection?dir=LEFT"), .action(.focusDirection(.left)))
        XCTAssertEqual(parse("hyprosx://action/toggleSplit?from=btt"), .action(.toggleSplit))
    }

    // the link names are a public API: adding or renaming one fails here first
    func testLinkNamesArePinned() {
        XCTAssertEqual(ExternalCommand.actionNames, [
            "focusDirection", "swapDirection", "resizeDirection", "moveWindowToMonitor",
            "switchWorkspace", "moveToWorkspace", "moveToWorkspaceAndFollow",
            "cycleWorkspace", "cycleWindowFocus",
            "toggleFloating", "toggleSplit", "showKeybinds", "showWorkspaceOverview",
            "focusMenuBar", "focusFloating", "moveToNextEmptyWorkspace", "closeWindow",
            "toggleScratchpad", "moveToScratchpad", "toggleTiling", "restoreLayout", "retileAll",
            "toggleMaximize",
        ])
    }

    func testActionsThatRunProgramsOrOverwriteStateHaveNoLink() {
        for name in ["runCommand?label=x&command=/bin/ls", "runCommand", "launchApp?bundleID=com.apple.Safari",
                     "launchApp", "saveLayout"] {
            XCTAssertNil(parse("hyprosx://action/\(name)"), name)
        }
    }

    func testMalformedActionLinksAreNil() {
        for bad in ["hyprosx://action", "hyprosx://action/", "hyprosx://action/unknownThing",
                    // wire keys are not link names
                    "hyprosx://action/switchDesktop?n=3", "hyprosx://action/moveToDesktop?n=3",
                    "hyprosx://action/toggleSplit/extra", "hyprosx://action//toggleSplit",
                    "hyprosx://action/focusDirection", "hyprosx://action/focusDirection?dir=sideways",
                    "hyprosx://action/focusDirection?dir=left&dir=right",
                    "hyprosx://action/switchWorkspace", "hyprosx://action/switchWorkspace?n=0",
                    "hyprosx://action/switchWorkspace?n=11", "hyprosx://action/switchWorkspace?workspace=3",
                    "hyprosx://action/cycleWorkspace", "hyprosx://action/cycleWorkspace?delta=2",
                    "hyprosx://action/cycleWorkspace?delta=+1", "hyprosx://action/cycleWorkspace?delta=0",
                    "hyprosx://action/cycleWindowFocus", "hyprosx://action/cycleWindowFocus?delta=2",
                    "hyprosx://action/cycleWindowFocus?delta=0",
                    "https://action/toggleSplit"] {
            XCTAssertNil(parse(bad), bad)
        }
    }

    // MARK: - gates

    func testActionLinksNeedExternalControlAndStatusLinksTakeEither() {
        let action = ExternalCommand.action(.toggleSplit)
        XCTAssertFalse(ExternalCommand.isAllowed(action, externalControl: false, statusExport: false))
        XCTAssertFalse(ExternalCommand.isAllowed(action, externalControl: false, statusExport: true))
        XCTAssertTrue(ExternalCommand.isAllowed(action, externalControl: true, statusExport: false))
        for status in [ExternalCommand.workspace(2), .focus(2)] {
            XCTAssertFalse(ExternalCommand.isAllowed(status, externalControl: false, statusExport: false))
            XCTAssertTrue(ExternalCommand.isAllowed(status, externalControl: false, statusExport: true))
            XCTAssertTrue(ExternalCommand.isAllowed(status, externalControl: true, statusExport: false))
        }
    }

    // keybinds and links share this rule, so they can't drift apart
    func testOnlyPauseAndTheOverlaysRunWhilePaused() {
        XCTAssertTrue(WindowManager.runsWhilePaused(.toggleTiling))
        XCTAssertTrue(WindowManager.runsWhilePaused(.showKeybinds))
        XCTAssertTrue(WindowManager.runsWhilePaused(.showWorkspaceOverview))
        for action: Action in [.switchWorkspace(1), .cycleWorkspace(1), .closeWindow, .toggleScratchpad, .retileAll] {
            XCTAssertFalse(WindowManager.runsWhilePaused(action), "\(action)")
        }
    }

    // MARK: - setting

    func testSettingRoundTripsThroughMonitorConfigAndOffWritesNoKey() throws {
        let saved = try JSONDecoder().decode(SavedMonitorConfig.self, from: Data(#"""
        {"maxSplitsPerMonitor":{},"disabledMonitors":[],"externalControlEnabled":true}
        """#.utf8))
        XCTAssertEqual(saved.externalControlEnabled, true)
        let reloaded = try JSONDecoder().decode(SavedMonitorConfig.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.externalControlEnabled, true)

        let off = SavedMonitorConfig(maxSplitsPerMonitor: nil, disabledMonitors: nil)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(off)) as? [String: Any])
        XCTAssertNil(object["externalControlEnabled"])

        // a bad hand edit costs only this field
        let bad = try JSONDecoder().decode(SavedMonitorConfig.self, from: Data(#"""
        {"maxSplitsPerMonitor":{"DELL":2},"externalControlEnabled":"yes"}
        """#.utf8))
        XCTAssertNil(bad.externalControlEnabled)
        XCTAssertEqual(bad.maxSplitsPerMonitor, ["DELL": 2])
    }
}
