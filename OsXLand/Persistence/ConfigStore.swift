import Foundation

enum ConfigRead<Value> {
    case loaded(Value)
    case missing
    case unreadable(reason: String)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}

final class ConfigStore {
    static let configDir: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("OsXLand", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let configPath = configDir.appendingPathComponent("config.json")

    static let monitorConfigPath = configDir.appendingPathComponent("monitor-config.json")

    static var defaultICloudRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    let localConfigURL: URL
    let monitorConfigURL: URL
    let iCloudRootURL: URL

    var iCloudConfigURL: URL {
        iCloudRootURL
            .appendingPathComponent("OsXLand", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    typealias WatchOpener = (_ path: String, _ flags: Int32) -> Int32

    init(localConfigURL: URL = ConfigStore.configPath,
         monitorConfigURL: URL = ConfigStore.monitorConfigPath,
         iCloudRootURL: URL = ConfigStore.defaultICloudRootURL,
         watchInterval: TimeInterval = 2,
         watchOpener: @escaping WatchOpener = { Darwin.open($0, $1) },
         datalessFlag: UInt32 = UInt32(SF_DATALESS)) {
        self.localConfigURL = localConfigURL
        self.monitorConfigURL = monitorConfigURL
        self.iCloudRootURL = iCloudRootURL
        self.datalessFlag = datalessFlag
        self.watchInterval = watchInterval
        self.watch = ConfigWatch(urls: [localConfigURL, monitorConfigURL],
                                 interval: watchInterval, opener: watchOpener)
        watch.onObserved = { [weak self] epoch, written in self?.reconcile(epoch: epoch, written: written) }
    }

    var isICloudDriveAvailable: Bool {
        FileManager.default.fileExists(atPath: iCloudRootURL.path)
    }

    private var isLocalSymlink: Bool { Self.isLink(localConfigURL) }

    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    var isLinkedToICloud: Bool { linksToICloud }

    private var linksToICloud: Bool {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: localConfigURL.path) else {
            return false
        }
        let target = URL(fileURLWithPath: destination, relativeTo: localConfigURL.deletingLastPathComponent())
        return Self.samePath(target, iCloudConfigURL)
    }

    var isLinkedByAnotherTool: Bool {
        !linksToICloud && (isLocalSymlink || Self.isLink(localConfigURL.deletingLastPathComponent()))
    }

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        func resolved(_ url: URL) -> String {
            url.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(url.lastPathComponent).path
        }
        return a.standardizedFileURL.path == b.standardizedFileURL.path || resolved(a) == resolved(b)
    }

    var isConfigReadOnly: Bool { Self.isReadOnly(localConfigURL) }

    var isMonitorConfigReadOnly: Bool { Self.isReadOnly(monitorConfigURL) }

    private static func isReadOnly(_ url: URL) -> Bool {
        let file = writeTarget(of: url).path
        let folder = (file as NSString).deletingLastPathComponent
        func locked(_ path: String) -> Bool { access(path, F_OK) == 0 && access(path, W_OK) != 0 }
        return locked(file) || locked(folder)
    }

    var onFileChanged: (() -> Void)?

    fileprivate enum ConfigFile: Int, CaseIterable {
        case config, monitor
    }

    private func url(of file: ConfigFile) -> URL {
        file == .config ? localConfigURL : monitorConfigURL
    }

    private let watch: ConfigWatch
    private var watchEpoch = 0
    private var watcherWanted = false
    private var baseline: [ConfigFile: FileMark] = [:]
    private var ownWriteReportPending = false
    private let datalessFlag: UInt32
    private let watchInterval: TimeInterval
    private var downloading: Set<String> = []

    func readSavedConfig() -> ConfigRead<SavedConfig> {
        let result = read(localConfigURL, as: SavedConfig.self)
        if writesHeld, result.value != nil {
            writesHeld = false
            hyprLog(.notice, .config, "config.json arrived, saving again")
        }
        return result
    }

    func loadSavedConfig() -> SavedConfig? {
        readSavedConfig().value
    }

    func readSavedMonitorConfig() -> ConfigRead<SavedMonitorConfig> {
        read(monitorConfigURL, as: SavedMonitorConfig.self)
    }

    func loadSavedMonitorConfig() -> SavedMonitorConfig? {
        readSavedMonitorConfig().value
    }

    private func read<Value: Decodable>(_ url: URL, as type: Value.Type) -> ConfigRead<Value> {
        baseline[url == localConfigURL ? .config : .monitor] = FileMark.of(url)
        let data: Data
        do {
            data = try bytes(at: url)
        } catch {
            if Self.isFileMissing(error) { return .missing }
            return unreadable(url, Self.reason(for: error))
        }
        do {
            return .loaded(try JSONDecoder().decode(type, from: data))
        } catch {
            return unreadable(url, Self.reason(for: error))
        }
    }

    private func unreadable<Value>(_ url: URL, _ reason: String) -> ConfigRead<Value> {
        hyprLog(.warning, .config,
                "\(url.lastPathComponent) unreadable (\(reason)); not using it. a copy is kept before it is overwritten")
        return .unreadable(reason: reason)
    }

    private enum FileError: Error {
        case notAFile, notDownloaded
    }

    private func bytes(at url: URL) throws -> Data {
        var info = stat()
        guard fstatat(AT_FDCWD, url.path, &info, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw FileError.notAFile }
        guard info.st_flags & datalessFlag == 0 else {
            download(url)
            throw FileError.notDownloaded
        }
        return try Data(contentsOf: url)
    }

    private func download(_ url: URL) {
        guard downloading.insert(url.path).inserted else { return }
        let flag = datalessFlag
        let interval = watchInterval
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var arrived = false
            for _ in 0..<5 where !arrived {
                _ = try? Data(contentsOf: url)
                var info = stat()
                arrived = fstatat(AT_FDCWD, url.path, &info, 0) == 0 && info.st_flags & flag == 0
                if !arrived { Thread.sleep(forTimeInterval: interval) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloading.remove(url.path)
                if arrived { self.onFileChanged?() }
            }
        }
    }

    private static func isFileMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
            || (error.domain == NSPOSIXErrorDomain && error.code == ENOENT)
    }

