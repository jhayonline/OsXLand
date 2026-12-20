import Foundation

enum MediaName {
    static let videoEndings: Set<String> = ["mkv", "mp4", "m4v", "mov", "webm", "avi", "ts", "m2ts", "mts", "mpg", "mpeg", "wmv", "flv", "ogv", "3gp", "vob"]
    static let audioEndings: Set<String> = ["mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "ogg", "oga", "opus", "wma", "mka", "alac", "ape", "ac3"]
    static let subtitleEndings: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    private static let noise = #"(?i)[ ._-]+(2160p|1440p|1080p|1080i|720p|576p|480p|4k|uhd|web[ ._-]?dl|web[ ._-]?rip|webrip|blu[ ._-]?ray|bd[ ._-]?rip|br[ ._-]?rip|hdtv|dvd[ ._-]?rip|x26[45]|h[ ._]?26[45]|hevc|av1|10bit|aac\d?|remux|proper|repack)\b.*$"#

    static func isMedia(_ url: URL) -> Bool { isVideo(url) || isAudio(url) }
    static func isVideo(_ url: URL) -> Bool { videoEndings.contains(url.pathExtension.lowercased()) }
    static func isAudio(_ url: URL) -> Bool { audioEndings.contains(url.pathExtension.lowercased()) }
    static func isSubtitle(_ url: URL) -> Bool { subtitleEndings.contains(url.pathExtension.lowercased()) }

    static func title(of url: URL) -> String {
        let original = url.deletingPathExtension().lastPathComponent
        var name = original.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"(?i)\([^)]*(\d{3,4}p|x26[45]|hevc|bluray|web|bd|10bit|flac|aac)[^)]*\)"#, with: " ", options: .regularExpression)
        if !name.trimmingCharacters(in: .whitespaces).contains(" ") {
            name = name.replacingOccurrences(of: "_", with: " ")
            name = name.replacingOccurrences(of: #"(?<!\d)\.|\.(?!\d)"#, with: " ", options: .regularExpression)
        }
        name = name.replacingOccurrences(of: noise, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_."))
        return name.isEmpty ? original : name
    }

    static func clock(_ time: Double) -> String {
        guard time.isFinite else { return "0:00" }
        let total = Int(max(0, time))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

struct PlayQueue: Equatable {
    private(set) var items: [URL] = []
    private(set) var index = 0

    var current: URL? { items.indices.contains(index) ? items[index] : nil }
    var hasNext: Bool { index + 1 < items.count }
    var hasPrevious: Bool { index > 0 && !items.isEmpty }

    init() {}

    init(_ urls: [URL]) { items = urls }

    mutating func move(to index: Int) {
        if items.indices.contains(index) { self.index = index }
    }

    mutating func playNow(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let playing = current
        let added = urls.filter { $0.path != playing?.path }
        let paths = Set(added.map(\.path))
        items.removeAll { paths.contains($0.path) }
        let place = items.firstIndex { $0.path == playing?.path }.map { $0 + 1 } ?? 0
        items.insert(contentsOf: added, at: place)
        index = items.firstIndex { $0.path == first.path } ?? 0
    }

    mutating func remove(_ gone: Set<Int>) {
        let kept = items.indices.filter { !gone.contains($0) }
        let next = kept.firstIndex { $0 >= index } ?? max(0, kept.count - 1)
        items = kept.map { items[$0] }
        index = next
    }

    static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
                return MediaName.isSubtitle(url) ? [] : [url]
            }
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let videos = inside.filter(MediaName.isVideo)
            return sorted(videos.isEmpty ? inside.filter(MediaName.isAudio) : videos)
        }
    }
}
