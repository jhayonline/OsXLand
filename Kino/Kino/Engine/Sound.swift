import AVFoundation

struct SoundEffects: Equatable {
    var speed: Float = 1
    var pitchFollowsSpeed = false
    var reverb: Float = 0

    static let normal = SoundEffects()
    static let slowed = SoundEffects(speed: 0.85, pitchFollowsSpeed: true)
    static let slowedAndReverb = SoundEffects(speed: 0.85, pitchFollowsSpeed: true, reverb: 0.5)

    var pitchAlgorithm: AVAudioTimePitchAlgorithm { pitchFollowsSpeed ? .varispeed : .spectral }
}

struct AudioChunk {
    let samples: [Float]
    let rate: Int32
    let start: Double

    var end: Double { start + Double(samples.count / 2) / Double(rate) }
}
