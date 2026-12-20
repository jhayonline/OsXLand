import AVFoundation
import VideoToolbox

class Decoder {
    let stream: Int
    let timeBase: Double
    let startTime: Double
    fileprivate(set) var codec: UnsafeMutablePointer<AVCodecContext>
    fileprivate let frame = av_frame_alloc()!

    fileprivate init(file: MediaFile, stream: Int, hardware: Bool = false) throws {
        self.stream = stream
        let source = file.stream(stream).pointee
        timeBase = seconds(source.time_base)
        startTime = file.startTime
        codec = try Decoder.open(source, hardware: hardware)
    }

    deinit {
        var closing: UnsafeMutablePointer<AVCodecContext>? = codec
        avcodec_free_context(&closing)
        var freeing: UnsafeMutablePointer<AVFrame>? = frame
        av_frame_free(&freeing)
    }

    fileprivate static func open(_ stream: AVStream, hardware: Bool) throws -> UnsafeMutablePointer<AVCodecContext> {
        let id = stream.codecpar.pointee.codec_id
        var found = avcodec_find_decoder(id)
        if hardware, id == AV_CODEC_ID_AV1 { found = avcodec_find_decoder_by_name("av1") ?? found }
        guard let found, let codec = avcodec_alloc_context3(found) else {
            throw MediaError("Kino has no decoder for \(String(cString: avcodec_get_name(id))).")
        }
        avcodec_parameters_to_context(codec, stream.codecpar)
        codec.pointee.pkt_timebase = stream.time_base
        codec.pointee.thread_count = 0
        if hardware { _ = kino_use_hardware(codec) }
        guard avcodec_open2(codec, found, nil) >= 0 else {
            var closing: UnsafeMutablePointer<AVCodecContext>? = codec
            avcodec_free_context(&closing)
            throw MediaError("Kino couldn’t start the \(String(cString: avcodec_get_name(id))) decoder.")
        }
        return codec
    }

    func time(_ timestamp: Int64) -> Double? {
        timestamp == kino_no_pts ? nil : Double(timestamp) * timeBase - startTime
    }

    func flush() { avcodec_flush_buffers(codec) }

    fileprivate func decode(_ packet: UnsafeMutablePointer<AVPacket>?, each: () -> Void) -> Bool {
        let sent = avcodec_send_packet(codec, packet)
        while avcodec_receive_frame(codec, frame) >= 0 {
            each()
            av_frame_unref(frame)
        }
        return sent >= 0 || sent == kino_error_eof
    }
}

struct VideoFrame {
    let time: Double
    let pixels: CVPixelBuffer
}

final class VideoDecoder: Decoder {
    private(set) var isHardware: Bool
    private let frameDuration: Double
    private var lastTime = -Double.infinity
    private var scaler: UnsafeMutablePointer<SwsContext>?
    private var pool: CVPixelBufferPool?

