import XCTest
@testable import HyprOsX

final class NotchCaptureInteractionTests: XCTestCase {

    func testAScreenshotShowsAndPutsItselfAway() {
        var n = NotchInteraction()
        let effects = n.handle(.captureArrived)
        XCTAssertTrue(effects.contains(.start(.captureEnd, after: NotchInteraction.captureDuration)))
        XCTAssertEqual(n.presentation(hasContent: true), .capture)
        n.handle(.timerFired(.captureEnd))
        XCTAssertEqual(n.phase, .resting)
        XCTAssertEqual(n.presentation(hasContent: true), .compact)
    }

    func testHoveringHoldsTheScreenshotAndLeavingResumesTheCountdown() {
        var n = NotchInteraction()
        n.handle(.captureArrived)
        XCTAssertEqual(n.handle(.pointerEntered), [.cancel(.captureEnd)])
        // a countdown that fires late anyway is ignored while held
        n.handle(.timerFired(.captureEnd))
        XCTAssertEqual(n.phase, .capturing)
        XCTAssertEqual(n.handle(.pointerExited), [.start(.captureEnd, after: NotchInteraction.captureLinger)])
        n.handle(.timerFired(.captureEnd))
        XCTAssertEqual(n.phase, .resting)
    }

    func testAScreenshotUnderThePointerWaitsForItToLeave() {
        var n = NotchInteraction()
        n.handle(.pointerEntered)
        let effects = n.handle(.captureArrived)
        XCTAssertTrue(effects.contains(.cancel(.captureEnd)))
        XCTAssertFalse(effects.contains(.start(.captureEnd, after: NotchInteraction.captureDuration)))
        XCTAssertTrue(effects.contains(.cancel(.hoverDwell)))
    }

    func testAScreenshotReplacesTheSwitcherAndHoverDoesNotReopenIt() {
        var n = NotchInteraction()
        n.handle(.clicked)
        n.handle(.captureArrived)
        XCTAssertEqual(n.phase, .capturing)
        n.handle(.pointerEntered)
        n.handle(.timerFired(.hoverDwell))
        XCTAssertEqual(n.phase, .capturing)
        XCTAssertEqual(n.handle(.clicked), [], "the card's buttons take its clicks")
        XCTAssertEqual(n.handle(.clickedOutside), [], "a click elsewhere, maybe the next screenshot, keeps it")
        XCTAssertEqual(n.phase, .capturing)
    }

    func testWorkspaceSwitchesAndLostContentLeaveTheScreenshot() {
        var n = NotchInteraction()
        n.handle(.captureArrived)
        XCTAssertEqual(n.handle(.workspaceChanged), [])
        n.handle(.contentCleared)
        XCTAssertEqual(n.phase, .capturing)
        XCTAssertEqual(n.presentation(hasContent: false), .capture)
    }

    func testDismissingClosesAtOnce() {
        var n = NotchInteraction()
        n.handle(.captureArrived)
        XCTAssertEqual(n.handle(.captureDismissed), [.cancel(.captureEnd)])
        XCTAssertEqual(n.phase, .resting)
        XCTAssertEqual(n.handle(.captureDismissed), [], "nothing to dismiss")
    }
}

final class ScreenshotScanTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private var since: Date { now.addingTimeInterval(-60) }

    private func entry(_ name: String, ago: TimeInterval = 1, capture: Bool = true) -> ScreenshotScan.Entry {
        ScreenshotScan.Entry(name: name, created: now.addingTimeInterval(-ago), isCapture: capture)
    }

    func testANewMarkedImageIsAScreenshot() {
        let found = ScreenshotScan.newCaptures(in: [entry("Screenshot 1.png")], known: [], since: since, now: now)
        XCTAssertEqual(found.map(\.name), ["Screenshot 1.png"])
    }

    func testFilesThatAreNotNewScreenshotsAreSkipped() {
        let entries = [
            entry("download.png", capture: false),          // no capture mark
            entry(".Screenshot temp.png"),                  // still being written
            entry("Screen Recording.mov"),                  // not an image
            entry("Seen before.png"),                       // already there
            entry("Renamed old one.png", ago: 120),         // old file under a new name
            entry("Before start.heic", ago: 61),            // older than the watch
        ]
        let found = ScreenshotScan.newCaptures(in: entries, known: ["Seen before.png"], since: since, now: now)
        XCTAssertEqual(found, [])
    }

    func testSeveralComeOldestFirstWhateverTheirCase() {
        let entries = [entry("b.HEIC", ago: 1), entry("a.JPG", ago: 3), entry("c.png", ago: 2)]
        let found = ScreenshotScan.newCaptures(in: entries, known: [], since: since, now: now)
        XCTAssertEqual(found.map(\.name), ["a.JPG", "c.png", "b.HEIC"])
    }

    func testTheSaveFolder() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        XCTAssertEqual(ScreenshotLocation.resolve(configured: nil, home: home).path, "/Users/someone/Desktop")
        XCTAssertEqual(ScreenshotLocation.resolve(configured: "  ", home: home).path, "/Users/someone/Desktop")
        XCTAssertEqual(ScreenshotLocation.resolve(configured: "~/Pictures/Shots", home: home).path, "/Users/someone/Pictures/Shots")
        XCTAssertEqual(ScreenshotLocation.resolve(configured: "~", home: home).path, "/Users/someone")
        XCTAssertEqual(ScreenshotLocation.resolve(configured: "/Volumes/Work/caps", home: home).path, "/Volumes/Work/caps")
    }
}
