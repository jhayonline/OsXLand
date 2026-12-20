import CoreGraphics
import Foundation

final class SubtitleRenderer: @unchecked Sendable {
    struct Picture {
        struct Part {
            let image: CGImage
            let frame: CGRect
        }

        let start: Double
        var end: Double
        let parts: [Part]
    }

    struct Canvas: Equatable {
        var video: CGSize
        var below: CGFloat
        var scale: CGFloat
        var lift: CGFloat = 0
    }

    struct Piece {
        let image: CGImage
        let frame: CGRect
    }

    enum Output {
        case unchanged
        case changed([Piece])
    }

    static let plainStyles = """
    [Script Info]
    ScriptType: v4.00+
    PlayResX: 1280
    PlayResY: 720
    ScaledBorderAndShadow: yes

    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Default,Helvetica Neue,46,&H00FFFFFF,&H00FFFFFF,&H30000000,&H80000000,-1,0,0,0,100,100,0,0,1,2.4,0.8,2,60,60,38,1

    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    """

    static func textScale(videoHeight: CGFloat) -> Double {
        guard videoHeight > 0 else { return 1 }
        return min(2, max(1, 480 / videoHeight))
    }

    private let lock = NSLock()
    private let library: OpaquePointer?
    private let renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?
    private var pictures: [Picture] = []
    private var shownPicture: Double?
    private var isExternal = false
    private var isDirty = true
    private var canvas: Canvas?

    init() {
        library = ass_library_init()
        ass_set_message_cb(library, { _, _, _, _ in }, nil)
        ass_set_extract_fonts(library, 1)
        renderer = ass_renderer_init(library)
    }

    deinit {
        if let track { ass_free_track(track) }
        ass_renderer_done(renderer)
        ass_library_done(library)
    }

    func add(fonts: [(name: String, data: UnsafeBufferPointer<UInt8>)]) {
        lock.withLock {
            for font in fonts {
                font.data.withMemoryRebound(to: CChar.self) {
                    ass_add_font(library, font.name, $0.baseAddress, Int32($0.count))
                }
            }
            ass_set_fonts(renderer, nil, "Helvetica Neue", Int32(ASS_FONTPROVIDER_AUTODETECT.rawValue), nil, 1)
            ass_set_selective_style_override_enabled(renderer, Int32(ASS_OVERRIDE_BIT_SELECTIVE_FONT_SCALE.rawValue))
        }
    }

    func start(styles: Data?, external: Bool = false) {
        lock.withLock {
            reset()
            isExternal = external
            track = ass_new_track(library)
            let header = styles ?? Data(Self.plainStyles.utf8)
            header.withUnsafeBytes { bytes in
                ass_process_codec_private(track, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(bytes.count))
            }
        }
    }

    func stop() {
        lock.withLock { reset() }
    }

    func flush() {
        lock.withLock {
            guard !isExternal else { return }
            if let track { ass_flush_events(track) }
            pictures = []
            isDirty = true
        }
    }

    func add(line: UnsafeMutablePointer<CChar>, start: Double, length: Double) {
        lock.withLock {
            guard let track else { return }
            ass_process_chunk(track, line, Int32(strlen(line)), Int64(start * 1000), Int64(length * 1000))
        }
    }

    func add(picture: Picture) {
        lock.withLock {
            if let last = pictures.indices.last, pictures[last].end > picture.start { pictures[last].end = picture.start }
            if !picture.parts.isEmpty { pictures.append(picture) }
            if pictures.count > 200 { pictures.removeFirst(100) }
        }
    }

    func render(at time: Double, on newCanvas: Canvas) -> Output {
        lock.withLock {
            let resized = newCanvas != canvas
            canvas = newCanvas
            let force = resized || isDirty
            isDirty = false
            if !pictures.isEmpty || shownPicture != nil { return renderPicture(at: time, force: force) }
            guard let track else { return force ? .changed([]) : .unchanged }
            return renderText(track, at: time, force: force)
        }
    }

    private func reset() {
        if let track { ass_free_track(track) }
        track = nil
        pictures = []
        shownPicture = nil
        isExternal = false
        isDirty = true
    }

    private func renderPicture(at time: Double, force: Bool) -> Output {
        let current = pictures.last { $0.start <= time && time < $0.end }
        guard force || current?.start != shownPicture else { return .unchanged }
        shownPicture = current?.start
        guard let current, let canvas else { return .changed([]) }
        return .changed(current.parts.map {
            let lift = $0.frame.midY > 0.6 ? canvas.lift : 0
            return Piece(image: $0.image, frame: CGRect(x: $0.frame.minX * canvas.video.width, y: $0.frame.minY * canvas.video.height - lift,
                                                 width: $0.frame.width * canvas.video.width,
                                                 height: $0.frame.height * canvas.video.height))
        })
    }

    private func renderText(_ track: UnsafeMutablePointer<ASS_Track>, at time: Double, force: Bool) -> Output {
        guard let canvas, canvas.video.width >= 8, canvas.video.height >= 8 else { return .unchanged }
        let width = Int32(canvas.video.width * canvas.scale), height = Int32(canvas.video.height * canvas.scale)
        let below = Int32(canvas.below * canvas.scale)
        ass_set_frame_size(renderer, width, height + below)
        ass_set_margins(renderer, 0, below, 0, 0)
        ass_set_use_margins(renderer, 1)
        ass_set_line_position(renderer, 100 * canvas.lift / max(1, canvas.video.height + canvas.below))
        ass_set_font_scale(renderer, Self.textScale(videoHeight: canvas.video.height))

        var change: Int32 = 0
        let first = ass_render_frame(renderer, track, Int64(time * 1000), &change)
        guard force || change != 0 else { return .unchanged }
        var bounds = CGRect.null
        var next = first
        while let image = next?.pointee {
            if image.w > 0, image.h > 0 {
                bounds = bounds.union(CGRect(x: Int(image.dst_x), y: Int(image.dst_y), width: Int(image.w), height: Int(image.h)))
            }
            next = image.next
        }
        guard !bounds.isNull else { return .changed([]) }
        let columns = Int(bounds.width), rows = Int(bounds.height)
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        let image = pixels.withUnsafeMutableBytes { raw -> CGImage? in
            kino_draw_subtitles(first, raw.baseAddress!.assumingMemoryBound(to: UInt8.self), Int32(columns * 4),
                                Int32(bounds.minX), Int32(bounds.minY))
            return makeImage(raw.baseAddress!, width: columns, height: rows, stride: columns * 4)
        }
        guard let image else { return .changed([]) }
        let frame = bounds.applying(CGAffineTransform(scaleX: 1 / canvas.scale, y: 1 / canvas.scale))
        return .changed([Piece(image: image, frame: frame)])
    }
}
