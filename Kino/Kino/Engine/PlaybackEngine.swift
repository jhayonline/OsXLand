import AVFoundation
import os

final class PlaybackEngine: @unchecked Sendable {
    enum Event {
        case opened(MediaInfo)
        case ready(seek: Int, time: Double)
        case ambient(Ambient, time: Double)
        case ended
        case failed(String)
    }

    struct Options {
        var start = 0.0
        var isPlaying = true
        var effects = SoundEffects.normal
        var audio: Int?
        var subtitle: Int?
        var choosesTracks = true
    }

    private enum Command {
        case play(Bool)
        case effects(SoundEffects)
        case reflowed(Bool, from: Double, pass: Int)
        case step(Int)
        case audio(Int?)
        case subtitle(Int?)
        case subtitleFile(URL)
        case refresh
    }

    private struct PacketQueue {
        var packets: [UnsafeMutablePointer<AVPacket>] = []
        var head = 0
        var count: Int { packets.count - head }

        mutating func push(_ packet: UnsafeMutablePointer<AVPacket>) { packets.append(packet) }

        mutating func pop() -> UnsafeMutablePointer<AVPacket>? {
            guard head < packets.count else { return nil }
            defer {
                head += 1
                if head > 512 { packets.removeFirst(head); head = 0 }
            }
            return packets[head]
        }

        mutating func clear() {
            while let packet = pop() { PlaybackEngine.free(packet) }
            packets = []
            head = 0
        }
    }

    let layer = AVSampleBufferDisplayLayer()
    let subtitles = SubtitleRenderer()
    let url: URL

    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let audioOutput = AVSampleBufferAudioRenderer()
    private let videoOutput: AVSampleBufferVideoRenderer
    private let deliver: @MainActor (Event) -> Void
    private let log = Logger(subsystem: "com.jhayonline.Kino", category: "engine")

    private let condition = NSCondition()
    private var commands: [Command] = []
    private var pendingSeek: (time: Double, exact: Bool, serial: Int)?
    private var isStopped = false

    private var file: MediaFile!
    private var video: VideoDecoder?
    private var audio: AudioDecoder?
    private var subtitle: SubtitleDecoder?
    private var videoPackets = PacketQueue()
    private var audioPackets = PacketQueue()
    private var queuedBytes = 0
    private var videoFrames: [VideoFrame] = []
    private var audioBuffers: [AudioChunk] = []
    private var sentAudio: [AudioChunk] = []
    private let sound = SoundProcessor()
    private var reflow: (pass: Int, deadline: Date)?
    private var reflowPass = 0
    private var needsReflow = false
    private var heldFrame: VideoFrame?
    private var shownTimes: [Double] = []
    private var options: Options
    private var serial = 0
    private var clockStart = 0.0
    private var cut: Double?
    private var isPrerolling = true
    private var hasFirstFrame = false
    private var audioEnd = 0.0
    private var videoEnd = 0.0
    private var isDemuxed = false
    private var isVideoDrained = false
    private var isAudioDrained = false
    private var hasEnded = false
    private var decodedAny = false
    private var failures = 0
    private let ambient = AmbientSampler()
    private var nextAmbient = -Double.infinity
    private var observers: [NSObjectProtocol] = []

    init(url: URL, options: Options, deliver: @escaping @MainActor (Event) -> Void) {
        self.url = url
        self.options = options
        self.deliver = deliver
        videoOutput = layer.sampleBufferRenderer
        layer.videoGravity = .resize
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        audioOutput.audioTimePitchAlgorithm = options.effects.pitchAlgorithm
        sound.amount = options.effects.reverb
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "kino.engine"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 4 << 20
        thread.start()
    }

    func stop() {
        condition.withLock { isStopped = true; condition.signal() }
    }

    var time: Double { synchronizer.currentTime().seconds }

    var volume: Float {
        get { audioOutput.volume }
        set { audioOutput.volume = newValue }
    }

    var isMuted: Bool {
        get { audioOutput.isMuted }
        set { audioOutput.isMuted = newValue }
    }

    func seek(to time: Double, exact: Bool, serial: Int) {
        condition.withLock { pendingSeek = (time, exact, serial); condition.signal() }
    }

    func setPlaying(_ playing: Bool) { send(.play(playing)) }
    func setEffects(_ effects: SoundEffects) { send(.effects(effects)) }
    var pitchAlgorithm: AVAudioTimePitchAlgorithm { audioOutput.audioTimePitchAlgorithm }
    func step(_ frames: Int) { send(.step(frames)) }
    func selectAudio(_ track: Int?) { send(.audio(track)) }
    func selectSubtitle(_ track: Int?) { send(.subtitle(track)) }
    func loadSubtitles(_ url: URL) { send(.subtitleFile(url)) }