    private static func reason(for error: Error) -> String {
        switch error {
        case FileError.notAFile:
            return "not a regular file"
        case FileError.notDownloaded:
            return "not downloaded from iCloud yet"
        case DecodingError.dataCorrupted:
            return "not valid JSON"
        case DecodingError.keyNotFound(let key, _):
            return "missing \(key.stringValue)"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "wrong type at \(path.isEmpty ? "top level" : path)"
        default:
            return code(of: error)
        }
    }

    private static func code(of error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    private(set) var writesHeld = false

    func holdWritesIfLinkUnusable() {
        guard isLocalSymlink, readSavedConfig().value == nil else { return }
        writesHeld = true
        hyprLog(.warning, .config,
                "config.json links to a file this launch can't read; changes won't be saved until a good one arrives. turning iCloud sync off and on ends this")
    }

    func writeSavedConfig(_ saved: SavedConfig) {
        guard !writesHeld,
              let data = encode(saved, for: localConfigURL),
              keepUnreadableCopy(of: localConfigURL, as: SavedConfig.self),
              writeAtomically(data, to: localConfigURL) else { return }
        adopt(.config)
        reportOwnWrite()
    }

    func writeSavedMonitorConfig(_ mc: SavedMonitorConfig) {
        guard let data = encode(mc, for: monitorConfigURL),
              keepUnreadableCopy(of: monitorConfigURL, as: SavedMonitorConfig.self),
              writeAtomically(data, to: monitorConfigURL) else { return }
        adopt(.monitor)
    }

    private func adopt(_ file: ConfigFile) {
        baseline[file] = FileMark.of(url(of: file))
        watch.checkNow()
    }

    func keepCopiesBeforeReset(includingMonitorConfig: Bool = true) -> Bool {
        let urls = includingMonitorConfig ? [localConfigURL, monitorConfigURL] : [localConfigURL]
        for url in urls {
            switch contents(of: url) {
            case .missing:
                continue
            case .blocked(let reason):
                hyprLog(.warning, .config, "reset not done: can't read \(url.lastPathComponent) to keep a copy (\(reason))")
                return false
            case .data(let data):
                guard keepCopy(data, of: url, suffix: "replaced") else {
                    hyprLog(.warning, .config, "reset not done: no copy of \(url.lastPathComponent) was kept")
                    return false
                }
            }
        }
        return true
    }

    private func encode<Value: Encodable>(_ value: Value, for url: URL) -> Data? {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            hyprLog(.warning, .config, "\(url.lastPathComponent) not saved, encoding failed: \(Self.code(of: error))")
            return nil
        }
    }

    @discardableResult
    private func writeAtomically(_ data: Data, to url: URL) -> Bool {
        guard !Self.isReadOnly(url) else {
            hyprLog(.info, .config, "\(url.lastPathComponent) not saved: it is read-only")
            return false
        }
        do {
            try data.write(to: Self.writeTarget(of: url), options: .atomic)
            return true
        } catch {
            hyprLog(.warning, .config, "\(url.lastPathComponent) not saved: \(Self.code(of: error))")
            return false
        }
    }

    static func writeTarget(of url: URL) -> URL {
        var current = url
        for _ in 0..<8 {
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else {
                return current
            }
            current = URL(fileURLWithPath: destination, relativeTo: current.deletingLastPathComponent()).absoluteURL
        }
        return current
    }

    private func keepUnreadableCopy<Value: Decodable>(of url: URL, as type: Value.Type) -> Bool {
        switch contents(of: url) {
        case .missing:
            return true
        case .blocked(let reason):
            hyprLog(.warning, .config, "\(url.lastPathComponent) not saved: can't read it to keep a copy (\(reason))")
            return false
        case .data(let data):
            guard (try? JSONDecoder().decode(type, from: data)) == nil else { return true }
            return keepCopy(data, of: url, suffix: "unreadable")
        }
    }

