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

final class SoundProcessor {
    private var reverb: OpaquePointer?
    private var format: CMAudioFormatDescription?
    private var rate: Int32 = 0
    var amount: Float = 0 { didSet { if let reverb { kino_reverb_set(reverb, amount) } } }

    deinit { kino_reverb_free(reverb) }

    func reset() { if let reverb { kino_reverb_reset(reverb) } }

    func warm(with chunks: ArraySlice<AudioChunk>) {
        reset()
        chunks.forEach { _ = process($0) }
    }

    func process(_ chunk: AudioChunk) -> [Float] {
        if chunk.rate != rate { prepare(chunk.rate) }
        guard amount > 0, let reverb else { return chunk.samples }
        var samples = chunk.samples
        samples.withUnsafeMutableBufferPointer { kino_reverb_process(reverb, $0.baseAddress!, Int32($0.count / 2)) }
        return samples
    }

    func sampleBuffer(_ chunk: AudioChunk) -> CMSampleBuffer? {
        let samples = process(chunk)
        guard let format else { return nil }
        let size = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: size,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: samples.count / 2,
            presentationTimeStamp: CMTime(seconds: chunk.start, preferredTimescale: 1_000_000), packetDescriptions: nil,
            sampleBufferOut: &buffer)
        return buffer
    }

    private func prepare(_ rate: Int32) {
        self.rate = rate
        kino_reverb_free(reverb)
        reverb = kino_reverb_create(Double(rate))
        if let reverb { kino_reverb_set(reverb, amount) }
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    }
}
