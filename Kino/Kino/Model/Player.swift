import AppKit
import MediaPlayer

@MainActor @Observable
final class Player {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }

    struct Notice: Equatable {
        let symbol: String
        let text: String
        let id = UUID()
    }

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    private static let settings: UserDefaults = {
        guard NSClassFromString("XCTestCase") != nil, let tests = UserDefaults(suiteName: "KinoTests") else { return .standard }
        tests.removePersistentDomain(forName: "KinoTests")
        return tests
    }()

    private(set) var phase = Phase.idle
    private(set) var info = MediaInfo()
    private(set) var queue = PlayQueue(isShuffled: Player.settings.bool(forKey: "shuffle"))
    private(set) var playMode = Player.settings.string(forKey: "playMode").flatMap(PlayMode.init) ?? .queue
    private(set) var title = ""
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var ambient: Ambient?
    private(set) var artwork: NSImage?
    private(set) var still: NSImage?
    private(set) var notice: Notice?
    private(set) var audioTrack: Int?
    private(set) var subtitleTrack: Int?
    private(set) var subtitleFiles: [URL] = []
    private(set) var subtitleFile: URL?
    private(set) var effects = SoundEffects.normal
    private(set) var hasEnded = false
    private(set) var selection: Set<Int> = []
    private(set) var isSelecting = false
    var showsQueue = false { didSet { if showsQueue { showsSound = false } else { stopSelecting() } } }
    var showsSound = false { didSet { if showsSound { showsQueue = false } } }
    var fills = false { didSet { if oldValue != fills { onLayoutChange?() } } }
    var volume: Float = UserDefaults.standard.object(forKey: "volume") as? Float ?? 1 {
        didSet {
            engine?.volume = volume * volume
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    var isMuted = false { didSet { engine?.isMuted = isMuted } }

    @ObservationIgnored private(set) var engine: PlaybackEngine?
    @ObservationIgnored private(set) var grabber: FrameGrabber?
    @ObservationIgnored var onEngineChange: (() -> Void)?
    @ObservationIgnored var onLayoutChange: (() -> Void)?
    @ObservationIgnored var onFirstFrame: (() -> Void)?
    @ObservationIgnored private var selectionStart: Int?
    @ObservationIgnored private var seekSerial = 0
    @ObservationIgnored private var settledSerial = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAmbient: [(Ambient, Double)] = []

    var duration: Double { info.duration }
    var isAudioOnly: Bool { phase == .ready && !info.hasVideo }
    var url: URL? { queue.current }
    var detail: String? {
        if isAudioOnly {
            let parts = [info.artist, info.album].compactMap { $0 }
            if !parts.isEmpty { return parts.joined(separator: ", ") }
        }
        return queue.items.count > 1 ? "\(queue.index + 1) of \(queue.items.count)" : nil
    }
    var chapter: String? { info.chapters.last { $0.start <= time + 0.01 }?.title }

    func open(_ urls: [URL]) {
        let subtitles = urls.filter(MediaName.isSubtitle)
        let media = PlayQueue.expand(urls)
        if media.isEmpty {
            if let file = subtitles.first, phase == .ready { loadSubtitles(file) }
            return
        }
        save()
        stopSelecting()
        queue.playNow(media)
        load()
        if let file = subtitles.first { loadSubtitles(file) }
    }

    func play(at index: Int) {
        guard queue.items.indices.contains(index) else { return }
        save()
        queue.move(to: index)
        load()
    }

    var canGoNext: Bool { queue.hasNext || playMode == .repeatQueue && queue.items.count > 1 }

    func next() {
        if queue.hasNext {
            play(at: queue.index + 1)
        } else if canGoNext {
            save()
            stopSelecting()
            queue.startOver()
            load()
        }
    }

    func setPlayMode(_ mode: PlayMode) {
        playMode = mode
        Self.settings.set(mode.rawValue, forKey: "playMode")
        show(mode.symbol, mode.name)
    }

    func cyclePlayMode() {
        let modes = PlayMode.allCases
        setPlayMode(modes[(modes.firstIndex(of: playMode)! + 1) % modes.count])
    }

    func toggleShuffle() {
        stopSelecting()
        queue.setShuffled(!queue.isShuffled)
        Self.settings.set(queue.isShuffled, forKey: "shuffle")
        show("shuffle", queue.isShuffled ? "Shuffle on" : "Shuffle off")
    }

    func previous() {
        if time > 5 || !queue.hasPrevious { seek(to: 0) } else { play(at: queue.index - 1) }
    }

    func startSelecting() { isSelecting = true }

    func stopSelecting() {
        isSelecting = false
        selection = []
        selectionStart = nil
    }

    func toggleSelection(_ index: Int) {
        isSelecting = true
        selection.formSymmetricDifference([index])
        selectionStart = index
    }

    func extendSelection(to index: Int) {
        isSelecting = true
        let start = selectionStart ?? queue.index
        selection.formUnion(min(start, index)...max(start, index))
        selectionStart = index
    }

    func selectAll() {
        isSelecting = true
        selection = selection.count == queue.items.count ? [] : Set(queue.items.indices)
    }

    func removeSelection() {
        if !selection.isEmpty { remove(selection) }
    }

    func remove(_ gone: Set<Int>) {
        let losesCurrent = gone.contains(queue.index)
        let wasPlaying = isPlaying || phase != .ready
        if losesCurrent { save() }
        queue.remove(gone)
        stopSelecting()
        if queue.items.isEmpty { close() } else if losesCurrent { load(isPlaying: wasPlaying) }
    }

    func close() {
        save()
        unload()
        queue = PlayQueue(isShuffled: queue.isShuffled)
        showsQueue = false
        showsSound = false
        phase = .idle
        NowPlaying.shared.clear(self)
    }

    func togglePlay() {
        guard phase == .ready else { return }
        if hasEnded { replay() } else { setPlaying(!isPlaying) }
    }

    private func replay() {
        isPlaying = true
        engine?.setPlaying(true)
        seek(to: 0)
    }

    private func finish() {
        switch playMode {
        case .repeatOne: replay()
        case .repeatQueue where !canGoNext: replay()
        case .queue where canGoNext, .repeatQueue: next()
        case .queue, .one: NowPlaying.shared.update(self)
        }
    }

    func setPlaying(_ playing: Bool) {
        guard phase == .ready, isPlaying != playing else { return }
        isPlaying = playing
        engine?.setPlaying(playing)
        if !playing { save() }
        NowPlaying.shared.update(self)
    }

    func seek(to target: Double, exact: Bool = true) {
        guard phase == .ready else { return }
        seekSerial += 1
        hasEnded = false
        time = min(max(0, target), max(0, duration))
        pendingAmbient = []
        engine?.seek(to: time, exact: exact, serial: seekSerial)
    }

    func skip(_ amount: Double) {
        guard phase == .ready else { return }
        seek(to: time + amount)
        show(amount < 0 ? "gobackward" : "goforward", MediaName.clock(time))
    }

    func skipChapter(_ direction: Int) {
        let target = direction > 0 ? info.chapters.first { $0.start > time + 0.5 } : info.chapters.last { $0.start < time - 3 }
        guard let target else { return }
        seek(to: target.start)
        show("bookmark", target.title ?? MediaName.clock(target.start))
    }

    func step(_ frames: Int) {
        guard phase == .ready, info.hasVideo else { return }
        isPlaying = false
        engine?.step(frames)
        NowPlaying.shared.update(self)
    }

    func changeVolume(by amount: Float) {
        if isMuted, amount > 0 { isMuted = false }
        volume = min(1, max(0, volume + amount))
        show(volumeSymbol, "\(Int((volume * 100).rounded()))%")
    }

    func toggleMute() {
        isMuted.toggle()
        show(volumeSymbol, isMuted ? "Muted" : "\(Int((volume * 100).rounded()))%")
    }

    var volumeSymbol: String {
        if isMuted || volume == 0 { return "speaker.slash.fill" }
        return volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    func setRate(_ value: Float) {
        var changed = effects
        changed.speed = value
        set(changed)
        show("gauge.with.needle", Self.name(of: value))
    }

    func set(_ new: SoundEffects) {
        guard new != effects else { return }
        let changesRate = new.speed != effects.speed
        effects = new
        engine?.setEffects(new)
        if changesRate, phase == .ready { NowPlaying.shared.update(self) }
    }

    func changeRate(_ direction: Int) {
        let next = direction > 0 ? Self.rates.first { $0 > effects.speed + 0.001 } : Self.rates.last { $0 < effects.speed - 0.001 }
        if let next { setRate(next) }
    }

    static func name(of rate: Float) -> String {
        rate == 1 ? "Normal speed" : "\(rate.formatted(.number.precision(.fractionLength(0...2))))× speed"
    }

    func toggleFill() {
        fills.toggle()
        show(fills ? "arrow.up.left.and.arrow.down.right" : "rectangle.center.inset.filled", fills ? "Fill the window" : "Whole picture")
    }

    func selectAudio(_ track: Track) {
        audioTrack = track.id
        seekSerial += 1
        settledSerial = seekSerial
        engine?.selectAudio(track.id)
        show("waveform", track.label)
    }

    func selectSubtitle(_ track: Track?) {
        subtitleTrack = track?.id
        subtitleFile = nil
        engine?.selectSubtitle(track?.id)
        show("captions.bubble", track?.label ?? "Subtitles off")
    }

    func loadSubtitles(_ file: URL) {
        if !subtitleFiles.contains(file) { subtitleFiles.append(file) }
        subtitleFile = file
        subtitleTrack = nil
        engine?.loadSubtitles(file)
        if phase == .ready { show("captions.bubble", file.lastPathComponent) }
    }

    func cycleSubtitles() {
        let tracks = info.subtitleTracks
        guard !tracks.isEmpty else { return show("captions.bubble", "No subtitles in this file") }
        let index = tracks.firstIndex { $0.id == subtitleTrack }.map { $0 + 1 } ?? 0
        selectSubtitle(index < tracks.count ? tracks[index] : nil)
    }

    func cycleAudio() {
        let tracks = info.audioTracks
        guard tracks.count > 1, let index = tracks.firstIndex(where: { $0.id == audioTrack }) else { return }
        selectAudio(tracks[(index + 1) % tracks.count])
    }

    func show(_ symbol: String, _ text: String) {
        notice = Notice(symbol: symbol, text: text)
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(1.1))
            if !Task.isCancelled { notice = nil }
        }
    }

    func save() {
        guard phase == .ready, let url, duration > 0 else { return }
        lastSave = .now
        let position = hasEnded ? duration : time
        History.shared.record(url, title: title, position: position, duration: duration)
        guard info.hasVideo, let grabber, History.isWorthResuming(position: position, duration: duration) else { return }
        Task { if let still = await grabber.frame(at: position) { History.shared.saveStill(still, for: url) } }
    }

    private func load(isPlaying starts: Bool = true) {
        unload()
        guard let url else { return }
        phase = .loading
        title = MediaName.title(of: url)
        isPlaying = starts
        var options = PlaybackEngine.Options()
        options.isPlaying = starts
        options.start = History.shared.resumePoint(for: url) ?? 0
        options.effects = effects
        time = options.start
        let engine = PlaybackEngine(url: url, options: options) { [weak self] event in
            guard let self, self.url == url else { return }
            self.receive(event)
        }
        engine.volume = volume * volume
        engine.isMuted = isMuted
        self.engine = engine
        engine.start()
        let name = url.deletingPathExtension().lastPathComponent
        let beside = ((try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [])
            .filter { MediaName.isSubtitle($0) && $0.lastPathComponent.hasPrefix(name) }
        subtitleFiles = PlayQueue.sorted(beside)
        timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func unload() {
        timer?.invalidate()
        timer = nil
        engine?.stop()
        engine = nil
        grabber = nil
        info = MediaInfo()
        artwork = nil
        still = nil
        pendingAmbient = []
        seekSerial = 0
        settledSerial = 0
        hasEnded = false
        isPlaying = false
        subtitleFile = nil
        subtitleFiles = []
        subtitleTrack = nil
        audioTrack = nil
        time = 0
    }

    private func receive(_ event: PlaybackEngine.Event) {
        switch event {
        case .opened(let opened):
            info = opened
            phase = .ready
            if !opened.hasVideo, let name = opened.title { title = name }
            let audio = opened.audioTracks, subtitles = opened.subtitleTracks
            audioTrack = (audio.first { $0.isDefault } ?? audio.first)?.id
            subtitleTrack = (subtitles.first { $0.isDefault } ?? subtitles.first { $0.isForced })?.id
            artwork = opened.artwork.flatMap(NSImage.init(data:))
            if opened.hasVideo, let url {
                grabber = FrameGrabber(url: url)
                if artwork == nil { loadStill(from: url) }
            }
            if !opened.hasVideo {
                ambient = artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { AmbientSampler.sample($0) }
            }
            if let file = subtitleFile ?? (subtitles.isEmpty ? subtitleFiles.first : nil) { loadSubtitles(file) }
            onEngineChange?()
            NowPlaying.shared.update(self)
        case .ready(let serial, let start):
            settledSerial = max(settledSerial, serial)
            if serial == seekSerial || !isPlaying { time = start }
            onFirstFrame?()
            NowPlaying.shared.update(self)
        case .ambient(let sample, let moment):
            pendingAmbient.append((sample, moment))
            if ambient == nil || !isPlaying { tickAmbient(upTo: .infinity) }
        case .ended:
            hasEnded = true
            isPlaying = false
            time = duration
            save()
            finish()
        case .failed(let reason):
            isPlaying = false
            phase = .failed(reason)
            onEngineChange?()
        }
    }

    private func loadStill(from url: URL) {
        let source = FrameGrabber(url: url), moment = duration * 0.1
        Task { [weak self] in
            guard let frame = await source.frame(at: moment), let self, self.url == url, self.phase == .ready else { return }
            self.still = NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
            NowPlaying.shared.update(self)
        }
    }

    private func tick() {
        guard phase == .ready, let engine else { return }
        if isPlaying, settledSerial >= seekSerial {
            let now = engine.time
            if now.isFinite, abs(now - time) > 0.04 { time = min(max(0, now), max(duration, 0)) }
        }
        tickAmbient(upTo: time)
        if isPlaying, Date.now.timeIntervalSince(lastSave) > 15 { save() }
    }

    private func tickAmbient(upTo moment: Double) {
        guard let last = pendingAmbient.lastIndex(where: { $0.1 <= moment + 0.05 }) else { return }
        ambient = pendingAmbient[last].0
        pendingAmbient.removeFirst(last + 1)
    }
}

@MainActor
final class NowPlaying {
    static let shared = NowPlaying()

    private weak var player: Player?

    private init() {
        let center = MPRemoteCommandCenter.shared()
        on(center.togglePlayPauseCommand) { $0.togglePlay() }
        on(center.playCommand) { $0.setPlaying(true) }
        on(center.pauseCommand) { $0.setPlaying(false) }
        on(center.nextTrackCommand) { $0.next() }
        on(center.previousTrackCommand) { $0.previous() }
        center.changePlaybackPositionCommand.addTarget { event in
            let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            return MainActor.assumeIsolated {
                guard let position, let player = NowPlaying.shared.player else { return .noSuchContent }
                player.seek(to: position)
                return .success
            }
        }
    }

    private func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
        command.addTarget { _ in
            MainActor.assumeIsolated {
                guard let player = NowPlaying.shared.player else { return .noSuchContent }
                action(player)
                return .success
            }
        }
    }

    func update(_ player: Player) {
        if self.player !== player, !player.isPlaying, self.player != nil { return }
        self.player = player
        var details: [String: Any] = [
            MPMediaItemPropertyTitle: player.title,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.time,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? Double(player.effects.speed) : 0,
            MPNowPlayingInfoPropertyMediaType: player.info.hasVideo ? MPNowPlayingInfoMediaType.video.rawValue : MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        details[MPMediaItemPropertyArtist] = player.info.artist
        details[MPMediaItemPropertyAlbumTitle] = player.info.album
        if let image = player.artwork ?? player.still {
            details[MPMediaItemPropertyArtwork] = Self.artwork(image)
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = details
        center.playbackState = player.isPlaying ? .playing : .paused
    }

    private nonisolated static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    func clear(_ player: Player) {
        guard self.player === player else { return }
        self.player = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
