import CoreGraphics
import Foundation

struct Track: Identifiable, Equatable {
    enum Kind { case video, audio, subtitle }

    let id: Int
    let kind: Kind
    let title: String?
    let language: String?
    let codec: String
    let isDefault: Bool
    let isForced: Bool
    var file: URL?

    var label: String {
        let spoken = language.flatMap { $0 == "und" ? nil : Locale.current.localizedString(forLanguageCode: $0) }
        switch (spoken, title) {
        case let (spoken?, title?) where title.localizedCaseInsensitiveContains(spoken): return title
        case let (spoken?, title?): return "\(spoken), \(title)"
        case let (spoken?, nil): return spoken
        case let (nil, title?): return title
        case (nil, nil): return codec.uppercased()
        }
    }
}

struct Chapter: Equatable {
    let start: Double
    let title: String?
}

struct MediaInfo {
    var duration = 0.0
    var videoSize: CGSize?
    var rotation = 0
    var frameDuration = 1.0 / 24
    var tracks: [Track] = []
    var chapters: [Chapter] = []
    var artwork: Data?
    var title: String?
    var artist: String?
    var album: String?

    var audioTracks: [Track] { tracks.filter { $0.kind == .audio } }
    var subtitleTracks: [Track] { tracks.filter { $0.kind == .subtitle } }
    var hasVideo: Bool { videoSize != nil }
}

struct MediaError: LocalizedError {
    let errorDescription: String?

    init(_ text: String) { errorDescription = text }
}

func metadata(_ dictionary: OpaquePointer?, _ key: String) -> String? {
    guard let entry = av_dict_get(dictionary, key, nil, 0), let value = entry.pointee.value else { return nil }
    let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

func seconds(_ rational: AVRational) -> Double {
    rational.den == 0 ? 0 : Double(rational.num) / Double(rational.den)
}

final class MediaFile {
    let url: URL
    private(set) var context: UnsafeMutablePointer<AVFormatContext>
    private(set) var info = MediaInfo()
    private(set) var videoStream: Int?
    private(set) var fonts: [(name: String, data: UnsafeBufferPointer<UInt8>)] = []
    let startTime: Double

    init(url: URL) throws {
        self.url = url
        var opened: UnsafeMutablePointer<AVFormatContext>?
        guard avformat_open_input(&opened, url.path, nil, nil) >= 0, let opened else {
            throw MediaError(FileManager.default.isReadableFile(atPath: url.path)
                ? "This file isn’t a video or audio file Kino can read."
                : "Kino can’t open this file. It may have moved, or macOS may be blocking access to its folder.")
        }
        guard avformat_find_stream_info(opened, nil) >= 0 else {
            var closing: UnsafeMutablePointer<AVFormatContext>? = opened
            avformat_close_input(&closing)
            throw MediaError("This file is damaged or incomplete.")
        }
        context = opened
        startTime = opened.pointee.start_time == kino_no_pts ? 0 : Double(opened.pointee.start_time) / 1_000_000
        readInfo()
    }

    deinit {
        var closing: UnsafeMutablePointer<AVFormatContext>? = context
        avformat_close_input(&closing)
    }

    func stream(_ index: Int) -> UnsafeMutablePointer<AVStream> {
        context.pointee.streams[index]!
    }

    func keepOnly(_ wanted: Set<Int>) {
        for index in 0..<Int(context.pointee.nb_streams) {
            stream(index).pointee.discard = wanted.contains(index) ? AVDISCARD_DEFAULT : AVDISCARD_ALL
        }
    }

    func seek(to time: Double) {
        let target = Int64((max(0, time) + startTime) * 1_000_000)
        if avformat_seek_file(context, -1, Int64.min, target, target, 0) < 0 {
            av_seek_frame(context, -1, target, AVSEEK_FLAG_BACKWARD)
        }
    }

    private func readInfo() {
        let file = context.pointee
        if file.duration != kino_no_pts { info.duration = Double(file.duration) / 1_000_000 }
        info.title = metadata(file.metadata, "title")
        info.artist = metadata(file.metadata, "artist") ?? metadata(file.metadata, "album_artist")
        info.album = metadata(file.metadata, "album")

        for index in 0..<Int(file.nb_streams) {
            let pointer = stream(index)
            let stream = pointer.pointee
            let parameters = stream.codecpar.pointee
            let isPicture = stream.disposition & AV_DISPOSITION_ATTACHED_PIC != 0
            switch parameters.codec_type {
            case AVMEDIA_TYPE_VIDEO where isPicture:
                let picture = stream.attached_pic
                if info.artwork == nil, let data = picture.data { info.artwork = Data(bytes: data, count: Int(picture.size)) }
            case AVMEDIA_TYPE_VIDEO:
                guard videoStream == nil, parameters.width > 0 else { continue }
                videoStream = index
                info.rotation = Int(kino_rotation(pointer))
                let aspect = seconds(av_guess_sample_aspect_ratio(context, pointer, nil))
                let width = Double(parameters.width) * (aspect > 0 ? aspect : 1)
                let height = Double(parameters.height)
                info.videoSize = info.rotation % 180 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
                let rate = seconds(av_guess_frame_rate(context, pointer, nil))
                if rate > 1, rate < 500 { info.frameDuration = 1 / rate }
                info.tracks.append(track(index, .video))
            case AVMEDIA_TYPE_AUDIO:
                guard parameters.sample_rate > 0 else { continue }
                info.tracks.append(track(index, .audio))
                info.artist = info.artist ?? metadata(stream.metadata, "artist")
            case AVMEDIA_TYPE_SUBTITLE:
                guard avcodec_find_decoder(parameters.codec_id) != nil else { continue }
                info.tracks.append(track(index, .subtitle))
            case AVMEDIA_TYPE_ATTACHMENT:
                readAttachment(stream)
            default:
                continue
            }
        }

        for index in 0..<Int(file.nb_chapters) {
            guard let chapter = file.chapters[index]?.pointee else { continue }
            info.chapters.append(Chapter(start: Double(chapter.start) * seconds(chapter.time_base) - startTime,
                                         title: metadata(chapter.metadata, "title")))
        }
    }

    private func readAttachment(_ stream: AVStream) {
        let parameters = stream.codecpar.pointee
        guard let bytes = parameters.extradata, parameters.extradata_size > 0 else { return }
        let name = metadata(stream.metadata, "filename") ?? "font"
        let type = (metadata(stream.metadata, "mimetype") ?? "").lowercased()
        let ending = (name as NSString).pathExtension.lowercased()
        if type.contains("font") || type.contains("opentype") || ["ttf", "otf", "ttc"].contains(ending) {
            fonts.append((name, UnsafeBufferPointer(start: bytes, count: Int(parameters.extradata_size))))
        } else if type.hasPrefix("image/"), info.artwork == nil {
            info.artwork = Data(bytes: bytes, count: Int(parameters.extradata_size))
        }
    }

    private func track(_ index: Int, _ kind: Track.Kind) -> Track {
        let stream = stream(index).pointee
        return Track(id: index, kind: kind,
                     title: metadata(stream.metadata, "title"),
                     language: metadata(stream.metadata, "language"),
                     codec: String(cString: avcodec_get_name(stream.codecpar.pointee.codec_id)),
                     isDefault: stream.disposition & AV_DISPOSITION_DEFAULT != 0,
                     isForced: stream.disposition & AV_DISPOSITION_FORCED != 0)
    }
}
