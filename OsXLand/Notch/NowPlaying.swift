import AppKit

struct NowPlaying: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval?
    var elapsed: TimeInterval
    var stamp: Date
    var rate: Double
    var isPlaying: Bool
    var appBundleID: String?
    var artworkID: String?

    func position(at now: Date) -> TimeInterval {
        var p = elapsed
        if isPlaying { p += now.timeIntervalSince(stamp) * (rate > 0 ? rate : 1) }
        p = max(0, p)
        if let duration, duration > 0 { p = min(p, duration) }
        return p
    }

    func skipTarget(by seconds: TimeInterval, at now: Date) -> TimeInterval {
        let target = max(0, position(at: now) + seconds)
        if let duration, duration > 0 { return min(target, max(0, duration - 1)) }
        return target
    }

    static func appBundleID(bundle: String?, parent: String?) -> String? {
        if let parent, !parent.isEmpty { return parent }
        return bundle
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

enum NowPlayingMessage: Equatable {
    case ready
    case nothing
    case track(NowPlaying, artwork: Data?)
    case failed(String)

    static func parse(_ line: Data, now: Date = Date()) -> NowPlayingMessage? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        if object["ready"] as? Bool == true { return .ready }
        if let error = object["error"] as? String { return .failed(error) }
        if object["empty"] as? Bool == true { return .nothing }
        let title = (object["title"] as? String) ?? ""
        guard !title.isEmpty else { return .nothing }
        let playing = object["playing"] as? Bool ?? false
        let stamp = (object["timestamp"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? now
        let duration = (object["duration"] as? Double).flatMap { $0 > 0 ? $0 : nil }
        let track = NowPlaying(
            title: title,
            artist: (object["artist"] as? String) ?? "",
            album: (object["album"] as? String) ?? "",
            duration: duration,
            elapsed: (object["elapsed"] as? Double) ?? 0,
            stamp: stamp,
            rate: (object["rate"] as? Double) ?? (playing ? 1 : 0),
            isPlaying: playing,
            appBundleID: NowPlaying.appBundleID(bundle: object["bundle"] as? String, parent: object["parent"] as? String),
            artworkID: object["artworkID"] as? String)
        let artwork = (object["artwork"] as? String).flatMap { Data(base64Encoded: $0) }
        return .track(track, artwork: artwork)
    }
}

enum MediaCommand: Equatable {
    case toggle
    case next
    case previous
    case seek(TimeInterval)

    var line: String {
        switch self {
        case .toggle: return "toggle"
        case .next: return "next"
        case .previous: return "previous"
        case .seek(let position): return String(format: "seek %.2f", position)
        }
    }
}

final class NowPlayingService {
    var onChange: (NowPlaying?, NSImage?) -> Void = { _, _ in }

    private(set) var track: NowPlaying?
    private(set) var artwork: NSImage?
    private var artworkID: String?
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var running = false
    private var restartDelay: TimeInterval = 2

    static let perl = URL(fileURLWithPath: "/usr/bin/perl")
    static let script = """
        require DynaLoader;
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $sym = DynaLoader::dl_find_symbol($lib, "osxland_media_run") or die "osxland_media_run missing";
        DynaLoader::dl_install_xsub("main::run", $sym);
        run();
        """

    static var helperURL: URL? {
        Bundle.main.url(forResource: "libOsXLandMedia", withExtension: "dylib")
    }

    func start() {
        mainThreadOnly()
        guard !running else { return }
        running = true
        launch()
    }

    func stop() {
        mainThreadOnly()
        guard running else { return }
        running = false
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
    }

    func send(_ command: MediaCommand) {
        mainThreadOnly()
        guard let input else { return }
        if case .toggle = command, var t = track {
            t.elapsed = t.position(at: Date())
            t.stamp = Date()
            t.isPlaying.toggle()
            track = t
            onChange(track, artwork)
        }
        if case .seek(let position) = command, var t = track {
            t.elapsed = position
            t.stamp = Date()
            track = t
            onChange(track, artwork)
        }
        try? input.write(contentsOf: Data((command.line + "\n").utf8))
    }

    private func launch() {
        guard running else { return }
        guard let helper = Self.helperURL else {
            hyprLog(.notice, .notch, "now playing: libOsXLandMedia.dylib is missing from the app")
            return
        }
        let p = Process()
        p.executableURL = Self.perl
        p.arguments = ["-e", Self.script, helper.path]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { self?.received(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            hyprLog(.notice, .notch, "now playing helper: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        p.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async { self?.ended(finished) }
        }
        do {
            try p.run()
        } catch {
            hyprLog(.notice, .notch, "now playing helper didn't start: \(error.localizedDescription)")
            return
        }
        process = p
        input = stdin.fileHandleForWriting
        buffer.removeAll()
        hyprLog(.notice, .notch, "now playing helper started (pid \(p.processIdentifier))")
    }

    private func ended(_ finished: Process) {
        guard finished === process else { return }
        process = nil
        input = nil
        guard running else { return }
        hyprLog(.notice, .notch, "now playing helper exited (\(finished.terminationStatus)); restarting in \(Int(restartDelay))s")
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.launch() }
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let message = NowPlayingMessage.parse(Data(line)) else { continue }
            apply(message)
        }
    }

    private func apply(_ message: NowPlayingMessage) {
        switch message {
        case .ready:
            restartDelay = 2
        case .failed(let reason):
            hyprLog(.notice, .notch, "now playing unavailable: \(reason)")
        case .nothing:
            guard var t = track else { return }
            if t.isPlaying {
                t.elapsed = t.position(at: Date())
                t.stamp = Date()
                t.isPlaying = false
                track = t
                onChange(track, artwork)
            }
        case .track(let t, let data):
            var artChanged = false
            if let data, let image = NSImage(data: data) {
                artwork = image
                artworkID = t.artworkID
                artChanged = true
            } else if t.artworkID == nil || t.artworkID != artworkID {
                artChanged = artwork != nil
                artwork = nil
                artworkID = nil
            }
            guard t != track || artChanged else { return }
            if t.title != track?.title || t.isPlaying != track?.isPlaying {
                hyprLog(.debug, .notch, "now playing: \(t.isPlaying ? "playing" : "paused") '\(t.title)' from \(t.appBundleID ?? "?")")
            }
            track = t
            onChange(track, artwork)
        }
    }
}
