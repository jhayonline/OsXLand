import Foundation

struct DownloadItem: Equatable {
    let id: Int
    let name: String
    let completed: Int64
    let total: Int64

    var fraction: Double? {
        total > 0 ? min(1, max(0, Double(completed) / Double(total))) : nil
    }
}

struct DownloadSummary: Equatable {
    let count: Int
    let fraction: Double?
    let name: String

    static let partialExtensions = ["download", "crdownload", "part", "partial"]

    static func make(_ items: [DownloadItem]) -> DownloadSummary? {
        guard let first = items.min(by: { $0.id < $1.id }) else { return nil }
        let sized = items.filter { $0.total > 0 }
        let fraction: Double? = sized.isEmpty ? nil
            : Double(sized.reduce(0) { $0 + $1.completed }) / Double(sized.reduce(0) { $0 + $1.total })
        return DownloadSummary(count: items.count, fraction: fraction.map { min(1, max(0, $0)) },
                               name: first.name)
    }

    static func displayName(_ url: URL) -> String {
        var name = url.lastPathComponent
        while let dot = name.lastIndex(of: "."),
              partialExtensions.contains(name[name.index(after: dot)...].lowercased()) {
            name = String(name[..<dot])
        }
        return name
    }

    var percentText: String? {
        fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
    }
}

final class DownloadWatcher {
    static let interval: TimeInterval = 0.5
    static let finishedFraction = 0.999

    var onChange: (DownloadSummary?) -> Void = { _ in }
    var onFinished: (String) -> Void = { _ in }
    private(set) var summary: DownloadSummary?

    private var subscriber: Any?
    private var tracked: [ObjectIdentifier: (id: Int, progress: Progress)] = [:]
    private var nextID = 0
    private var timer: Timer?

    var folder: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    func start() {
        guard subscriber == nil else { return }
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            DispatchQueue.main.async { self?.published(progress) }
            return { [weak self] in
                DispatchQueue.main.async { self?.unpublished(progress) }
            }
        }
        hyprLog(.notice, .notch, "downloads: watching \(folder.path)")
    }

    func stop() {
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        tracked.removeAll()
        timer?.invalidate()
        timer = nil
        refresh()
    }

    private func published(_ progress: Progress) {
        guard subscriber != nil else { return }
        nextID += 1
        tracked[ObjectIdentifier(progress)] = (nextID, progress)
        hyprLog(.notice, .notch, "download started: \(name(of: progress))")
        if timer == nil {
            let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.refresh() }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        refresh()
    }

    private func unpublished(_ progress: Progress) {
        guard tracked.removeValue(forKey: ObjectIdentifier(progress)) != nil else { return }
        let done = progress.isFinished || progress.fractionCompleted >= Self.finishedFraction
        let name = name(of: progress)
        hyprLog(.notice, .notch, "download \(done ? "finished" : "stopped"): \(name)")
        if tracked.isEmpty {
            timer?.invalidate()
            timer = nil
        }
        refresh()
        if done { onFinished(name) }
    }

    private func name(of progress: Progress) -> String {
        guard let url = progress.fileURL ?? progress.userInfo[.fileURLKey] as? URL else { return "file" }
        return DownloadSummary.displayName(url)
    }

    private func refresh() {
        let items = tracked.values.map { entry in
            DownloadItem(id: entry.id, name: name(of: entry.progress),
                         completed: entry.progress.completedUnitCount, total: entry.progress.totalUnitCount)
        }
        let next = DownloadSummary.make(items)
        guard next != summary else { return }
        summary = next
        onChange(next)
    }
}