    private enum FileContents {
        case missing
        case data(Data)
        case blocked(reason: String)
    }

    private func contents(of url: URL) -> FileContents {
        do {
            return .data(try bytes(at: url))
        } catch {
            return Self.isFileMissing(error) ? .missing : .blocked(reason: Self.reason(for: error))
        }
    }

    @discardableResult
    private func keepCopy(_ data: Data, of url: URL, suffix: String, source: URL? = nil) -> Bool {
        guard !data.isEmpty else { return true }
        let base = "\(url.path).\(suffix)"
        var path = base
        var number = 1
        while FileManager.default.fileExists(atPath: path) {
            if (try? Data(contentsOf: URL(fileURLWithPath: path))) == data { return true }
            number += 1
            path = "\(base).\(number)"
        }
        let copy = URL(fileURLWithPath: path)
        do {
            try data.write(to: copy, options: .atomic)
            Self.copyMode(from: source ?? url, to: copy)
            hyprLog(.warning, .config, "kept a copy of \(url.lastPathComponent) at \(copy.lastPathComponent)")
            return true
        } catch {
            hyprLog(.warning, .config, "couldn't copy \(url.lastPathComponent): \(Self.code(of: error))")
            return false
        }
    }

    @discardableResult
    func enableICloudSync(snapshot: () -> SavedConfig, cloudWins: Bool = true) -> Bool {
        guard !isLinkedByAnotherTool else {
            hyprLog(.warning, .config, "iCloud sync not set up: another tool put config.json where it is")
            return false
        }
        defer { watch.checkNow() }
        let fm = FileManager.default
        let isLink = isLocalSymlink

        if !isLink, cloudWins, hasReadableICloudCopy { return joinICloud() }

        if !isLink || !fm.fileExists(atPath: localConfigURL.path) {
            let hasLocal = fm.fileExists(atPath: localConfigURL.path)
            let data = hasLocal ? try? bytes(at: localConfigURL) : encode(snapshot(), for: iCloudConfigURL)
            guard let data else {
                hyprLog(.warning, .config, "iCloud sync not set up: couldn't read config.json")
                return false
            }
            do {
                try fm.createDirectory(at: iCloudConfigURL.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
            } catch {
                hyprLog(.warning, .config, "iCloud sync not set up: \(Self.code(of: error))")
                return false
            }
            switch contents(of: iCloudConfigURL) {
            case .missing:
                break
            case .blocked(let reason):
                hyprLog(.warning, .config, "iCloud sync not set up: can't read the file there (\(reason))")
                return false
            case .data(let existing):
                if existing != data,
                   !keepCopy(existing, of: localConfigURL, suffix: "replaced", source: iCloudConfigURL) {
                    return false
                }
            }
            guard writeAtomically(data, to: iCloudConfigURL) else { return false }
            if hasLocal { Self.copyMode(from: localConfigURL, to: iCloudConfigURL) }
        }

        if !isLink, !linkLocalToICloud() { return false }
        writesHeld = false
        return false
    }

    var iCloudCopyDiffersFromLocal: Bool {
        guard !isLocalSymlink, hasReadableICloudCopy, let local = try? bytes(at: localConfigURL) else { return false }
        return local != (try? bytes(at: iCloudConfigURL))
    }

    private var hasReadableICloudCopy: Bool {
        guard let data = try? bytes(at: iCloudConfigURL) else { return false }
        return (try? JSONDecoder().decode(SavedConfig.self, from: data)) != nil
    }

    func disableICloudSync(snapshot: () -> SavedConfig) {
        guard !isLinkedByAnotherTool else {
            hyprLog(.notice, .config, "another tool put config.json where it is; leaving it alone")
            return
        }
        defer { watch.checkNow() }
        writesHeld = false
        guard isLocalSymlink else { return }
        guard let data = (try? bytes(at: localConfigURL)) ?? encode(snapshot(), for: localConfigURL) else {
            return
        }
        let temp = URL(fileURLWithPath: "\(localConfigURL.path).tmp-\(UUID().uuidString)")
        do {
            try data.write(to: temp)
            Self.copyMode(from: localConfigURL, to: temp)
            try Self.rename(temp, over: localConfigURL)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            hyprLog(.warning, .config, "iCloud link not removed: \(Self.code(of: error))")
        }
    }

    private static func copyMode(from source: URL, to destination: URL) {
        let fm = FileManager.default
        guard let mode = try? fm.attributesOfItem(atPath: writeTarget(of: source).path)[.posixPermissions] else { return }
        try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: destination.path)
    }

