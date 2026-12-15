import Foundation

enum AirDropArrival {
    struct Entry: Equatable {
        var name: String
        var added: Date
        var fromAirDrop: Bool
    }

    static let maxAge: TimeInterval = 60
    static let agent = "sharingd"

    static func isFromAirDrop(quarantine: String?) -> Bool {
        guard let quarantine else { return false }
        let fields = quarantine.split(separator: ";", omittingEmptySubsequences: false)
        return fields.count > 2 && fields[2] == agent
    }

    static func fresh(in entries: [Entry], known: Set<String>, since: Date, now: Date) -> [Entry] {
        let earliest = max(since, now.addingTimeInterval(-maxAge))
        return entries
            .filter { !$0.name.hasPrefix(".") && $0.fromAirDrop && !known.contains($0.name) && $0.added >= earliest }
            .sorted { $0.added < $1.added }
    }
}

final class AirDropReceiveWatcher {
    var onReceive: (URL) -> Void = { _ in }

    private static let scanDelay: TimeInterval = 0.25
    private static let settleDelay: TimeInterval = 0.5
    private static let settleLimit = 20

    private var folder: URL?
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String> = []
    private var settling: Set<String> = []
    private var since = Date()
    private var scanPending = false
    private(set) var isRunning = false

    static var downloads: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    func start() {
        mainThreadOnly()
        guard !isRunning else { return }
        let location = Self.downloads
        let descriptor = open(location.path, O_EVTONLY)
        guard descriptor >= 0 else {
            hyprLog(.notice, .notch, "Downloads can't be watched for AirDrop (errno \(errno))")
            return
        }
        isRunning = true
        folder = location
        since = Date().addingTimeInterval(-1)
        known = Set(listing(of: location).map(\.name))
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleScan() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        hyprLog(.notice, .notch, "watching \(location.path) for AirDrop")
    }

    func stop() {
        mainThreadOnly()
        guard isRunning else { return }
        isRunning = false
        source?.cancel()
        source = nil
        folder = nil
        settling.removeAll()
    }

    private func scheduleScan() {
        guard !scanPending else { return }
        scanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanDelay) { [weak self] in
            guard let self else { return }
            self.scanPending = false
            self.scan()
        }
    }

    private func scan() {
        guard isRunning, let folder else { return }
        let entries = listing(of: folder)
        let fresh = AirDropArrival.fresh(in: entries, known: known, since: since, now: Date())
        known = Set(entries.map(\.name))
        for entry in fresh where !settling.contains(entry.name) {
            settling.insert(entry.name)
            waitUntilSettled(folder.appendingPathComponent(entry.name), lastSize: -1, tries: 0)
        }
    }

    private func waitUntilSettled(_ url: URL, lastSize: Int64, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            guard let self, self.isRunning else { return }
            let size = Self.size(of: url)
            if size == lastSize || tries >= Self.settleLimit {
                self.settling.remove(url.lastPathComponent)
                guard FileManager.default.fileExists(atPath: url.path) else { return }
                hyprLog(.notice, .notch, "received with AirDrop: \(url.lastPathComponent)")
                self.onReceive(url)
            } else {
                self.waitUntilSettled(url, lastSize: size, tries: tries + 1)
            }
        }
    }

    private static func size(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -2
    }

    private func listing(of folder: URL) -> [AirDropArrival.Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.map { name in
            let url = folder.appendingPathComponent(name)
            let added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate ?? .distantPast
            return AirDropArrival.Entry(name: name, added: added, fromAirDrop: AirDropArrival.isFromAirDrop(quarantine: Self.quarantine(url.path)))
        }
    }

    private static func quarantine(_ path: String) -> String? {
        let key = "com.apple.quarantine"
        let length = getxattr(path, key, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard getxattr(path, key, &buffer, length, 0, 0) == length else { return nil }
        return String(decoding: buffer, as: UTF8.self)
    }
}
