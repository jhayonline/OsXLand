import XCTest
@testable import OsXLand

final class ScreenRecordingTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testTwoReadingsStartARecordingDatedFromTheFirst() {
        var detector = ScreenRecordingDetector()
        XCTAssertFalse(detector.sample(watcherPresent: true, ownCapture: false, at: at(0)))
        XCTAssertFalse(detector.isRecording)
        XCTAssertTrue(detector.sample(watcherPresent: true, ownCapture: false, at: at(1)))
        XCTAssertEqual(detector.since, at(0))
    }

    func testOneStrayReadingChangesNothing() {
        var detector = ScreenRecordingDetector()
        detector.sample(watcherPresent: true, ownCapture: false, at: at(0))
        detector.sample(watcherPresent: false, ownCapture: false, at: at(1))
        detector.sample(watcherPresent: true, ownCapture: false, at: at(2))
        XCTAssertFalse(detector.isRecording)
    }

    func testTwoQuietReadingsEndIt() {
        var detector = ScreenRecordingDetector()
        detector.sample(watcherPresent: true, ownCapture: false, at: at(0))
        detector.sample(watcherPresent: true, ownCapture: false, at: at(1))
        detector.sample(watcherPresent: true, ownCapture: false, at: at(2))
        XCTAssertFalse(detector.sample(watcherPresent: false, ownCapture: false, at: at(3)))
        XCTAssertTrue(detector.isRecording)
        XCTAssertTrue(detector.sample(watcherPresent: false, ownCapture: false, at: at(4)))
        XCTAssertNil(detector.since)
    }

    func testOsXLandsOwnStreamIsNotARecording() {
        var detector = ScreenRecordingDetector()
        for s in 0..<4 { detector.sample(watcherPresent: true, ownCapture: true, at: at(Double(s))) }
        detector.sample(watcherPresent: true, ownCapture: false, at: at(4))
        XCTAssertFalse(detector.isRecording)
        detector.sample(watcherPresent: false, ownCapture: false, at: at(6))
        detector.sample(watcherPresent: false, ownCapture: false, at: at(7))
        XCTAssertFalse(detector.isRecording)
    }

    func testARecordingKeepsGoingWhileOsXLandStreams() {
        var detector = ScreenRecordingDetector()
        detector.sample(watcherPresent: true, ownCapture: false, at: at(0))
        detector.sample(watcherPresent: true, ownCapture: false, at: at(1))
        for s in 2..<6 { detector.sample(watcherPresent: false, ownCapture: true, at: at(Double(s))) }
        XCTAssertEqual(detector.since, at(0))
    }

    func testARecordingAfterOurStreamStopsIsSeen() {
        var detector = ScreenRecordingDetector()
        detector.sample(watcherPresent: true, ownCapture: true, at: at(0))
        detector.sample(watcherPresent: true, ownCapture: false, at: at(3))
        detector.sample(watcherPresent: true, ownCapture: false, at: at(4))
        XCTAssertEqual(detector.since, at(3))
    }

    func testClockText() {
        XCTAssertEqual(RecordingClock.text(elapsed: 0), "0:00")
        XCTAssertEqual(RecordingClock.text(elapsed: 65.7), "1:05")
        XCTAssertEqual(RecordingClock.text(elapsed: 3599), "59:59")
        XCTAssertEqual(RecordingClock.text(elapsed: 3600 + 5 * 60 + 9), "1h05")
        XCTAssertEqual(RecordingClock.text(elapsed: -3), "0:00")
    }
}
