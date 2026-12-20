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