    @discardableResult
    func ensureICloudSymlinkIntegrity(snapshot: () -> SavedConfig) -> Bool {
        guard !isLocalSymlink, !isLinkedByAnotherTool else { return false }

        guard FileManager.default.fileExists(atPath: iCloudConfigURL.path) else {
            enableICloudSync(snapshot: snapshot)
            return false
        }
        return joinICloud()
    }

    private func joinICloud() -> Bool {
        switch contents(of: localConfigURL) {
        case .missing:
            break
        case .blocked(let reason):
            hyprLog(.warning, .config, "config.json not linked to iCloud: can't read it to keep a copy (\(reason))")
            return false
        case .data(let local):
            if local != (try? bytes(at: iCloudConfigURL)),
               !keepCopy(local, of: localConfigURL, suffix: "replaced") {
                return false
            }
        }
        guard linkLocalToICloud() else { return false }
        writesHeld = false
        hyprLog(.notice, .config, "config.json linked to the copy in iCloud")
        return true
    }

    private func linkLocalToICloud() -> Bool {
        let fm = FileManager.default
        let temp = URL(fileURLWithPath: "\(localConfigURL.path).link-\(UUID().uuidString)")
        do {
            try fm.createSymbolicLink(at: temp, withDestinationURL: iCloudConfigURL)
            try Self.rename(temp, over: localConfigURL)
            return true
        } catch {
            try? fm.removeItem(at: temp)
            hyprLog(.warning, .config, "couldn't link config.json to iCloud: \(Self.code(of: error))")
            return false
        }
    }

    private static func rename(_ source: URL, over destination: URL) throws {
        guard Darwin.rename(source.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    func startFileWatcher() {
        watchEpoch += 1
        watcherWanted = true
        for file in ConfigFile.allCases where baseline[file] == nil {
            baseline[file] = FileMark.of(url(of: file))
        }
        watch.start(epoch: watchEpoch)
    }

    var isWatchingFile: Bool { watch.isSubscribed(ConfigFile.config.rawValue) }

    var isWatchingMonitorFile: Bool { watch.isSubscribed(ConfigFile.monitor.rawValue) }

    func stopFileWatcher() {
        watchEpoch += 1
        watcherWanted = false
        watch.stop()
    }

    private func reconcile(epoch: Int, written: Set<Int>) {
        guard epoch == watchEpoch else { return }
        var changed = false
        for file in ConfigFile.allCases {
            let now = FileMark.of(url(of: file))
            guard baseline[file] != now || written.contains(file.rawValue) else { continue }
            baseline[file] = now
            changed = true
        }
        guard changed else { return }
        watch.checkNow()
        onFileChanged?()
    }

    private func reportOwnWrite() {
        guard !ownWriteReportPending else { return }
        ownWriteReportPending = true
        let epoch = watchEpoch
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ownWriteReportPending = false
            if self.watcherWanted, epoch == self.watchEpoch { self.onFileChanged?() }
        }
    }
}

private struct FileMark: Equatable {
    struct Entry: Equatable {
        let device: dev_t
        let inode: ino_t
        let isLink: Bool
    }

    struct Content: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: Int64
        let changed: Int64
    }

    let entry: Entry?
    let folder: Entry?
    let content: Content?

    static func of(_ url: URL) -> FileMark {
        of(path: url.path, folder: url.deletingLastPathComponent().path)
    }

    static func of(path: String, folder: String) -> FileMark {
        var info = stat()
        var content: Content?
        if fstatat(AT_FDCWD, path, &info, 0) == 0 {
            content = Content(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                              modified: nanoseconds(info.st_mtimespec), changed: nanoseconds(info.st_ctimespec))
        }
        return FileMark(entry: entry(at: path), folder: entry(at: folder), content: content)
    }

    private static func entry(at path: String) -> Entry? {
        var info = stat()
        guard fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return Entry(device: info.st_dev, inode: info.st_ino, isLink: info.st_mode & S_IFMT == S_IFLNK)
    }

    private static func nanoseconds(_ time: timespec) -> Int64 {
        Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }
}

private final class ConfigWatch {
    var onObserved: ((_ epoch: Int, _ written: Set<Int>) -> Void)?

    private let paths: [(file: String, folder: String)]
    private let interval: TimeInterval
    private let opener: ConfigStore.WatchOpener
    private let queue = DispatchQueue(label: "com.jhayonline.OsXLand.config-watch", qos: .utility)

    private struct Leaf {
        let device: dev_t
        let inode: ino_t
        let source: DispatchSourceFileSystemObject
    }

    private var timer: DispatchSourceTimer?
    private var epoch = 0
    private var observed: [FileMark]?
    private var leaves: [Leaf?]

    init(urls: [URL], interval: TimeInterval, opener: @escaping ConfigStore.WatchOpener) {
        self.paths = urls.map { ($0.path, $0.deletingLastPathComponent().path) }
        self.interval = interval
        self.opener = opener
        self.leaves = Array(repeating: nil, count: urls.count)
    }

    deinit {
        timer?.cancel()
        leaves.forEach { $0?.source.cancel() }
    }