    private func send(_ command: Command) {
        condition.withLock { commands.append(command); condition.signal() }
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [deliver] in MainActor.assumeIsolated { deliver(event) } }
    }

    private static func free(_ packet: UnsafeMutablePointer<AVPacket>) {
        var freeing: UnsafeMutablePointer<AVPacket>? = packet
        av_packet_free(&freeing)
    }

    private func run() {
        do {
            try open()
        } catch {
            emit(.failed(error.localizedDescription))
            return
        }
        while true {
            let (stopped, work, seek) = condition.withLock {
                defer { commands = []; pendingSeek = nil }
                return (isStopped, commands, pendingSeek)
            }
            if stopped { break }
            let worked = autoreleasepool { () -> Bool in
                work.forEach(handle)
                if let seek { perform(seek: seek.time, exact: seek.exact, serial: seek.serial) }
                return pump()
            }
            if !worked {
                condition.withLock {
                    if commands.isEmpty, pendingSeek == nil, !isStopped { _ = condition.wait(until: Date(timeIntervalSinceNow: 0.015)) }
                }
            }
        }
        close()
    }

    private func open() throws {
        file = try MediaFile(url: url)
        let info = file.info
        if let index = file.videoStream { video = try VideoDecoder(file: file, stream: index) }
        let tracks = info.audioTracks
        if options.choosesTracks {
            options.audio = (tracks.first { $0.isDefault } ?? tracks.first)?.id
            options.subtitle = (info.subtitleTracks.first { $0.isDefault } ?? info.subtitleTracks.first { $0.isForced })?.id
        }
        if let index = options.audio { audio = try? AudioDecoder(file: file, stream: index) }
        guard video != nil || audio != nil else { throw MediaError("There is no video or sound in this file that Kino can play.") }

        subtitles.add(fonts: file.fonts)
        openSubtitle(options.subtitle)
        keepStreams()

        if video != nil { synchronizer.addRenderer(videoOutput) }
        if !tracks.isEmpty { synchronizer.addRenderer(audioOutput) }
        let names: [Notification.Name] = [.AVSampleBufferAudioRendererWasFlushedAutomatically, .AVSampleBufferAudioRendererOutputConfigurationDidChange]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: audioOutput, queue: nil) { [weak self] _ in self?.send(.refresh) }
        }
        emit(.opened(info))
        perform(seek: options.start, exact: true, serial: 0)
    }

    private func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        synchronizer.setRate(0, time: .zero)
        videoOutput.flush()
        audioOutput.flush()
        videoPackets.clear()
        audioPackets.clear()
        videoFrames = []
        audioBuffers = []
        subtitles.stop()
        video = nil
        audio = nil
        subtitle = nil
        file = nil
    }

    private func keepStreams() {
        file.keepOnly(Set([video?.stream, audio?.stream, subtitle?.stream].compactMap { $0 }))
    }

    private func openSubtitle(_ index: Int?) {
        subtitle = nil
        subtitles.stop()
        guard let index, let decoder = try? SubtitleDecoder(file: file, stream: index, videoSize: file.info.videoSize ?? .zero) else { return }
        subtitle = decoder
        if !decoder.isPicture { subtitles.start(styles: decoder.isStyled ? decoder.styles : nil) }
    }

    private func openSubtitleFile(_ url: URL) {
        subtitle = nil
        subtitles.stop()
        guard let source = try? MediaFile(url: url), let track = source.info.subtitleTracks.first,
              let decoder = try? SubtitleDecoder(file: source, stream: track.id, videoSize: file.info.videoSize ?? .zero) else { return }
        if !decoder.isPicture { subtitles.start(styles: decoder.isStyled ? decoder.styles : nil, external: true) }
        guard let packet = av_packet_alloc() else { return }
        while av_read_frame(source.context, packet) >= 0 {
            if Int(packet.pointee.stream_index) == track.id { decoder.decode(packet, into: subtitles) }
            av_packet_unref(packet)
        }
        Self.free(packet)
    }

    private func handle(_ command: Command) {
        switch command {
        case .play(let playing):
            options.isPlaying = playing
            if !isPrerolling { synchronizer.rate = playing ? options.effects.speed : 0 }
        case .effects(let effects):
            apply(effects)
        case .reflowed(let worked, let start, let pass):
            finishReflow(worked, from: start, pass: pass)
        case .step(let frames):
            step(by: frames)
        case .audio(let index):
            audio = index.flatMap { try? AudioDecoder(file: file, stream: $0) }
            keepStreams()
            perform(seek: time, exact: true, serial: serial)
        case .subtitle(let index):
            openSubtitle(index)
            keepStreams()
            perform(seek: time, exact: true, serial: serial)
        case .subtitleFile(let url):
            openSubtitleFile(url)
            keepStreams()
        case .refresh:
            perform(seek: time, exact: true, serial: serial)
        }
    }

    private func apply(_ effects: SoundEffects) {
        let old = options.effects
        options.effects = effects
        if effects.speed != old.speed, !isPrerolling, options.isPlaying { synchronizer.rate = effects.speed }
        if effects.pitchFollowsSpeed != old.pitchFollowsSpeed {
            audioOutput.audioTimePitchAlgorithm = effects.pitchAlgorithm
            perform(seek: isPrerolling ? clockStart : time, exact: true, serial: serial)
        } else if effects.reverb != old.reverb {
            startReflow()
        }
    }

    private func startReflow() {
        guard reflow == nil else { return needsReflow = true }
        needsReflow = false
        let from = time + 0.2 * Double(max(1, options.effects.speed))
        guard !isPrerolling, let next = sentAudio.first(where: { $0.start >= from }) else {
            sound.amount = options.effects.reverb
            return
        }
        reflowPass += 1
        let pass = reflowPass, start = next.start
        reflow = (pass, Date(timeIntervalSinceNow: 1))
        audioOutput.flush(fromSourceTime: CMTime(seconds: start, preferredTimescale: 1_000_000)) { [weak self] worked in
            self?.send(.reflowed(worked, from: start, pass: pass))
        }
    }

    private func finishReflow(_ worked: Bool, from start: Double, pass: Int) {
        guard reflow?.pass == pass else { return }
        reflow = nil
        sound.amount = options.effects.reverb
        guard worked, let index = sentAudio.firstIndex(where: { $0.start >= start - 0.0001 }) else {
            return perform(seek: time, exact: true, serial: serial)
        }
        sound.warm(with: sentAudio[..<index])
        audioBuffers.insert(contentsOf: sentAudio[index...], at: 0)
        sentAudio.removeSubrange(index...)
        audioEnd = start
        if needsReflow { startReflow() }
    }

    private func step(by frames: Int) {
        guard video != nil, !isPrerolling else { return }
        options.isPlaying = false
        synchronizer.rate = 0
        let now = time, frame = file.info.frameDuration
        if frames > 0, let next = shownTimes.first(where: { $0 > now + frame * 0.25 }) {
            synchronizer.setRate(0, time: CMTime(seconds: next + 0.0005, preferredTimescale: 1_000_000))
            emit(.ready(seek: serial, time: next))
        } else {
            let current = shownTimes.last { $0 <= now + 0.001 } ?? now
            perform(seek: max(0, current + (frames > 0 ? 1.2 : -0.8) * frame), exact: true, serial: serial)
        }
    }

    private func perform(seek target: Double, exact: Bool, serial: Int) {
        let limit = file.info.duration > 0 ? max(0, file.info.duration - 0.05) : .infinity
        let target = min(max(0, target.isFinite ? target : 0), limit)
        self.serial = serial
        synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 1_000_000))
        videoOutput.flush()
        audioOutput.flush()
        videoPackets.clear()
        audioPackets.clear()
        queuedBytes = 0
        videoFrames = []
        heldFrame = nil
        audioBuffers = []
        sentAudio = []
        reflow = nil
        needsReflow = false
        sound.amount = options.effects.reverb
        sound.reset()
        shownTimes = []
        file.seek(to: target)
        video?.flush()
        audio?.flush()
        subtitle?.flush()
        subtitles.flush()
        clockStart = target
        cut = exact || video == nil ? target : nil
        isPrerolling = true
        hasFirstFrame = false
        audioEnd = target
        videoEnd = target
        isDemuxed = false
        isVideoDrained = video == nil
        isAudioDrained = audio == nil
        hasEnded = false
        nextAmbient = -.infinity
    }

    private func pump() -> Bool {
        let now = isPrerolling ? clockStart : time
        var worked = false

        while let frame = videoFrames.first, frame.time < now + 0.6 * Double(max(1, options.effects.speed)), videoOutput.isReadyForMoreMediaData {
            videoFrames.removeFirst()
            show(frame)
            worked = true
        }
        if let reflow, reflow.deadline < Date() { perform(seek: time, exact: true, serial: serial) }
        while reflow == nil, let next = audioBuffers.first, audioEnd < now + 1.5 * Double(max(1, options.effects.speed)), audioOutput.isReadyForMoreMediaData {
            audioBuffers.removeFirst()
            if let buffer = sound.sampleBuffer(next) { audioOutput.enqueue(buffer) }
            audioEnd = next.end
            sentAudio.append(next)
            if sentAudio.count > 64, sentAudio[0].end < now - 2 { sentAudio.removeAll { $0.end < now - 2 } }
            worked = true
        }
        finishPreroll()

        if audioBuffers.count < 24, let audio {
            if let packet = audioPackets.pop() {
                queuedBytes -= Int(packet.pointee.size)
                audio.decode(packet, from: cut ?? (video == nil ? nil : clockStart)) { audioBuffers.append($0) }
                Self.free(packet)
                worked = true
            } else if isDemuxed, !isAudioDrained {
                audio.decode(nil, from: cut) { audioBuffers.append($0) }
                isAudioDrained = true
                worked = true
            }
        }
        if videoFrames.count < 4, let video {
            if let packet = videoPackets.pop() {
                queuedBytes -= Int(packet.pointee.size)
                decode(packet, with: video)
                Self.free(packet)
                worked = true
            } else if isDemuxed, !isVideoDrained {
                _ = video.decode(nil) { accept($0) }
                if videoFrames.isEmpty, !hasFirstFrame, let heldFrame { videoFrames.append(heldFrame) }
                heldFrame = nil
                isVideoDrained = true
                worked = true
            }
        }

        let hungry = (video != nil && videoPackets.count < 24) || (audio != nil && audioPackets.count < 24)
        if !isDemuxed, hungry, queuedBytes < 128 << 20 {
            read()
            worked = true
        }
        checkEnd(now)
        return worked
    }

    private func read() {
        guard let packet = av_packet_alloc() else { return }
        let result = av_read_frame(file.context, packet)
        guard result >= 0 else {
            Self.free(packet)
            if result != kino_error_again { isDemuxed = true }
            return
        }
        let index = Int(packet.pointee.stream_index)
        if index == video?.stream {
            queuedBytes += Int(packet.pointee.size)
            videoPackets.push(packet)
        } else if index == audio?.stream {
            queuedBytes += Int(packet.pointee.size)
            audioPackets.push(packet)
        } else {
            if index == subtitle?.stream { subtitle?.decode(packet, into: subtitles) }
            Self.free(packet)
        }
    }

    private func decode(_ packet: UnsafeMutablePointer<AVPacket>, with video: VideoDecoder) {
        if let cut, let start = video.time(packet.pointee.pts) { video.skipUnreferencedFrames(start < cut - 0.5) }
        let accepted = video.decode(packet) { accept($0) }
        if accepted { return }
        failures += 1
        guard video.isHardware, !decodedAny, failures > 2 else { return }
        log.notice("hardware decoding failed, using software")
        if let software = try? VideoDecoder(file: file, stream: video.stream, allowHardware: false) {
            self.video = software
            failures = 0
            perform(seek: cut ?? clockStart, exact: cut != nil, serial: serial)
        }
    }

    private func accept(_ frame: VideoFrame) {
        decodedAny = true
        guard let cut, !hasFirstFrame, videoFrames.isEmpty else { return videoFrames.append(frame) }
        if frame.time + file.info.frameDuration * 0.99 <= cut {
            heldFrame = frame
            return
        }
        if frame.time > cut + 0.001, let heldFrame { videoFrames.append(heldFrame) }
        heldFrame = nil
        videoFrames.append(frame)
    }

    private func show(_ frame: VideoFrame) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame.pixels, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: frame.time, preferredTimescale: 1_000_000),
                                        decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.pixels, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &buffer)
        guard let buffer else { return }
        if !hasFirstFrame {
            hasFirstFrame = true
            if cut == nil { clockStart = frame.time; audioEnd = max(audioEnd, frame.time) }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true) as? [NSMutableDictionary] {
                attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
            }
        }
        videoOutput.enqueue(buffer)
        videoEnd = frame.time + file.info.frameDuration
        shownTimes.append(frame.time)
        if shownTimes.count > 240 { shownTimes.removeFirst(120) }
        if frame.time >= nextAmbient {
            nextAmbient = frame.time + 0.2
            if let sample = ambient.sample(frame.pixels, rotation: file.info.rotation) { emit(.ambient(sample, time: frame.time)) }
        }
    }

    private func finishPreroll() {
        guard isPrerolling else { return }
        let videoIsReady = video == nil || hasFirstFrame || (isVideoDrained && videoFrames.isEmpty)
        let audioIsReady = audio == nil || audioEnd >= clockStart + 0.2 || (isAudioDrained && audioBuffers.isEmpty)
        guard videoIsReady, audioIsReady else { return }
        isPrerolling = false
        synchronizer.setRate(options.isPlaying ? options.effects.speed : 0, time: CMTime(seconds: clockStart, preferredTimescale: 1_000_000))
        emit(.ready(seek: serial, time: clockStart))
    }

    private func checkEnd(_ now: Double) {
        guard !hasEnded, !isPrerolling, isDemuxed, isVideoDrained, isAudioDrained, videoFrames.isEmpty, audioBuffers.isEmpty,
              now >= max(audioEnd, videoEnd) - 0.02 else { return }
        hasEnded = true
        synchronizer.rate = 0
        options.isPlaying = false
        emit(.ended)
    }
}
