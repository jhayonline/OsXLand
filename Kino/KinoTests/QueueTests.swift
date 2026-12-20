@testable import Kino
import SwiftUI
import XCTest

@MainActor final class QueueTests: XCTestCase {
    private let player = Player()
    private var names: [String] { player.queue.items.map(\.lastPathComponent) }

    private func open(_ names: [String]) async throws {
        let folder = Bundle(for: QueueTests.self).resourceURL!.appending(path: "Clips")
        player.isMuted = true
        player.open(names.map { folder.appending(path: $0) })
        try await settle()
    }

    private func settle() async throws {
        for _ in 0..<300 where player.phase == .loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(player.phase, .ready)
    }

    private func playToTheEnd() {
        player.seek(to: player.duration - 0.3)
    }

    private func wait(_ what: String, until isDone: () -> Bool) async throws {
        for _ in 0..<1000 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone(), what)
    }

    override func tearDown() async throws {
        player.setPlayMode(.queue)
        if player.queue.isShuffled { player.toggleShuffle() }
        player.close()
    }

    func testPlayingTheQueueGoesOnThenStops() async throws {
        try await open(["h264.mp4", "av1.mkv"])
        playToTheEnd()
        try await wait("next file") { player.url?.lastPathComponent == "av1.mkv" && player.phase == .ready }
        playToTheEnd()
        try await wait("end") { player.hasEnded }
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.canGoNext)
    }

    func testRepeatingTheQueueStartsItOver() async throws {
        try await open(["h264.mp4", "av1.mkv"])
        player.setPlayMode(.repeatQueue)
        player.play(at: 1)
        try await settle()
        playToTheEnd()
        try await wait("first file") { player.url?.lastPathComponent == "h264.mp4" && player.phase == .ready }
        XCTAssertTrue(player.isPlaying)
    }

    func testRepeatingOneFilePlaysItAgain() async throws {
        for (mode, files) in [(PlayMode.repeatOne, ["song.mp3", "av1.mkv"]), (.repeatQueue, ["song.mp3"])] {
            player.close()
            try await open(files)
            player.setPlayMode(mode)
            let engine = player.engine
            for _ in 0..<2 {
                playToTheEnd()
                XCTAssertGreaterThan(player.time, player.duration / 2)
                try await wait("start again") { player.time < player.duration / 2 }
                let start = player.time
                try await wait("keeps playing") { player.time > start + 0.1 }
            }
            XCTAssertTrue(player.isPlaying)
            XCTAssertTrue(player.engine === engine)
        }
    }

    func testPlayingOneFileStopsAfterIt() async throws {
        try await open(["h264.mp4", "av1.mkv"])
        player.setPlayMode(.one)
        playToTheEnd()
        try await wait("end") { player.hasEnded }
        XCTAssertEqual(player.url?.lastPathComponent, "h264.mp4")
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.canGoNext)
    }

    func testShuffleKeepsPlayingAndComesBackInOrder() async throws {
        let files = ["h264.mp4", "av1.mkv", "vp9.webm", "hi10.mkv", "phone.mp4"]
        try await open(files)
        player.play(at: 2)
        try await settle()
        let engine = player.engine
        player.toggleShuffle()
        XCTAssertEqual(names.first, "vp9.webm")
        XCTAssertEqual(player.queue.index, 0)
        XCTAssertEqual(Set(names), Set(files))
        player.remove([names.firstIndex(of: "av1.mkv")!])
        player.toggleShuffle()
        XCTAssertEqual(names, ["h264.mp4", "vp9.webm", "hi10.mkv", "phone.mp4"])
        XCTAssertEqual(player.url?.lastPathComponent, "vp9.webm")
        XCTAssertTrue(player.engine === engine)
    }

    func testANewWindowRemembersTheChoices() {
        player.setPlayMode(.repeatOne)
        player.toggleShuffle()
        let other = Player()
        XCTAssertEqual(other.playMode, .repeatOne)
        XCTAssertTrue(other.queue.isShuffled)
    }

    func testOpeningOneFileQueuesOnlyThatFile() async throws {
        try await open(["av1.mkv"])
        XCTAssertEqual(names, ["av1.mkv"])
    }

    func testOpeningAnotherFileSwitchesToItAndKeepsTheOldOneBefore() async throws {
        try await open(["h264.mp4"])
        try await open(["av1.mkv"])
        XCTAssertEqual(names, ["h264.mp4", "av1.mkv"])
        XCTAssertEqual(player.url?.lastPathComponent, "av1.mkv")
        XCTAssertTrue(player.isPlaying)
        player.previous()
        try await settle()
        XCTAssertEqual(player.url?.lastPathComponent, "h264.mp4")
        XCTAssertTrue(player.queue.hasNext)
    }

    func testOpeningInTheMiddleKeepsWhatComesNextAndAddsNoCopies() async throws {
        try await open(["h264.mp4", "vp9.webm", "phone.mp4"])
        try await open(["av1.mkv"])
        XCTAssertEqual(names, ["h264.mp4", "av1.mkv", "vp9.webm", "phone.mp4"])
        try await open(["phone.mp4"])
        XCTAssertEqual(names, ["h264.mp4", "av1.mkv", "phone.mp4", "vp9.webm"])
        XCTAssertEqual(player.url?.lastPathComponent, "phone.mp4")
        try await open(["phone.mp4"])
        XCTAssertEqual(names.count, 4)
        XCTAssertEqual(player.url?.lastPathComponent, "phone.mp4")
    }

    func testRemovingAnotherFileLeavesPlaybackAlone() async throws {
        try await open(["h264.mp4", "av1.mkv", "vp9.webm"])
        player.play(at: 1)
        try await settle()
        let engine = player.engine
        player.remove([0])
        XCTAssertEqual(names, ["av1.mkv", "vp9.webm"])
        XCTAssertEqual(player.url?.lastPathComponent, "av1.mkv")
        XCTAssertTrue(player.engine === engine)
    }

    func testRemovingThePlayingFileMovesToTheNext() async throws {
        try await open(["h264.mp4", "av1.mkv", "vp9.webm"])
        player.remove([0])
        XCTAssertEqual(player.url?.lastPathComponent, "av1.mkv")
        XCTAssertTrue(player.isPlaying)
        try await settle()
        player.setPlaying(false)
        player.remove([0])
        try await settle()
        XCTAssertEqual(player.url?.lastPathComponent, "vp9.webm")
        XCTAssertFalse(player.isPlaying)
    }

    func testRemovingTheLastFileWhilePlayingItGoesToTheOneBefore() async throws {
        try await open(["h264.mp4", "av1.mkv"])
        player.play(at: 1)
        player.remove([1])
        XCTAssertEqual(player.url?.lastPathComponent, "h264.mp4")
    }

    func testSelectingAndRemovingSeveral() async throws {
        try await open(["h264.mp4", "av1.mkv", "vp9.webm", "hi10.mkv", "phone.mp4"])
        player.showsQueue = true
        player.toggleSelection(1)
        player.extendSelection(to: 3)
        XCTAssertEqual(player.selection, [1, 2, 3])
        player.toggleSelection(2)
        player.removeSelection()
        XCTAssertEqual(names, ["h264.mp4", "vp9.webm", "phone.mp4"])
        XCTAssertFalse(player.isSelecting)
        XCTAssertTrue(player.selection.isEmpty)
    }

    func testRemovingAllGoesBackToTheStartScreenAndKeepsTheFiles() async throws {
        try await open(["h264.mp4", "av1.mkv"])
        let files = player.queue.items
        player.showsQueue = true
        player.selectAll()
        player.removeSelection()
        XCTAssertEqual(player.phase, .idle)
        XCTAssertTrue(names.isEmpty)
        XCTAssertFalse(player.showsQueue)
        XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testPictures() async throws {
        guard let folder = ProcessInfo.processInfo.environment["KINO_PICTURES"] else { throw XCTSkip("KINO_PICTURES is not set") }
        try await open(["h264.mp4", "av1.mkv", "vp9.webm", "hi10.mkv", "phone.mp4"])
        func draw(_ name: String, _ content: some View) async throws {
            let view = NSHostingView(rootView: content.frame(width: 320, height: 330).padding(12).background(Color(white: 0.16)).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 344, height: 354), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            try await Task.sleep(for: .milliseconds(300))
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
        try await draw("1-queue", QueueList(player: player))
        player.startSelecting(); try await draw("2-selecting", QueueList(player: player))
        player.toggleSelection(1); player.extendSelection(to: 2); try await draw("3-two", QueueList(player: player))
        player.selectAll(); try await draw("4-all", QueueList(player: player))
        try await draw("5-sound", SoundControls(player: player))
        player.set(.slowedAndReverb); try await draw("6-slowed", SoundControls(player: player))
    }
}
