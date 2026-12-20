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
