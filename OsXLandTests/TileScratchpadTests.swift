import XCTest
import Cocoa
@testable import OsXLand

final class TileScratchpadTests: XCTestCase {
    private var displayManager: DisplayManager!
    private var engine: TilingEngine!
    private var screen: NSScreen!

    override func setUpWithError() throws {
        displayManager = DisplayManager()
        engine = TilingEngine(displayManager: displayManager,
                              frameSizingIOFactory: acceptingFrameSizingIOFactory())
        guard let main = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("no NSScreen available — test requires a display")
        }
        screen = main
    }

    private func ws0Tree() -> BSPTree? {
        engine.existingTree(forWorkspace: ScratchpadID.main.workspace, screen: screen)
    }

    func testTiledRectsStayWithinCustomRect() {
        let region = CGRect(x: 300, y: 200, width: 1200, height: 700)
        let rejects = engine.tileScratchpad([makeWindow(id: 1), makeWindow(id: 2), makeWindow(id: 3)],
                                            id: .main, screen: screen, in: region)
        XCTAssertTrue(rejects.isEmpty)

        let rects = engine.scratchpadTileRects(id: .main, screen: screen, in: region)
        XCTAssertEqual(rects.count, 3)
        for (_, r) in rects {
            XCTAssertTrue(region.insetBy(dx: -1, dy: -1).contains(r),
                          "tile rect \(r) escaped custom region \(region)")
        }
    }

    func testMembershipDiffAddsAndRemoves() {
        let region = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        engine.tileScratchpad([makeWindow(id: 1), makeWindow(id: 2)], id: .main, screen: screen, in: region)
        XCTAssertEqual(Set(ws0Tree()?.allWindows.map(\.windowID) ?? []), [1, 2])

        engine.tileScratchpad([makeWindow(id: 2), makeWindow(id: 3)], id: .main, screen: screen, in: region)
        XCTAssertEqual(Set(ws0Tree()?.allWindows.map(\.windowID) ?? []), [2, 3])
    }

    func testEmptyMembersEmptiesTree() {
        let region = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        engine.tileScratchpad([makeWindow(id: 1)], id: .main, screen: screen, in: region)
        XCTAssertEqual(ws0Tree()?.allWindows.count, 1)

        engine.tileScratchpad([], id: .main, screen: screen, in: region)
        XCTAssertTrue(ws0Tree()?.allWindows.isEmpty ?? true)
    }

    func testRejectOnFullReturnsWindowAndDoesNotAutoFloat() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 1

        let region = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let rejects = engine.tileScratchpad([makeWindow(id: 1), makeWindow(id: 2), makeWindow(id: 3)],
                                            id: .main, screen: screen, in: region)

        XCTAssertEqual(rejects.map(\.windowID), [3])
        XCTAssertEqual(Set(ws0Tree()?.allWindows.map(\.windowID) ?? []), [1, 2])
    }

    func testOtherScratchpadTreesDroppedOnRetile() throws {
        let region = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        engine.tileScratchpad([makeWindow(id: 1), makeWindow(id: 2)], id: .main, screen: screen, in: region)
        engine.tileScratchpad([makeWindow(id: 1), makeWindow(id: 2)], id: .main, screen: screen, in: region)

        XCTAssertNotNil(ws0Tree())
        XCTAssertEqual(Set(ws0Tree()?.allWindows.map(\.windowID) ?? []), [1, 2])
    }
}
