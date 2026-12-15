import XCTest
@testable import OsXLand

final class WorkspaceSlidePlanTests: XCTestCase {
    func testAHigherWorkspaceSlidesForward() {
        XCTAssertTrue(WorkspaceSlidePlan.forward(from: 1, to: 3, hint: nil))
        XCTAssertFalse(WorkspaceSlidePlan.forward(from: 5, to: 2, hint: nil))
    }

    func testCyclingKeepsItsDirectionAcrossTheWrap() {
        XCTAssertTrue(WorkspaceSlidePlan.forward(from: 9, to: 1, hint: true))
        XCTAssertFalse(WorkspaceSlidePlan.forward(from: 1, to: 9, hint: false))
    }

    func testTheCaptureRectIsMeasuredFromTheTopOfTheScreen() {
        let screen = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let region = CGRect(x: 1512, y: 0, width: 1920, height: 1055)
        XCTAssertEqual(WorkspaceSlidePlan.sourceRect(for: region, on: screen),
                       CGRect(x: 0, y: 25, width: 1920, height: 1055))
    }
}
