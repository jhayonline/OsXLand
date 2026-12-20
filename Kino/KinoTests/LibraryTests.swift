@testable import Kino
import XCTest

@MainActor final class LibraryTests: XCTestCase {
    func testEveryFileInAFolderPlays() async throws {
        guard let path = ProcessInfo.processInfo.environment["KINO_LIBRARY"] else { throw XCTSkip("KINO_LIBRARY is not set") }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil).filter(MediaName.isMedia)
        XCTAssertFalse(files.isEmpty)
        for file in files {
            var ready = false, failure: String?, hasVideo = false, ambients = 0, duration = 0.0
            var options = PlaybackEngine.Options()
            options.start = 6
            let began = Date()
            let engine = PlaybackEngine(url: file, options: options) { event in
                switch event {
                case .opened(let info): hasVideo = info.hasVideo; duration = info.duration
                case .ready: ready = true
                case .ambient: ambients += 1
                case .failed(let text): failure = text
                case .ended: break
                }
            }
            engine.isMuted = true
            engine.start()
            while !ready, failure == nil, Date().timeIntervalSince(began) < 8 { try await Task.sleep(for: .milliseconds(10)) }
            let wait = Date().timeIntervalSince(began), from = engine.time
            try await Task.sleep(for: .seconds(0.8))
            let moved = engine.time - from
            engine.stop()
            let good = ready && failure == nil && moved > 0.6 && (!hasVideo || ambients > 2)
            print("LIB \(good ? "ok" : "BAD") ready \(Int(wait * 1000))ms moved \(String(format: "%.2f", moved)) light \(ambients) of \(Int(duration))s \(file.lastPathComponent) \(failure ?? "")")
            XCTAssertTrue(good, file.lastPathComponent)
        }
    }
}
