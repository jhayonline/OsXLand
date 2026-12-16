import AppKit

struct FileTray: Equatable, Codable {
    static let limit = 12

    private(set) var items: [URL] = []

    @discardableResult
    mutating func add(_ urls: [URL]) -> [URL] {
        var added: [URL] = []
        for url in urls.reversed() {
            let file = url.standardizedFileURL
            items.removeAll { $0.standardizedFileURL == file }
            items.insert(file, at: 0)
            added.append(file)
        }
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        return added.reversed().filter(items.contains)
    }

    mutating func remove(_ url: URL) {
        items.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
    }

    mutating func clear() {
        items.removeAll()
    }

    @discardableResult
    mutating func prune(exists: (URL) -> Bool) -> Bool {
        let before = items.count
        items.removeAll { !exists($0) }
        return items.count != before
    }
}

enum FileTrayCommand: Equatable {
    case open(URL)
    case reveal(URL)
    case remove(URL)
    case clear
}

final class FileTrayStore {
    var onChange: (FileTray) -> Void = { _ in }
    private(set) var tray: FileTray
    private let url: URL

    init(url: URL = ControlProtocol.supportDirectory.appendingPathComponent("tray.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(FileTray.self, from: data) {
            tray = saved
        } else {
            tray = FileTray()
        }
        if tray.prune(exists: Self.exists) { save() }
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @discardableResult
    func add(_ urls: [URL]) -> Int {
        let added = tray.add(urls.filter(Self.exists))
        guard !added.isEmpty else { return 0 }
        hyprLog(.notice, .notch, "tray: added \(added.map(\.lastPathComponent).joined(separator: ", "))")
        changed()
        return added.count
    }

    func refresh() {
        if tray.prune(exists: Self.exists) { changed() }
    }

    func perform(_ command: FileTrayCommand) {
        switch command {
        case .open(let file):
            NSWorkspace.shared.open(file)
        case .reveal(let file):
            NSWorkspace.shared.activateFileViewerSelecting([file])
        case .remove(let file):
            tray.remove(file)
            changed()
        case .clear:
            tray.clear()
            changed()
        }
    }

    private func changed() {
        save()
        onChange(tray)
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(tray).write(to: url, options: .atomic)
        } catch {
            hyprLog(.notice, .notch, "tray: could not save \(url.path): \(error.localizedDescription)")
        }
    }
}
