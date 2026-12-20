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