    func start(epoch: Int) {
        queue.sync {
            halt()
            self.epoch = epoch
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.look() }
            timer.resume()
            self.timer = timer
            look()
        }
    }

    func stop() {
        queue.sync { halt() }
    }

    func checkNow() {
        queue.async { [weak self] in
            guard let self, self.timer != nil else { return }
            self.look()
        }
    }

    func isSubscribed(_ index: Int) -> Bool {
        queue.sync { timer != nil && leaves[index] != nil }
    }

    private func halt() {
        timer?.cancel()
        timer = nil
        observed = nil
        for index in leaves.indices {
            leaves[index]?.source.cancel()
            leaves[index] = nil
        }
    }

    private func look(written: Int? = nil) {
        let marks = paths.map { FileMark.of(path: $0.file, folder: $0.folder) }
        for (index, mark) in marks.enumerated() { follow(index, mark.content) }
        guard observed != marks || written != nil else { return }
        observed = marks
        let epoch = epoch
        let written: Set<Int> = written.map { [$0] } ?? []
        DispatchQueue.main.async { [weak self] in self?.onObserved?(epoch, written) }
    }

    private func follow(_ index: Int, _ content: FileMark.Content?) {
        if let leaf = leaves[index], let content, leaf.device == content.device, leaf.inode == content.inode {
            return
        }
        leaves[index]?.source.cancel()
        leaves[index] = nil
        guard content != nil else { return }
        let fd = opener(paths[index].file, O_EVTONLY | O_NONBLOCK)
        guard fd >= 0 else { return }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self, unowned source] in
            let wasWritten = !source.data.isDisjoint(with: [.write, .extend])
            self?.look(written: wasWritten ? index : nil)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        leaves[index] = Leaf(device: info.st_dev, inode: info.st_ino, source: source)
    }
}

struct SavedConfig: Codable {
    let version: Int?
    let keybinds: [Keybind]
    let gapSize: CGFloat
    let outerPadding: CGFloat
    let enabled: Bool
    let focusFollowsMouse: Bool?
    let superKey: SuperKey?
    let excludedBundleIDs: [String]?
    let showMenuBarIndicator: Bool?
    var overlayAppearance: OverlayAppearance? = nil
    let maxSplitsPerMonitor: [String: Int]?
    let disabledMonitors: [String]?
    let showFocusBorder: Bool?
    let focusBorderColorHex: String?
    let floatingBorderColorHex: String?
    let focusBracketStyle: FocusBracketStyle?
    let focusBracketColorHex: String?
    let focusBracketRadius: CGFloat?
    let focusBracketThickness: CGFloat?
    var focusBracketLength: CGFloat? = nil
    let dimInactiveWindows: Bool?
    let dimIntensity: Double?
    let mouseHoverPollHz: Int?
    let chromeFadeDurationSec: Double?
    let windowCornerRadius: CGFloat?
    let scratchpadTileByDefault: Bool?
    let scratchpadRegionInset: CGFloat?
    var restoreLayoutOnLaunch: Bool? = nil
    var windowRules: [WindowRule]? = nil
    var floatingRules: [FloatingRule]? = nil
    var workspaceNames: [String: String]? = nil
    var overlayAccentHex: String? = nil
    var keepCursorOnWorkspaceSwitch: Bool? = nil
    var keepFloatingWindowsInFront: Bool? = nil
    var animateFocusIndicator: Bool? = nil
    var focusBorderFlash: Bool? = nil
    var showNotch: Bool? = nil
    var notchOpensOnHover: Bool? = nil
    var notchShowsScreenshots: Bool? = nil
    var doubleTapSuperTogglesCapsLock: Bool? = nil
    var scratchpads: [ScratchpadDefinition]? = nil
    var offeredDefaultKeys: [String]? = nil
    var swipeBetweenWorkspaces: Bool? = nil
    var swipeDirection: SwipeDirection? = nil
}

extension SavedConfig {
    enum CodingKeys: String, CodingKey {
        case version, keybinds, gapSize, outerPadding, enabled
        case focusFollowsMouse, excludedBundleIDs, showMenuBarIndicator, overlayAppearance
        case superKey = "hyprKey"
        case maxSplitsPerMonitor, disabledMonitors
        case showFocusBorder, focusBorderColorHex, floatingBorderColorHex
        case focusBracketStyle, focusBracketColorHex, focusBracketRadius, focusBracketThickness
        case focusBracketLength
        case dimInactiveWindows, dimIntensity, mouseHoverPollHz
        case chromeFadeDurationSec, windowCornerRadius
        case scratchpadTileByDefault, scratchpadRegionInset
        case restoreLayoutOnLaunch
        case windowRules
        case floatingRules
        case workspaceNames
        case overlayAccentHex
        case keepCursorOnWorkspaceSwitch
        case keepFloatingWindowsInFront
        case animateFocusIndicator
        case focusBorderFlash
        case showNotch
        case notchOpensOnHover
        case notchShowsScreenshots
        case doubleTapSuperTogglesCapsLock = "doubleTapHyprTogglesCapsLock"
        case scratchpads
        case offeredDefaultKeys
        case swipeBetweenWorkspaces
        case swipeDirection
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        var kept: [Keybind] = []
        var arr = try c.nestedUnkeyedContainer(forKey: .keybinds)
        while !arr.isAtEnd {
            if (try? arr.decodeNil()) == true {
                hyprLog(.warning, .config, "skipping null entry in keybinds")
                continue
            }
            guard let element = try? arr.decode(FailableKeybind.self) else {
                hyprLog(.warning, .config, "stopped decoding keybinds early on an unreadable element")
                break
            }
            if let kb = element.keybind { kept.append(kb) }
        }
        self.keybinds = kept

