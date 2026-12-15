import XCTest
@testable import OsXLand

final class NowPlayingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func track(elapsed: TimeInterval = 100, ago: TimeInterval = 10, playing: Bool = true,
                       duration: TimeInterval? = 300) -> NowPlaying {
        NowPlaying(title: "Song", artist: "Artist", album: "", duration: duration, elapsed: elapsed,
                   stamp: now.addingTimeInterval(-ago), rate: playing ? 1 : 0, isPlaying: playing,
                   appBundleID: "com.apple.Music", artworkID: nil)
    }

    func testThePositionMovesOnFromTheLastReportOnlyWhilePlaying() {
        XCTAssertEqual(track().position(at: now), 110, accuracy: 0.001)
        XCTAssertEqual(track(playing: false).position(at: now), 100, accuracy: 0.001)
        XCTAssertEqual(track(elapsed: 295, ago: 60).position(at: now), 300, accuracy: 0.001, "never past the end")
    }

    func testSkippingStaysInsideTheTrack() {
        XCTAssertEqual(track().skipTarget(by: 10, at: now), 120, accuracy: 0.001)
        XCTAssertEqual(track(elapsed: 3, ago: 0).skipTarget(by: -10, at: now), 0, accuracy: 0.001)
        XCTAssertEqual(track(elapsed: 295, ago: 0).skipTarget(by: 10, at: now), 299, accuracy: 0.001)
    }

    func testAWebPlayerIsShownAsItsBrowser() {
        XCTAssertEqual(NowPlaying.appBundleID(bundle: "com.apple.WebKit.GPU", parent: "com.apple.Safari"), "com.apple.Safari")
        XCTAssertEqual(NowPlaying.appBundleID(bundle: "com.spotify.client", parent: nil), "com.spotify.client")
        XCTAssertEqual(NowPlaying.appBundleID(bundle: "com.spotify.client", parent: ""), "com.spotify.client")
    }

    func testClock() {
        XCTAssertEqual(NowPlaying.clock(0), "0:00")
        XCTAssertEqual(NowPlaying.clock(65.9), "1:05")
        XCTAssertEqual(NowPlaying.clock(3725), "1:02:05")
    }

    func testTheHelpersLinesAreRead() {
        let line = #"{"title":"Song","artist":"A","album":"B","duration":200,"elapsed":20,"rate":1,"timestamp":999990,"playing":true,"bundle":"com.apple.WebKit.GPU","parent":"com.apple.Safari","artworkID":"x","artwork":"aGk="}"#
        guard case .track(let t, let art)? = NowPlayingMessage.parse(Data(line.utf8), now: now) else {
            return XCTFail("not a track")
        }
        XCTAssertEqual(t.title, "Song")
        XCTAssertEqual(t.appBundleID, "com.apple.Safari")
        XCTAssertEqual(t.position(at: now), 30, accuracy: 0.001)
        XCTAssertEqual(art, Data("hi".utf8))

        XCTAssertEqual(NowPlayingMessage.parse(Data(#"{"ready":true}"#.utf8)), .ready)
        XCTAssertEqual(NowPlayingMessage.parse(Data(#"{"empty":true,"playing":false}"#.utf8)), .nothing)
        XCTAssertEqual(NowPlayingMessage.parse(Data(#"{"title":"","playing":true}"#.utf8)), .nothing)
        XCTAssertEqual(NowPlayingMessage.parse(Data(#"{"error":"nope"}"#.utf8)), .failed("nope"))
        XCTAssertNil(NowPlayingMessage.parse(Data("not json".utf8)))
    }

    func testCommandsAreSentAsLines() {
        XCTAssertEqual(MediaCommand.toggle.line, "toggle")
        XCTAssertEqual(MediaCommand.seek(12.345).line, "seek 12.35")
    }
}
