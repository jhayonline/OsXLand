@testable import Kino
import XCTest

@MainActor
final class EngineTests: XCTestCase {
    private var events: [PlaybackEngine.Event] = []
    private var engine: PlaybackEngine?

    override func tearDown() async throws {
        engine?.stop()
        events = []
    }

    private func clip(_ name: String) -> URL {
        Bundle(for: EngineTests.self).resourceURL!.appending(path: "Clips/\(name)")
    }

    private func play(_ name: String, start: Double = 0, isPlaying: Bool = true) -> PlaybackEngine {
        var options = PlaybackEngine.Options()
        options.start = start
        options.isPlaying = isPlaying
        let engine = PlaybackEngine(url: clip(name), options: options) { [weak self] in self?.events.append($0) }
        engine.isMuted = true
        self.engine = engine
        engine.start()
        return engine
    }

    private func wait(_ what: String, seconds: Double = 8, until done: () -> Bool) async throws {
        let limit = Date(timeIntervalSinceNow: seconds)
        while !done() {
            if Date() > limit { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private var readyTimes: [Double] { events.compactMap { if case .ready(_, let time) = $0 { time } else { nil } } }
    private var hasEnded: Bool { events.contains { if case .ended = $0 { true } else { false } } }
    private var failure: String? { events.compactMap { if case .failed(let text) = $0 { text } else { nil } }.first }
    private var ambients: Int { events.filter { if case .ambient = $0 { true } else { false } }.count }
    private var info: MediaInfo? { events.compactMap { if case .opened(let info) = $0 { info } else { nil } }.first }

    private func checkPlaysThrough(_ name: String, hasVideo: Bool = true) async throws {
        let engine = play(name)
        try await wait("\(name) ready") { !readyTimes.isEmpty || failure != nil }
        XCTAssertNil(failure)
        XCTAssertEqual(info?.hasVideo, hasVideo)
        let began = Date()
        try await wait("\(name) end") { hasEnded }
        XCTAssertEqual(Date().timeIntervalSince(began), 4, accuracy: 0.6)
        XCTAssertGreaterThan(engine.time, 3.8)
        if hasVideo { XCTAssertGreaterThan(ambients, 10) }
    }

    func testHEVC10PlaysThrough() async throws { try await checkPlaysThrough("hevc10.mkv") }
    func testAV1PlaysThrough() async throws { try await checkPlaysThrough("av1.mkv") }
    func testVP9PlaysThrough() async throws { try await checkPlaysThrough("vp9.webm") }
    func testH264PlaysThrough() async throws { try await checkPlaysThrough("h264.mp4") }
    func testTenBitH264PlaysThroughWithoutSound() async throws { try await checkPlaysThrough("hi10.mkv") }
    func testSongPlaysThroughWithArtwork() async throws {
        try await checkPlaysThrough("song.mp3", hasVideo: false)
        XCTAssertNotNil(info?.artwork)
        XCTAssertEqual(info?.title, "Harbour Lights")
        XCTAssertEqual(info?.artist, "Test Tones")
    }

    func testPausedSeekLandsExactly() async throws {
        let engine = play("hevc10.mkv", isPlaying: false)
        try await wait("ready") { !readyTimes.isEmpty }
        for (serial, target) in [(1, 3.1), (2, 0.4), (3, 2.0)] {
            engine.seek(to: target, exact: true, serial: serial)
            try await wait("seek \(serial)") { readyTimes.count == serial + 1 }
            XCTAssertEqual(engine.time, target, accuracy: 0.01)
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(engine.time, 2.0, accuracy: 0.01)
    }

    func testManySeeksSettleOnTheLast() async throws {
        let engine = play("h264.mp4", isPlaying: false)
        try await wait("ready") { !readyTimes.isEmpty }
        for step in 1...40 { engine.seek(to: Double(step) * 0.09, exact: step == 40, serial: step) }
        try await wait("last seek") { events.contains { if case .ready(40, _) = $0 { true } else { false } } }
        XCTAssertEqual(engine.time, 3.6, accuracy: 0.01)
    }

    func testStepsOneFrameEachWay() async throws {
        let engine = play("h264.mp4", start: 1, isPlaying: false)
        try await wait("ready") { !readyTimes.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        engine.step(1)
        try await wait("forward") { readyTimes.count == 2 }
        XCTAssertEqual(engine.time, 1 + 1.0 / 24, accuracy: 0.005)
        engine.step(-1)
        try await wait("back") { readyTimes.count == 3 }
        XCTAssertEqual(engine.time, 1, accuracy: 0.03)
    }

    func testSpeedAndAudioTrackChangeKeepTheTime() async throws {
        let engine = play("hevc10.mkv")
        try await wait("ready") { !readyTimes.isEmpty }
        engine.selectAudio(info!.audioTracks[1].id)
        try await wait("switch") { readyTimes.count == 2 }
        XCTAssertLessThan(engine.time, 1)
        engine.setEffects(SoundEffects(speed: 2))
        try await Task.sleep(for: .milliseconds(200))
        let start = engine.time, began = Date()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual((engine.time - start) / Date().timeIntervalSince(began), 2, accuracy: 0.1)
    }

    func testReverbChangesWithoutStoppingTheSong() async throws {
        let engine = play("song.mp3")
        try await wait("ready") { !readyTimes.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        let start = engine.time, began = Date()
        for amount in 1...20 {
            engine.setEffects(SoundEffects(reverb: Float(amount) / 20))
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(engine.time - start, Date().timeIntervalSince(began), accuracy: 0.06)
        XCTAssertEqual(readyTimes.count, 1)
        try await wait("end") { hasEnded }
        XCTAssertGreaterThan(engine.time, 3.8)
    }

    func testSlowedAndReverbRunsSlowerWithThePitchFollowing() async throws {
        let engine = play("h264.mp4")
        try await wait("ready") { !readyTimes.isEmpty }
        engine.setEffects(.slowedAndReverb)
        try await wait("switch") { readyTimes.count == 2 }
        XCTAssertEqual(engine.pitchAlgorithm, .varispeed)
        let start = engine.time, began = Date()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual((engine.time - start) / Date().timeIntervalSince(began), 0.85, accuracy: 0.05)
        engine.setEffects(.normal)
        try await wait("back") { readyTimes.count == 3 }
        XCTAssertEqual(engine.pitchAlgorithm, .spectral)
    }

    func testStyledAndPlainSubtitlesAreDrawn() async throws {
        let engine = play("hevc10.mkv", start: 2, isPlaying: false)
        try await wait("ready") { !readyTimes.isEmpty }
        engine.seek(to: 0, exact: true, serial: 1)
        try await wait("start") { readyTimes.count == 2 }
        let canvas = SubtitleRenderer.Canvas(video: CGSize(width: 640, height: 360), below: 40, scale: 2)
        guard case .changed(let styled) = engine.subtitles.render(at: 0.5, on: canvas) else { return XCTFail("nothing drawn") }
        XCTAssertFalse(styled.isEmpty)
        engine.loadSubtitles(clip("plain.srt"))
        try await Task.sleep(for: .milliseconds(300))
        guard case .changed(let plain) = engine.subtitles.render(at: 1, on: canvas), let line = plain.first else { return XCTFail("no plain text") }
        XCTAssertGreaterThan(line.frame.minY, 250)
        XCTAssertLessThanOrEqual(line.frame.maxY, 400)
    }

    func testPhoneVideoIsUpright() async throws {
        _ = play("phone.mp4", isPlaying: false)
        try await wait("ready") { !readyTimes.isEmpty }
        XCTAssertEqual(info?.videoSize, CGSize(width: 180, height: 320))
        let still = FrameGrabber(url: clip("phone.mp4")).grab(at: 1, width: 160)
        XCTAssertGreaterThan(still!.height, still!.width)
    }

    func testBrokenAndMissingFilesSaySo() async throws {
        _ = play("broken.mkv")
        try await wait("failure") { failure != nil }
        events = []
        _ = play("missing.mkv")
        try await wait("failure") { failure != nil }
        XCTAssertTrue(failure!.contains("moved"))
    }

    func testThumbnailsForEveryCodec() {
        for name in ["hevc10.mkv", "av1.mkv", "vp9.webm", "h264.mp4", "hi10.mkv"] {
            XCTAssertEqual(FrameGrabber(url: clip(name)).grab(at: 2, width: 160)?.width, 160, name)
        }
    }
}
