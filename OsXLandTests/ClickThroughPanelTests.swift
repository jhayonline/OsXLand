import AppKit
import XCTest
@testable import OsXLand

@MainActor
final class ClickThroughPanelTests: XCTestCase {
    func testAPanelReachingAboveTheMenuBarStaysWhereItWasPut() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let rect = NSRect(x: 40, y: screen.frame.maxY - 300, width: 400, height: 372)
        let panel = ClickThroughPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        XCTAssertEqual(panel.constrainFrameRect(rect, to: screen), rect)
        panel.setFrame(rect, display: false)
        XCTAssertEqual(panel.frame, rect)
    }
}