        self.version = try c.decodeIfPresent(Int.self, forKey: .version)
        self.gapSize = try c.decode(CGFloat.self, forKey: .gapSize)
        self.outerPadding = try c.decode(CGFloat.self, forKey: .outerPadding)
        self.enabled = try c.decode(Bool.self, forKey: .enabled)
        self.focusFollowsMouse = Self.tolerant(c, .focusFollowsMouse)
        self.superKey = Self.tolerant(c, .superKey)
        self.excludedBundleIDs = Self.tolerant(c, .excludedBundleIDs)
        self.showMenuBarIndicator = Self.tolerant(c, .showMenuBarIndicator)
        self.overlayAppearance = c.contains(.overlayAppearance)
            ? ((try? c.decode(OverlayAppearance.self, forKey: .overlayAppearance))
                ?? UserConfigDefaults.overlayAppearance)
            : nil
        self.maxSplitsPerMonitor = Self.tolerant(c, .maxSplitsPerMonitor)
        self.disabledMonitors = Self.tolerant(c, .disabledMonitors)
        self.showFocusBorder = Self.tolerant(c, .showFocusBorder)
        self.focusBorderColorHex = Self.tolerant(c, .focusBorderColorHex)
        self.floatingBorderColorHex = Self.tolerant(c, .floatingBorderColorHex)
        if c.contains(.focusBracketStyle) {
            self.focusBracketStyle = (try? c.decode(
                FocusBracketStyle.self,
                forKey: .focusBracketStyle)) ?? UserConfigDefaults.focusBracketStyle
        } else {
            self.focusBracketStyle = nil
        }
        self.focusBracketColorHex = Self.tolerant(c, .focusBracketColorHex)
        self.focusBracketRadius = Self.tolerant(c, .focusBracketRadius)
        self.focusBracketThickness = Self.tolerant(c, .focusBracketThickness)
        self.focusBracketLength = Self.tolerant(c, .focusBracketLength)
        self.dimInactiveWindows = Self.tolerant(c, .dimInactiveWindows)
        self.dimIntensity = Self.tolerant(c, .dimIntensity)
        self.mouseHoverPollHz = Self.tolerant(c, .mouseHoverPollHz)
        self.chromeFadeDurationSec = Self.tolerant(c, .chromeFadeDurationSec)
        self.windowCornerRadius = Self.tolerant(c, .windowCornerRadius)
        self.scratchpadTileByDefault = Self.tolerant(c, .scratchpadTileByDefault)
        self.scratchpadRegionInset = Self.tolerant(c, .scratchpadRegionInset)
        self.restoreLayoutOnLaunch = Self.tolerant(c, .restoreLayoutOnLaunch)
        self.windowRules = Self.tolerantWindowRules(c)
        self.floatingRules = Self.tolerantFloatingRules(c)
        self.workspaceNames = Self.tolerantWorkspaceNames(c)
        self.overlayAccentHex = Self.tolerant(c, .overlayAccentHex)
        self.keepCursorOnWorkspaceSwitch = Self.tolerant(c, .keepCursorOnWorkspaceSwitch)
        self.keepFloatingWindowsInFront = Self.tolerant(c, .keepFloatingWindowsInFront)
        self.animateFocusIndicator = Self.tolerant(c, .animateFocusIndicator)
        self.focusBorderFlash = Self.tolerant(c, .focusBorderFlash)
        self.showNotch = Self.tolerant(c, .showNotch)
        self.notchOpensOnHover = Self.tolerant(c, .notchOpensOnHover)
        self.notchShowsScreenshots = Self.tolerant(c, .notchShowsScreenshots)
        self.doubleTapSuperTogglesCapsLock = Self.tolerant(c, .doubleTapSuperTogglesCapsLock)
        self.scratchpads = Self.tolerantScratchpads(c)
        self.offeredDefaultKeys = Self.tolerant(c, .offeredDefaultKeys)
        self.swipeBetweenWorkspaces = Self.tolerant(c, .swipeBetweenWorkspaces)
        self.swipeDirection = Self.tolerant(c, .swipeDirection)
    }

