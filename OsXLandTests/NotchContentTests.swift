import XCTest
@testable import OsXLand

final class NotchContentTests: XCTestCase {

    private typealias W = StatusSnapshot.Window

    // two screens: the laptop shows 2, the external shows 5
    private func snapshot(scratchpadVisible: Bool = false) -> StatusSnapshot {
        StatusSnapshot(
            focusedWorkspace: 2, focusedMonitor: "Built-in Retina Display",
            monitors: [
                .init(name: "Built-in Retina Display", visibleWorkspace: 2, focused: true),
                .init(name: "DELL", visibleWorkspace: 5, focused: false),
            ],
            workspaces: [
                .init(id: 1, name: nil, monitor: "Built-in Retina Display", visible: false,
                      windows: [W(id: 11, app: "Notes", bundleID: "com.apple.Notes", floating: false, focused: false)]),
                .init(id: 2, name: "web", monitor: "Built-in Retina Display", visible: true,
                      windows: [W(id: 21, app: "Safari", bundleID: "com.apple.Safari", floating: false, focused: true),
                                W(id: 22, app: "Mail", bundleID: "com.apple.mail", floating: false, focused: false)]),
                .init(id: 5, name: nil, monitor: "DELL", visible: true,
                      windows: [W(id: 51, app: "Terminal", bundleID: "com.apple.Terminal", floating: false, focused: false)]),
                .init(id: 6, name: nil, monitor: "DELL", visible: false, windows: []),
            ],
            scratchpad: [], scratchpadVisible: scratchpadVisible)
    }

    func testTheFocusedScreenShowsItsWorkspaceAndTheFocusedApp() throws {
        let c = try XCTUnwrap(NotchContent.build(from: snapshot(), screenIndex: 0))
        XCTAssertEqual(c.workspace, 2)
        XCTAssertEqual(c.workspaceName, "web")
        XCTAssertEqual(c.windowCount, 2)
        XCTAssertEqual(c.focusedApp, .init(name: "Safari", bundleID: "com.apple.Safari"))
        XCTAssertTrue(c.isFocusedScreen)
    }

    func testAnotherScreenShowsItsOwnWorkspaceWithoutAFocusedApp() throws {
        let c = try XCTUnwrap(NotchContent.build(from: snapshot(), screenIndex: 1))
        XCTAssertEqual(c.workspace, 5)
        XCTAssertNil(c.focusedApp)
        XCTAssertFalse(c.isFocusedScreen)
    }

    func testSlotsCoverEveryWorkspaceAndMarkWhereEachShows() throws {
        let c = try XCTUnwrap(NotchContent.build(from: snapshot(), screenIndex: 0))
        XCTAssertEqual(c.slots.map(\.id), Array(Constants.workspaceRange))
        let two = c.slots[1], five = c.slots[4], six = c.slots[5], nine = c.slots[8]
        XCTAssertTrue(two.isHere)
        XCTAssertFalse(two.isElsewhere)
        XCTAssertTrue(five.isElsewhere)
        XCTAssertFalse(five.isHomeHere)
        XCTAssertTrue(c.slots[0].isHomeHere)
        XCTAssertFalse(six.isOccupied)
        XCTAssertEqual(nine.windowCount, 0)
        XCTAssertEqual(c.slots[9].keyLabel, "0")
    }

    func testTheStripShowsOccupiedAndVisibleWorkspacesOnly() throws {
        let c = try XCTUnwrap(NotchContent.build(from: snapshot(), screenIndex: 0))
        XCTAssertEqual(c.stripSlots.map(\.id), [1, 2, 5])
    }

    func testAnEmptyVisibleWorkspaceStillShowsInTheStrip() throws {
        var s = snapshot()
        s = StatusSnapshot(focusedWorkspace: 6, focusedMonitor: "DELL",
                           monitors: [s.monitors[0], .init(name: "DELL", visibleWorkspace: 6, focused: true)],
                           workspaces: s.workspaces, scratchpad: [], scratchpadVisible: false)
        let c = try XCTUnwrap(NotchContent.build(from: s, screenIndex: 1))
        XCTAssertEqual(c.workspace, 6)
        XCTAssertEqual(c.windowCount, 0)
        XCTAssertTrue(c.stripSlots.contains { $0.id == 6 })
    }

    func testTheScratchpadIsReported() throws {
        XCTAssertTrue(try XCTUnwrap(NotchContent.build(from: snapshot(scratchpadVisible: true), screenIndex: 0)).scratchpadUp)
        XCTAssertFalse(try XCTUnwrap(NotchContent.build(from: snapshot(), screenIndex: 0)).scratchpadUp)
    }

    func testAScreenTheSnapshotDoesNotHaveGetsNothing() {
        XCTAssertNil(NotchContent.build(from: snapshot(), screenIndex: 2))
        XCTAssertNil(NotchContent.build(from: snapshot(), screenIndex: -1))
    }
}
