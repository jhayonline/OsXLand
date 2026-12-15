import XCTest
@testable import OsXLand

final class FocusPollGateTests: XCTestCase {
    private func needsPoll(_ id: CGWindowID?, known: Set<CGWindowID> = [1, 2, 3],
                           hidden: Set<CGWindowID> = [2], visible: Set<CGWindowID> = [1, 2],
                           scratchpadUp: Bool = false) -> Bool {
        FocusPollGate.needsPoll(focusedID: id, scratchpadUp: scratchpadUp, known: known, hidden: hidden,
                                onVisibleWorkspace: { visible.contains($0) })
    }

    func testKnownVisibleWindowSkipsThePoll() {
        XCTAssertFalse(needsPoll(1))
    }

    func testScratchpadUpAlwaysPolls() {
        XCTAssertTrue(needsPoll(1, scratchpadUp: true), "focus behind the scrim has to come back")
    }

    func testUnreadFocusPolls() {
        XCTAssertTrue(needsPoll(nil))
    }

    func testUnknownWindowPolls() {
        XCTAssertTrue(needsPoll(9), "a window that announces itself only through focus")
    }

    func testHiddenWindowPolls() {
        XCTAssertTrue(needsPoll(2))
    }

    func testWindowOnAHiddenWorkspacePolls() {
        XCTAssertTrue(needsPoll(3), "park repair must see it pulled on screen")
    }

    func testFocusOnANewWindowOnScreenPollsAtOnce() {
        func delay(_ id: CGWindowID?, known: Set<CGWindowID> = [], filtered: Set<CGWindowID> = [],
                   onScreen: Set<CGWindowID> = [7]) -> TimeInterval {
            FocusPollGate.delay(focusedID: id, known: known, filtered: filtered,
                                onScreen: { onScreen }, usual: 0.15)
        }
        XCTAssertEqual(delay(7), 0, "a terminal just opened: tile it before it lingers at the app's spot")
        XCTAssertEqual(delay(7, known: [7]), 0.15)
        XCTAssertEqual(delay(7, filtered: [7]), 0.15, "a window discovery turned down waits as before")
        XCTAssertEqual(delay(8), 0.15, "not on screen yet")
        XCTAssertEqual(delay(nil), 0.15)
    }
}