    private static func tolerantScratchpads(_ c: KeyedDecodingContainer<CodingKeys>) -> [ScratchpadDefinition]? {
        guard c.contains(.scratchpads), (try? c.decodeNil(forKey: .scratchpads)) == false else { return nil }
        guard var arr = try? c.nestedUnkeyedContainer(forKey: .scratchpads) else {
            hyprLog(.notice, .config, "config.json has a scratchpads value this build can't read; using none")
            return nil
        }
        var kept: [ScratchpadDefinition] = []
        while !arr.isAtEnd {
            if (try? arr.decodeNil()) == true { continue }
            guard let element = try? arr.decode(FailableScratchpadDefinition.self) else { break }
            guard let definition = element.definition else { continue }
            guard definition.id >= ScratchpadID.firstCustom else {
                hyprLog(.warning, .config, "skipping scratchpad with id \(definition.id), below \(ScratchpadID.firstCustom)")
                continue
            }
            guard !kept.contains(where: { $0.id == definition.id }) else {
                hyprLog(.warning, .config, "skipping second scratchpad with id \(definition.id)")
                continue
            }
            kept.append(ScratchpadDefinition(id: definition.id, name: ScratchpadDefinition.savedName(definition.name)))
        }
        return kept
    }

    private static func tolerantWorkspaceNames(_ c: KeyedDecodingContainer<CodingKeys>) -> [String: String]? {
        let valid = Set(Constants.workspaceRange.map(String.init))
        let names: [String: String]? = tolerant(c, .workspaceNames)
        let kept = names?.filter { valid.contains($0.key) && !$0.value.isEmpty }
        return kept?.isEmpty == false ? kept : nil
    }

    private static func tolerantWindowRules(_ c: KeyedDecodingContainer<CodingKeys>) -> [WindowRule]? {
        guard c.contains(.windowRules), (try? c.decodeNil(forKey: .windowRules)) == false else { return nil }
        guard var arr = try? c.nestedUnkeyedContainer(forKey: .windowRules) else {
            hyprLog(.notice, .config, "config.json has a windowRules value this build can't read; using no rules")
            return nil
        }
        var kept: [WindowRule] = []
        while !arr.isAtEnd {
            if (try? arr.decodeNil()) == true { continue }
            guard let element = try? arr.decode(FailableWindowRule.self) else { break }
            if let rule = element.rule { kept.append(rule) }
        }
        return kept
    }

    private static func tolerantFloatingRules(_ c: KeyedDecodingContainer<CodingKeys>) -> [FloatingRule]? {
        guard c.contains(.floatingRules), (try? c.decodeNil(forKey: .floatingRules)) == false else { return nil }
        guard var arr = try? c.nestedUnkeyedContainer(forKey: .floatingRules) else {
            hyprLog(.notice, .config, "config.json has a floatingRules value this build can't read; using no rules")
            return nil
        }
        var kept: [FloatingRule] = []
        while !arr.isAtEnd {
            if (try? arr.decodeNil()) == true { continue }
            guard let element = try? arr.decode(FailableFloatingRule.self) else { break }
            if let rule = element.rule { kept.append(rule) }
        }
        return kept
    }

    private static func tolerant<T: Decodable>(_ c: KeyedDecodingContainer<CodingKeys>,
                                               _ key: CodingKeys) -> T? {
        do {
            return try c.decodeIfPresent(T.self, forKey: key)
        } catch {
            hyprLog(.notice, .config,
                    "config.json has a \(key.stringValue) value this build can't read; using the default")
            return nil
        }
    }
}

private struct FailableKeybind: Decodable {
    let keybind: Keybind?

    init(from decoder: Decoder) throws {
        do {
            keybind = try Keybind(from: decoder)
        } catch {
            keybind = nil
            hyprLog(.warning, .config, "skipping keybind with an unknown or malformed action")
        }
    }
}

private struct FailableWindowRule: Decodable {
    let rule: WindowRule?

    init(from decoder: Decoder) throws {
        do {
            rule = try WindowRule(from: decoder)
        } catch {
            rule = nil
            hyprLog(.warning, .config, "skipping malformed window rule")
        }
    }
}

private struct FailableFloatingRule: Decodable {
    let rule: FloatingRule?

    init(from decoder: Decoder) throws {
        do {
            rule = try FloatingRule(from: decoder)
        } catch {
            rule = nil
            hyprLog(.warning, .config, "skipping malformed float or tile rule")
        }
    }
}

private struct FailableScratchpadDefinition: Decodable {
    let definition: ScratchpadDefinition?

    init(from decoder: Decoder) throws {
        do {
            definition = try ScratchpadDefinition(from: decoder)
        } catch {
            definition = nil
            hyprLog(.warning, .config, "skipping malformed scratchpad")
        }
    }
}

struct EdgePadding: Codable, Equatable {
    var top: CGFloat? = nil
    var left: CGFloat? = nil
    var bottom: CGFloat? = nil
    var right: CGFloat? = nil

    var isEmpty: Bool { top == nil && left == nil && bottom == nil && right == nil }
}

