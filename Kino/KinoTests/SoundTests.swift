@testable import Kino
import XCTest

@MainActor final class SoundTests: XCTestCase {
    private let rate: Int32 = 48_000

    private func level(_ samples: ArraySlice<Float>) -> Float { (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot() }

    private func tone(seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).flatMap { i -> [Float] in
            let value: Float = 0.5 * sin(Float(i) * 2 * .pi * 440 / Float(rate))
            return [value, value]
        }
    }

    func testReverbRingsOnAfterTheSoundStops() {
        let tone = tone(seconds: 0.5), quiet = [Float](repeating: 0, count: Int(rate) * 2)
        for amount: Float in [0, 0.5, 1] {
            let processor = SoundProcessor()
            processor.amount = amount
            let during = processor.process(AudioChunk(samples: tone, rate: rate, start: 0))
            let after = processor.process(AudioChunk(samples: quiet, rate: rate, start: 0.5))
            XCTAssertTrue((during + after).allSatisfy { $0.isFinite && abs($0) < 1.5 })
            if amount == 0 {
                XCTAssertEqual(during, tone)
                XCTAssertEqual(level(after[...]), 0)
            } else {
                XCTAssertGreaterThan(level(during[...]), 0.1)
                XCTAssertGreaterThan(level(after[0..<24_000]), 0.005)
                XCTAssertLessThan(level(after[72_000...]), level(after[0..<24_000]))
                processor.reset()
                XCTAssertLessThan(level(processor.process(AudioChunk(samples: quiet, rate: rate, start: 2))[...]), 0.0001)
            }
        }
    }

    func testLoudSoundStaysWithinFullScale() {
        let processor = SoundProcessor()
        processor.amount = 1
        let loud = tone(seconds: 2).map { $0 * 1.96 }
        XCTAssertLessThanOrEqual(processor.process(AudioChunk(samples: loud, rate: rate, start: 0)).map(abs).max()!, 1)
    }

    func testSpeedSliderPutsNormalInTheMiddle() {
        let range: ClosedRange<Float> = 0.5...2
        XCTAssertEqual(LevelSlider.position(of: 1, in: range, middle: 1), 0.5)
        for (place, speed) in [(0, 0.5), (0.5, 1), (1, 2), (0.35, 0.85)] as [(Float, Float)] {
            XCTAssertEqual(LevelSlider.value(at: place, in: range, middle: 1, step: 0.05), speed)
        }
        XCTAssertEqual(LevelSlider.value(at: 0.5, in: 0...1, middle: nil, step: 0.05), SoundEffects.slowedAndReverb.reverb)
    }

    func testEffectsCarryOverToTheNextSong() async throws {
        let folder = Bundle(for: SoundTests.self).resourceURL!.appending(path: "Clips"), player = Player()
        defer { player.close() }
        player.isMuted = true
        player.set(.slowedAndReverb)
        player.open([folder.appending(path: "song.mp3")])
        for _ in 0..<300 where player.phase == .loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(player.engine?.pitchAlgorithm, .varispeed)
        player.changeRate(1)
        XCTAssertEqual(player.effects.speed, 1)
        XCTAssertEqual(player.effects.reverb, 0.5)
    }

    func testOnlyOnePanelIsOpen() {
        let player = Player()
        player.showsQueue = true
        player.showsSound = true
        XCTAssertFalse(player.showsQueue)
        player.showsQueue = true
        XCTAssertFalse(player.showsSound)
    }
}
