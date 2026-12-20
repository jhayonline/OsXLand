import AppKit
import CryptoKit

@MainActor @Observable
final class History {
    struct Entry: Codable, Identifiable, Equatable {
        let path: String
        var title: String
        var position: Double
        var duration: Double
        var date: Date

        var id: String { path }
        var url: URL { URL(fileURLWithPath: path) }
        var progress: Double { duration > 0 ? min(1, position / duration) : 0 }
        var remaining: Double { max(0, duration - position) }
    }

    static let shared = History(folder: NSClassFromString("XCTestCase") == nil
        ? URL.applicationSupportDirectory.appending(path: "Kino")
        : FileManager.default.temporaryDirectory.appending(path: "KinoTests-\(ProcessInfo.processInfo.processIdentifier)"))

    private(set) var entries: [Entry] = []
    @ObservationIgnored private let folder: URL

    init(folder: URL) {
        self.folder = folder
        if let data = try? Data(contentsOf: folder.appending(path: "history.json")),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) { entries = saved }
    }

    static func isWorthResuming(position: Double, duration: Double) -> Bool {
        duration >= 300 && position >= 20 && position < duration * 0.95
    }

    func resumePoint(for url: URL) -> Double? {
        entries.first { $0.path == url.path }?.position
    }

    func record(_ url: URL, title: String, position: Double, duration: Double) {
        entries.removeAll { $0.path == url.path }
        if Self.isWorthResuming(position: position, duration: duration) {
            entries.insert(Entry(path: url.path, title: title, position: position, duration: duration, date: .now), at: 0)
            if entries.count > 60 { entries.removeLast(entries.count - 60) }
        }
        save()
    }

    func forget(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        try? FileManager.default.removeItem(at: stillURL(for: entry.url))
        save()
    }

    func still(for entry: Entry) -> NSImage? { NSImage(contentsOf: stillURL(for: entry.url)) }

    func saveStill(_ image: CGImage, for url: URL) {
        let target = stillURL(for: url)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        try? data?.write(to: target)
    }

    private func stillURL(for url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "Stills/\(name).jpg")
    }

    private func save() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: folder.appending(path: "history.json"), options: .atomic)
    }
}