extension EdgePadding {
    private enum CodingKeys: String, CodingKey {
        case top, left, bottom, right
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func side(_ key: CodingKeys) -> CGFloat? {
            do {
                return try c.decodeIfPresent(CGFloat.self, forKey: key)
            } catch {
                hyprLog(.notice, .config,
                        "monitor-config.json has a \(key.stringValue) padding this build can't read; using outer padding")
                return nil
            }
        }
        self.init(top: side(.top), left: side(.left), bottom: side(.bottom), right: side(.right))
    }
}

struct SavedMonitorConfig: Codable {
    let maxSplitsPerMonitor: [String: Int]?
    let disabledMonitors: [String]?
    var outerPaddingPerMonitor: [String: EdgePadding]? = nil
    var workspaceMonitors: [String: [Int]]? = nil
    var workspaceMonitorsPerDisplaySet: [DisplaySetWorkspaces]? = nil
    var statusExportEnabled: Bool? = nil
    var statusHookCommand: String? = nil
    var externalControlEnabled: Bool? = nil
}

extension SavedMonitorConfig {
    private enum CodingKeys: String, CodingKey {
        case maxSplitsPerMonitor, disabledMonitors, outerPaddingPerMonitor, workspaceMonitors,
             workspaceMonitorsPerDisplaySet, statusExportEnabled, statusHookCommand, externalControlEnabled
    }

    private enum LegacyKeys: String, CodingKey {
        case topPaddingPerMonitor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func tolerant<T: Decodable, K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> T? {
            do {
                return try c.decodeIfPresent(T.self, forKey: key)
            } catch {
                hyprLog(.notice, .config,
                        "monitor-config.json has a \(key.stringValue) value this build can't read; using the default")
                return nil
            }
        }
        var padding: [String: EdgePadding]? = tolerant(c, .outerPaddingPerMonitor)
        if !c.contains(.outerPaddingPerMonitor) {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let top: [String: CGFloat]? = tolerant(legacy, .topPaddingPerMonitor)
            padding = top?.mapValues { EdgePadding(top: $0) }
        }
        self.init(maxSplitsPerMonitor: tolerant(c, .maxSplitsPerMonitor),
                  disabledMonitors: tolerant(c, .disabledMonitors),
                  outerPaddingPerMonitor: padding,
                  workspaceMonitors: tolerant(c, .workspaceMonitors),
                  workspaceMonitorsPerDisplaySet: Self.tolerantDisplaySets(c),
                  statusExportEnabled: tolerant(c, .statusExportEnabled),
                  statusHookCommand: tolerant(c, .statusHookCommand),
                  externalControlEnabled: tolerant(c, .externalControlEnabled))
    }
}

extension SavedMonitorConfig {
    private static func tolerantDisplaySets(_ c: KeyedDecodingContainer<CodingKeys>) -> [DisplaySetWorkspaces]? {
        guard c.contains(.workspaceMonitorsPerDisplaySet),
              (try? c.decodeNil(forKey: .workspaceMonitorsPerDisplaySet)) == false else { return nil }
        guard var arr = try? c.nestedUnkeyedContainer(forKey: .workspaceMonitorsPerDisplaySet) else {
            hyprLog(.notice, .config,
                    "monitor-config.json has a workspaceMonitorsPerDisplaySet value this build can't read; using workspaceMonitors")
            return nil
        }
        var kept: [DisplaySetWorkspaces] = []
        while !arr.isAtEnd {
            if (try? arr.decodeNil()) == true { continue }
            guard let element = try? arr.decode(FailableDisplaySetWorkspaces.self) else { break }
            guard let entry = element.entry else { continue }
            let key = WorkspaceHomeResolver.displaySet(entry.displays)
            if kept.contains(where: { WorkspaceHomeResolver.displaySet($0.displays) == key }) {
                hyprLog(.notice, .config, "monitor-config.json lists one display set twice; the first entry applies")
                continue
            }
            kept.append(entry)
        }
        return kept
    }
}

struct DisplaySetWorkspaces: Codable, Equatable {
    var displays: [String]
    var workspaceMonitors: [String: [Int]]
}

extension DisplaySetWorkspaces {
    private enum CodingKeys: String, CodingKey {
        case displays, workspaceMonitors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let displays = try c.decode([String].self, forKey: .displays)
        guard !displays.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .displays, in: c, debugDescription: "no displays")
        }
        self.init(displays: displays,
                  workspaceMonitors: try c.decode([String: [Int]].self, forKey: .workspaceMonitors))
    }
}

private struct FailableDisplaySetWorkspaces: Decodable {
    let entry: DisplaySetWorkspaces?

    init(from decoder: Decoder) throws {
        do {
            entry = try DisplaySetWorkspaces(from: decoder)
        } catch {
            entry = nil
            hyprLog(.notice, .config, "skipping a workspaceMonitorsPerDisplaySet entry this build can't read")
        }
    }
}