    init(file: MediaFile, stream: Int, allowHardware: Bool = true) throws {
        let id = file.stream(stream).pointee.codecpar.pointee.codec_id
        if id == AV_CODEC_ID_VP9 { VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9) }
        let type: CMVideoCodecType? = switch id {
        case AV_CODEC_ID_AV1: kCMVideoCodecType_AV1
        case AV_CODEC_ID_VP9: kCMVideoCodecType_VP9
        case AV_CODEC_ID_HEVC: kCMVideoCodecType_HEVC
        case AV_CODEC_ID_H264: kCMVideoCodecType_H264
        default: nil
        }
        isHardware = allowHardware && type.map(VTIsHardwareDecodeSupported) ?? false
        frameDuration = file.info.frameDuration
        try super.init(file: file, stream: stream, hardware: isHardware)
    }

    deinit { sws_freeContext(scaler) }

    override func flush() {
        super.flush()
        lastTime = -.infinity
    }

    func skipUnreferencedFrames(_ skip: Bool) {
        codec.pointee.skip_frame = skip ? AVDISCARD_NONREF : AVDISCARD_DEFAULT
    }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>?, into output: (VideoFrame) -> Void) -> Bool {
        decode(packet) {
            let time = self.time(frame.pointee.best_effort_timestamp) ?? (lastTime.isFinite ? lastTime + frameDuration : 0)
            lastTime = time
            if let pixels = pixelBuffer() { output(VideoFrame(time: time, pixels: pixels)) }
        }
    }

    private func pixelBuffer() -> CVPixelBuffer? {
        kino_guess_color(frame)
        let buffer: CVPixelBuffer
        if frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue {
            guard let raw = frame.pointee.data.3 else { return nil }
            buffer = Unmanaged<CVPixelBuffer>.fromOpaque(raw).takeUnretainedValue()
        } else {
            guard let copy = emptyBuffer(), kino_copy_to_pixel_buffer(&scaler, frame, copy) == 0 else { return nil }
            buffer = copy
        }
        av_vt_pixbuf_set_attachments(nil, buffer, frame)
        return buffer
    }

    private func emptyBuffer() -> CVPixelBuffer? {
        let width = Int(frame.pointee.width), height = Int(frame.pointee.height)
        let format = AVPixelFormat(rawValue: frame.pointee.format)
        let isDeep = (av_pix_fmt_desc_get(format)?.pointee.comp.0.depth ?? 8) > 8
        let isFull = frame.pointee.color_range == AVCOL_RANGE_JPEG
        let type = switch (isDeep, isFull) {
        case (false, false): kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case (false, true): kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case (true, false): kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (true, true): kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        }
        let wanted: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: type,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        let current = pool.flatMap { CVPixelBufferPoolGetPixelBufferAttributes($0) as? [CFString: Any] }
        if current?[kCVPixelBufferWidthKey] as? Int != width || current?[kCVPixelBufferHeightKey] as? Int != height
            || current?[kCVPixelBufferPixelFormatTypeKey] as? OSType != type {
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, wanted as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}

final class AudioDecoder: Decoder {
    private var resampler: OpaquePointer?
    private var rate: Int32 = 0
    private var channels: Int32 = 0
    private var layout: Int32 = -1
    private var nextTime: Double?

    init(file: MediaFile, stream: Int) throws {
        try super.init(file: file, stream: stream)
    }

    deinit { swr_free(&resampler) }

    override func flush() {
        super.flush()
        nextTime = nil
    }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>?, from cut: Double?,
                into output: (AudioChunk) -> Void) {
        _ = decode(packet) {
            guard let samples = samples(), samples.count > 0 else { return }
            let count = samples.count / 2
            let stated = time(frame.pointee.best_effort_timestamp)
            var start = nextTime ?? stated ?? 0
            if let stated, abs(stated - start) > 0.05 { start = stated }
            let end = start + Double(count) / Double(rate)
            nextTime = end
            var skip = 0
            if let cut, start < cut { skip = min(count, Int(((cut - start) * Double(rate)).rounded())) }
            guard skip < count else { return }
            let begin = start + Double(skip) / Double(rate)
            output(AudioChunk(samples: skip == 0 ? samples : Array(samples[(skip * 2)...]), rate: rate, start: begin))
        }
    }

    private func samples() -> [Float]? {
        let source = frame.pointee
        if resampler == nil || source.sample_rate != rate || source.ch_layout.nb_channels != channels || source.format != layout {
            swr_free(&resampler)
            resampler = kino_stereo(frame)
            rate = source.sample_rate
            channels = source.ch_layout.nb_channels
            layout = source.format
        }
        guard let resampler else { return nil }
        let room = Int(source.nb_samples) + 256
        return [Float](unsafeUninitializedCapacity: room * 2) { buffer, used in
            var output: UnsafeMutablePointer<UInt8>? = UnsafeMutableRawPointer(buffer.baseAddress!).assumingMemoryBound(to: UInt8.self)
            let input = UnsafeMutableRawPointer(source.extended_data)?
                .assumingMemoryBound(to: UnsafePointer<UInt8>?.self)
            used = 2 * Int(max(0, swr_convert(resampler, &output, Int32(room), input, source.nb_samples)))
        }
    }
}
