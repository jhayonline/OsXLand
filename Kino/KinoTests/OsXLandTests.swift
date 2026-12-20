@testable import Kino
import XCTest

@MainActor final class OsXLandTests: XCTestCase {
    func testFullScreenWithoutOsXLandIsAlwaysTheMacOne() {
        for fills in [true, false] {
            for filled in [true, false] {
                XCTAssertEqual(FullScreenStep(isNative: false, isTiling: false, fillsScreen: fills, wasFilled: filled), .native)
            }
        }
    }

    func testFullScreenInATileAsksOsXLandAndGoesBack() {
        XCTAssertEqual(FullScreenStep(isNative: false, isTiling: true, fillsScreen: false, wasFilled: false), .fillTile)
        XCTAssertEqual(FullScreenStep(isNative: false, isTiling: true, fillsScreen: true, wasFilled: true), .restoreTile)
        XCTAssertEqual(FullScreenStep(isNative: false, isTiling: true, fillsScreen: false, wasFilled: true), .fillTile)
    }

    func testTheOnlyTileStillGetsRealFullScreenAndCanLeaveIt() {
        XCTAssertEqual(FullScreenStep(isNative: false, isTiling: true, fillsScreen: true, wasFilled: false), .native)
        XCTAssertEqual(FullScreenStep(isNative: true, isTiling: true, fillsScreen: true, wasFilled: true), .native)
    }

    func testATileWithGapsCountsAsFilled() {
        let area = CGRect(x: 0, y: 0, width: 1512, height: 944)
        XCTAssertTrue(FullScreenStep.fills(CGRect(x: 8, y: 8, width: 1496, height: 928), area))
        XCTAssertFalse(FullScreenStep.fills(CGRect(x: 8, y: 8, width: 744, height: 928), area))
    }

    func testDispatchReportsWhetherOsXLandAcceptedIt() async throws {
        XCTAssertNil(OsXLandLink.tool(in: nil))
        XCTAssertNil(OsXLandLink.tool(in: URL(filePath: "/System/Applications/Calculator.app")))
        let accepted = await OsXLandLink.dispatch("fullscreen", with: URL(filePath: "/usr/bin/true"))
        let refused = await OsXLandLink.dispatch("fullscreen", with: URL(filePath: "/usr/bin/false"))
        let missing = await OsXLandLink.dispatch("fullscreen", with: URL(filePath: "/nothing/here"))
        XCTAssertEqual([accepted, refused, missing], [true, false, false])
    }
}
