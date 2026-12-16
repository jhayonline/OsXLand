import AppKit

struct ScreenRecordingDetector: Equatable {
    static let confirmSamples = 2
    static let ownCaptureGrace: TimeInterval = 2

    private(set) var since: Date?
    private var streak = 0
    private var streakStart: Date?
    private var ownCaptureSeenAt: Date?

    var isRecording: Bool { since != nil }

    @discardableResult
    mutating func sample(watcherPresent: Bool, ownCapture: Bool, at now: Date) -> Bool {
        if ownCapture { ownCaptureSeenAt = now }
        if let seen = ownCaptureSeenAt, now.timeIntervalSince(seen) < Self.ownCaptureGrace {
            streak = 0
            streakStart = nil
            return false
        }
        guard watcherPresent != isRecording else {
            streak = 0
            streakStart = nil
            return false
        }
        if streak == 0 { streakStart = now }
        streak += 1
        guard streak >= Self.confirmSamples else { return false }
        since = watcherPresent ? streakStart : nil
        streak = 0
        streakStart = nil
        return true
    }
}

enum RecordingClock {
    static func text(elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        let hours = seconds / 3600, minutes = seconds % 3600 / 60
        if hours > 0 { return "\(hours)h" + String(format: "%02d", minutes) }
        return "\(minutes):" + String(format: "%02d", seconds % 60)
    }
}

final class ScreenRecordingWatcher {
    static let interval: TimeInterval = 1

    var onChange: (Date?) -> Void = { _ in }
    var ownCapture: () -> Bool = { false }
    private(set) var detector = ScreenRecordingDetector()
    private var timer: Timer?

    private typealias WatcherPresent = @convention(c) () -> Bool

    private static let watcherPresent: WatcherPresent? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLSIsScreenWatcherPresent") else {
            hyprLog(.notice, .notch, "screen recording: SLSIsScreenWatcherPresent missing, the notch won't show recordings")
            return nil
        }
        return unsafeBitCast(symbol, to: WatcherPresent.self)
    }()

    var since: Date? { detector.since }

    func start() {
        guard timer == nil, Self.watcherPresent != nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        guard detector.isRecording else { return }
        detector = ScreenRecordingDetector()
        onChange(nil)
    }

    private func poll() {
        guard let watcherPresent = Self.watcherPresent else { return }
        guard detector.sample(watcherPresent: watcherPresent(), ownCapture: ownCapture(), at: Date()) else { return }
        hyprLog(.notice, .notch, detector.isRecording ? "screen recording started" : "screen recording ended")
        onChange(detector.since)
    }
}
