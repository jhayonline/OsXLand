@testable import Kino
import XCTest

final class ModelTests: XCTestCase {
    private func title(_ name: String) -> String { MediaName.title(of: URL(fileURLWithPath: "/x/\(name)")) }

    func testTitlesLoseReleaseNoise() {
        XCTAssertEqual(title("[Group] Star Voyage - 01 (1080p) [ABCD].mkv"), "Star Voyage - 01")
        XCTAssertEqual(title("Some.Show.S01E02.1080p.WEB-DL.x264.mkv"), "Some Show S01E02")
        XCTAssertEqual(title("My holiday (2024).mp4"), "My holiday (2024)")
        XCTAssertEqual(title("Lecture 2.5 notes.mp4"), "Lecture 2.5 notes")
        XCTAssertEqual(title("[1080p].mkv"), "[1080p]")
    }

    func testClock() {
        XCTAssertEqual(MediaName.clock(65), "1:05")
        XCTAssertEqual(MediaName.clock(3725), "1:02:05")
        XCTAssertEqual(MediaName.clock(.nan), "0:00")
    }

    func testAFolderQueuesItsVideosInNaturalOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["Ep 10.mkv", "Ep 2.mkv", "Ep 1.mkv", "notes.txt"] { try Data().write(to: folder.appending(path: name)) }
        XCTAssertEqual(PlayQueue.expand([folder]).map(\.lastPathComponent), ["Ep 1.mkv", "Ep 2.mkv", "Ep 10.mkv"])
    }

    func testShuffledQueueNeverRepeatsAFileWhenItStartsOver() {
        let files = (1...4).map { URL(fileURLWithPath: "/x/\($0).mp3") }
        var queue = PlayQueue(isShuffled: true)
        queue.playNow(files)
        XCTAssertEqual(queue.current, files[0])
        for _ in 0..<50 {
            queue.move(to: 3)
            let last = queue.current
            queue.startOver()
            XCTAssertNotEqual(queue.current, last)
            XCTAssertEqual(Set(queue.items), Set(files))
        }
        queue.setShuffled(false)
        XCTAssertEqual(queue.items, files)
    }

    @MainActor func testHistoryKeepsOnlyUnfinishedFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = History(folder: folder), file = URL(fileURLWithPath: "/x/a.mkv")
        history.record(file, title: "a", position: 600, duration: 1400)
        XCTAssertEqual(History(folder: folder).resumePoint(for: file), 600)
        history.record(file, title: "a", position: 1390, duration: 1400)
        XCTAssertNil(History(folder: folder).resumePoint(for: file))
    }
}

final class LayoutTests: XCTestCase {
    private let wide = CGSize(width: 1920, height: 1080)

    func testPictureAndBarsCoverEveryTileExactly() {
        for stage in [CGSize(width: 744, height: 933), CGSize(width: 1496, height: 933), CGSize(width: 744, height: 462),
                      CGSize(width: 368, height: 462), CGSize(width: 226, height: 933), CGSize(width: 1496, height: 150)] {
            let plan = StageLayout(stage: stage, video: wide, fills: false)
            let area = [plan.picture, plan.before, plan.after].reduce(0) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, stage.width * stage.height, accuracy: 0.01, "\(stage)")
            XCTAssertTrue(CGRect(origin: .zero, size: stage).contains(plan.picture))
            XCTAssertEqual(plan.picture.width / plan.picture.height, 16 / 9, accuracy: 0.03)
        }
    }

    func testFillLeavesNoBars() {
        let plan = StageLayout(stage: CGSize(width: 744, height: 933), video: wide, fills: true)
        XCTAssertFalse(plan.hasBars)
        XCTAssertTrue(plan.picture.contains(CGRect(x: 0, y: 0, width: 744, height: 933)))
    }

    func testControlsShrinkWithTheTile() {
        XCTAssertEqual(ControlSize(CGSize(width: 1496, height: 933)), .full)
        XCTAssertEqual(ControlSize(CGSize(width: 500, height: 900)), .stacked)
        XCTAssertEqual(ControlSize(CGSize(width: 226, height: 900)), .line)
        XCTAssertEqual(ControlSize(CGSize(width: 1496, height: 150)), .line)
    }

    func testSubtitlesGrowInSmallTilesOnly() {
        XCTAssertEqual(SubtitleRenderer.textScale(videoHeight: 900), 1)
        XCTAssertGreaterThan(SubtitleRenderer.textScale(videoHeight: 280), 1.5)
        XCTAssertLessThanOrEqual(SubtitleRenderer.textScale(videoHeight: 60), 2)
    }
}

@MainActor final class WindowTests: XCTestCase {
    func testTheWindowTakesAnyTile() {
        let controller = PlayerWindowController(), window = controller.window!
        for size in [CGSize(width: 226, height: 933), CGSize(width: 1496, height: 140), CGSize(width: 744, height: 462)] {
            window.setFrame(CGRect(origin: .zero, size: size), display: false)
            window.layoutIfNeeded()
            XCTAssertEqual(window.frame.size, size)
        }
        XCTAssertEqual(window.contentAspectRatio, .zero)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        controller.player.close()
    }

    func testFadedCloseButtonStillWorksForAWindowManager() {
        let controller = PlayerWindowController(), button = controller.window!.standardWindowButton(.closeButton)!
        button.alphaValue = PlayerWindowController.fadedButtonAlpha
        XCTAssertTrue(button.isAccessibilityEnabled())
        XCTAssertLessThan(PlayerWindowController.fadedButtonAlpha, 0.05)
        XCTAssertGreaterThan(PlayerWindowController.fadedButtonAlpha, 0)
    }
}
