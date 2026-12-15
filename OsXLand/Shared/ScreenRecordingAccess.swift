import AppKit
import CoreGraphics

final class ScreenRecordingAccess: ObservableObject {
    enum State: Equatable {
        case granted
        case notGranted
        case needsReopen
    }

    static let shared = ScreenRecordingAccess()

    static let freshCheckArgument = "--check-screen-recording"
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    static let pollInterval: TimeInterval = 2

    @Published private(set) var state: State?

    var inProcess: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var freshCheck: (@escaping (Bool) -> Void) -> Void = ScreenRecordingAccess.runFreshCheck
    var openSettingsPane: () -> Void = { NSWorkspace.shared.open(ScreenRecordingAccess.settingsURL) }
    var reopenApp: () -> Void = {}

    private var watchers = 0
    private var timer: Timer?
    private var checking = false

    init(state: State? = nil) {
        self.state = state
    }

    var isGrantedHere: Bool { Self.pretended().map { $0 == .granted } ?? inProcess() }

    static func pretended(_ defaults: UserDefaults = .standard) -> State? {
        #if OSXLAND_DEBUG_VARIANT
        switch defaults.string(forKey: "screenRecordingPretend") {
        case "granted": return .granted
        case "notGranted": return .notGranted
        case "needsReopen": return .needsReopen
        default: return nil
        }
        #else
        return nil
        #endif
    }

    func refresh() {
        if let pretend = Self.pretended() {
            set(pretend)
            return
        }
        if inProcess() {
            set(.granted)
            return
        }
        guard !checking else { return }
        checking = true
        freshCheck { [weak self] granted in
            guard let self else { return }
            self.checking = false
            self.set(self.inProcess() ? .granted : granted ? .needsReopen : .notGranted)
        }
    }

    func startWatching() {
        watchers += 1
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            guard let self, self.state != .granted else { return }
            self.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    func stopWatching() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func appBecameActive() { refresh() }

    func openSettings() { openSettingsPane() }

    func reopen() {
        hyprLog(.notice, .floating, "screen recording: reopening OsXLand to pick up the grant")
        reopenApp()
    }

    private func set(_ new: State) {
        guard new != state else { return }
        hyprLog(.notice, .floating, "screen recording state \(new)")
        state = new
    }

    static func answerFreshCheckIfAsked(arguments: [String] = CommandLine.arguments) {
        guard arguments.contains(freshCheckArgument) else { return }
        exit(CGPreflightScreenCaptureAccess() ? 0 : 1)
    }

    private static func runFreshCheck(_ done: @escaping (Bool) -> Void) {
        guard let path = Bundle.main.executablePath else { return done(false) }
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = [freshCheckArgument]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            var granted = false
            do {
                try process.run()
                process.waitUntilExit()
                granted = process.terminationReason == .exit && process.terminationStatus == 0
            } catch {
                hyprLog(.notice, .floating, "screen recording fresh check failed: \(error.localizedDescription)")
            }
            DispatchQueue.main.async { done(granted) }
        }
    }
}

extension ScreenRecordingAccess.State {
    var message: String {
        switch self {
        case .granted: return "Screen Recording is on, so a covered floating window shows a live picture."
        case .notGranted: return "Screen Recording is off, so a covered floating window shows its app icon and title instead."
        case .needsReopen: return "Screen Recording is on. Reopen OsXLand to start using it."
        }
    }
}
