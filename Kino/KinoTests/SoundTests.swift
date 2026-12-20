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
}
