import XCTest
@testable import OsXLand

final class NotchGeometryTests: XCTestCase {
    private let macBook = NotchGeometry.ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
        safeAreaTop: 32, auxiliaryLeftWidth: 663.5, auxiliaryRightWidth: 663.5)

    private let external = NotchGeometry.ScreenMetrics(
        frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
        safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil)

    func testAHousingIsMeasuredFromTheAreasBesideIt() {
        let g = NotchGeometry.measure(macBook)
        XCTAssertEqual(g.kind, .hardware)
        XCTAssertEqual(g.rest, CGRect(x: 663.5, y: 950, width: 185, height: 32))
        XCTAssertEqual(g.topY, 982)
    }

    func testAHousingOffTheOriginKeepsItsScreenOffset() {
        var shifted = macBook
        shifted.frame.origin = CGPoint(x: -1512, y: 300)
        shifted.visibleFrame.origin = CGPoint(x: -1512, y: 300)
        let g = NotchGeometry.measure(shifted)
        XCTAssertEqual(g.rest.minX, -1512 + 663.5)
        XCTAssertEqual(g.topY, 1282)
    }

    func testAScreenWithoutAHousingGetsAPillInsideTheMenuBar() {
        let g = NotchGeometry.measure(external)
        XCTAssertEqual(g.kind, .pill)
        XCTAssertEqual(g.menuBarHeight, 25)
        XCTAssertEqual(g.rest.height, 19)
        XCTAssertEqual(g.rest.midX, 1512 + 1280)
        XCTAssertEqual(g.topY, 1437)
        XCTAssertEqual(g.rest.maxY, g.topY)
        XCTAssertGreaterThanOrEqual(g.rest.minY, external.visibleFrame.maxY)
    }

    func testAnAutoHiddenMenuBarStillGetsAUsablePill() {
        var hidden = external
        hidden.visibleFrame = hidden.frame
        let g = NotchGeometry.measure(hidden)
        XCTAssertEqual(g.kind, .pill)
        XCTAssertEqual(g.rest.height, NotchGeometry.defaultMenuBarHeight - 2 * NotchGeometry.pillInset)
    }

    func testMissingSideAreasFallBackToAPill() {
        var odd = macBook
        odd.auxiliaryRightWidth = nil
        XCTAssertEqual(NotchGeometry.measure(odd).kind, .pill)
    }

    func testPresentationsGrowInOrder() {
        let layout = NotchLayout(geometry: .measure(macBook))
        let sizes = [NotchPresentation.rest, .compact, .peek, .expanded].map(layout.bodySize)
        for (smaller, larger) in zip(sizes, sizes.dropFirst()) {
            XCTAssertLessThanOrEqual(smaller.width, larger.width)
            XCTAssertLessThanOrEqual(smaller.height, larger.height)
        }
        XCTAssertEqual(sizes[0], CGSize(width: 185, height: 32))
    }

    func testEarsOnlyWidenForAnActivityThatNeedsTheRoom() {
        var layout = NotchLayout(geometry: .measure(macBook))
        XCTAssertEqual(layout.bodySize(.compact).width, 185 + 2 * 26)
        layout.wideEars = true
        XCTAssertEqual(layout.bodySize(.compact).width, 185 + 2 * 38)

        XCTAssertTrue(NotchActivity.recording(since: Date()).needsWideEars)
        XCTAssertTrue(NotchActivity.devices(camera: true, microphone: true, app: nil).needsWideEars)
        XCTAssertFalse(NotchActivity.devices(camera: false, microphone: true, app: nil).needsWideEars)
    }

    func testTheShapeHangsFromTheTopCentredOnTheHousing() {
        let layout = NotchLayout(geometry: .measure(macBook))
        for presentation in [NotchPresentation.rest, .compact, .peek, .expanded, .capture, .drop] {
            let frame = layout.shapeFrame(presentation)
            XCTAssertEqual(frame.maxY, 982, "\(presentation)")
            XCTAssertEqual(frame.midX, 663.5 + 92.5, accuracy: 0.001, "\(presentation)")
        }
        XCTAssertEqual(layout.shapeFrame(.rest).width, 185 + 2 * layout.topFlare)
    }

    func testThePanelHoldsEveryPresentation() {
        for screen in [macBook, external] {
            let layout = NotchLayout(geometry: .measure(screen))
            let panel = layout.panelFrame()
            for presentation in [NotchPresentation.rest, .compact, .peek, .expanded, .capture, .drop] {
                XCTAssertTrue(panel.contains(layout.shapeFrame(presentation)), "\(presentation)")
            }
            XCTAssertEqual(panel.maxY, screen.frame.maxY, accuracy: 0.001)
        }
    }

    func testAPillsHitAreaReachesTheScreenTop() {
        let layout = NotchLayout(geometry: .measure(external))
        XCTAssertGreaterThanOrEqual(layout.hitFrame(.compact).maxY, external.frame.maxY)
    }
}
