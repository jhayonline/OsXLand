import CoreGraphics
import Foundation

final class FrameGrabber: @unchecked Sendable {
    private let queue = DispatchQueue(label: "kino.thumbnails", qos: .userInitiated)
    private let lock = NSLock()
    private let url: URL
    private var file: MediaFile?
    private var codec: UnsafeMutablePointer<AVCodecContext>?
    private var latest = 0
    private let cache = NSCache<NSNumber, CGImage>()

    init(url: URL) {
        self.url = url
        cache.countLimit = 300
    }

    deinit { avcodec_free_context(&codec) }

    @MainActor
    func frame(at time: Double) async -> CGImage? {
        let key = NSNumber(value: Int(time / 3))
        if let hit = cache.object(forKey: key) { return hit }
        let ticket = lock.withLock { latest += 1; return latest }
        return await withCheckedContinuation { done in
            queue.async { [self] in
                guard lock.withLock({ latest == ticket }) else { return done.resume(returning: nil) }
                let image = grab(at: time, width: 320)
                if let image { cache.setObject(image, forKey: key) }
                done.resume(returning: image)
            }
        }
    }

    func grab(at time: Double, width: Int) -> CGImage? {
        guard let (file, codec) = open(), let index = file.videoStream, let size = file.info.videoSize else { return nil }
        file.seek(to: time)
        avcodec_flush_buffers(codec)
        var packet = av_packet_alloc()
        var frame = av_frame_alloc()
        defer { av_packet_free(&packet); av_frame_free(&frame) }
        var tries = 0
        while tries < 400, av_read_frame(file.context, packet) >= 0 {
            defer { av_packet_unref(packet) }
            guard Int(packet!.pointee.stream_index) == index else { continue }
            tries += 1
            guard tries > 1 || packet!.pointee.flags & AV_PKT_FLAG_KEY != 0 else { tries = 0; continue }
            avcodec_send_packet(codec, packet)
            if tries == 1 { avcodec_send_packet(codec, nil) }
            if avcodec_receive_frame(codec, frame) >= 0 {
                let isSideways = file.info.rotation % 180 != 0
                let shape = isSideways ? CGSize(width: size.height, height: size.width) : size
                let height = max(2, Int(Double(width) * shape.height / shape.width))
                kino_guess_color(frame)
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                return pixels.withUnsafeMutableBytes { raw -> CGImage? in
                    let base = raw.baseAddress!
                    guard kino_copy_to_bgra(frame, base.assumingMemoryBound(to: UInt8.self), Int32(width * 4), Int32(width), Int32(height)) == 0
                    else { return nil }
                    return makeImage(base, width: width, height: height, stride: width * 4).flatMap { turned($0, by: file.info.rotation) }
                }
            }
            if tries == 1 { avcodec_flush_buffers(codec) }
        }
        return nil
    }

    private func open() -> (MediaFile, UnsafeMutablePointer<AVCodecContext>)? {
        if let file, let codec { return (file, codec) }
        guard let opened = try? MediaFile(url: url), let index = opened.videoStream else { return nil }
        let parameters = opened.stream(index).pointee.codecpar
        guard let found = avcodec_find_decoder(parameters!.pointee.codec_id), let context = avcodec_alloc_context3(found) else { return nil }
        avcodec_parameters_to_context(context, parameters)
        context.pointee.thread_count = 4
        context.pointee.thread_type = FF_THREAD_SLICE
        opened.keepOnly([index])
        codec = context
        guard avcodec_open2(context, found, nil) >= 0 else { return nil }
        file = opened
        return (opened, context)
    }

}

func turned(_ image: CGImage, by degrees: Int) -> CGImage? {
    guard degrees != 0 else { return image }
    let isSideways = degrees % 180 != 0
    let width = isSideways ? image.height : image.width, height = isSideways ? image.width : image.height
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
    context.translateBy(x: Double(width) / 2, y: Double(height) / 2)
    context.rotate(by: -Double(degrees) * .pi / 180)
    context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
    return context.makeImage()
}
