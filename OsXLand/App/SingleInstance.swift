import Foundation

enum SingleInstance {
    struct Owner: Equatable {
        let bundleID: String
        let pid: Int32
    }

    enum Claim: Equatable {
        case held(descriptor: Int32)
        case taken
        case unavailable
    }

    static let quitGrace: TimeInterval = 3
    static let pollInterval: TimeInterval = 0.1

    private static var heldDescriptor: Int32 = -1

    #if DEBUG
    static let isDebugBuild = true
    #else
    static let isDebugBuild = false
    #endif

    static func claimOrExit(arguments: [String] = CommandLine.arguments,
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard guards(arguments: arguments, environment: environment) else { return }
        let bundleID = Bundle.main.bundleIdentifier ?? RuntimeVariant.releaseBundleIdentifier
        let url = lockURL(directory: ConfigStore.configDir)
        switch claim(at: url) {
        case let .held(descriptor):
            heldDescriptor = descriptor
            writeOwner(Owner(bundleID: bundleID, pid: getpid()), to: descriptor)
        case .taken:
            hyprLog(.notice, .lifecycle, takenMessage(owner: readOwner(at: url), bundleID: bundleID))
            if LogConfig.persistentFileLog { DebugLogFile.shared.flush() }
            exit(0)
        case .unavailable:
            hyprLog(.notice, .lifecycle, "single-instance lock unavailable at \(url.path); running without it")
        }
    }

    static func guards(arguments: [String], environment: [String: String],
                       debugApp: Bool = RuntimeVariant.isDebugApp,
                       debugBuild: Bool = isDebugBuild) -> Bool {
        if environment.keys.contains(where: { $0.hasPrefix("XCTest") }) { return false }
        return !isOneShotDiagnostic(arguments, debugApp: debugApp, debugBuild: debugBuild)
    }

    static func isOneShotDiagnostic(_ arguments: [String], debugApp: Bool, debugBuild: Bool) -> Bool {
        var flags: Set<String> = []
        if debugApp {
            flags.formUnion(["--request-accessibility", "--check-accessibility", "--check-input-monitoring"])
        }
        if debugBuild {
            flags.formUnion(["--preview-overlays", "--probe-frame"])
        }
        return arguments.contains(where: flags.contains)
    }

    static func lockURL(directory: URL) -> URL {
        directory.appendingPathComponent("instance.lock")
    }

    static func writeOwner(_ owner: Owner, to descriptor: Int32) {
        guard ftruncate(descriptor, 0) == 0 else { return }
        let line = Array("\(owner.bundleID) \(owner.pid)\n".utf8)
        _ = pwrite(descriptor, line, line.count, 0)
    }

    static func readOwner(at url: URL) -> Owner? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, let pid = Int32(parts[1]) else { return nil }
        return Owner(bundleID: String(parts[0]), pid: pid)
    }

    static func takenMessage(owner: Owner?, bundleID: String) -> String {
        guard let owner else {
            return "another copy of OsXLand is running; this copy (\(bundleID)) is quitting"
        }
        return "OsXLand is already running (\(owner.bundleID), pid \(owner.pid)); "
            + "this copy (\(bundleID)) is quitting"
    }

    static func claim(at url: URL,
                      grace: TimeInterval = quitGrace,
                      interval: TimeInterval = pollInterval,
                      clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                      pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Claim {
        let deadline = clock() + grace
        while true {
            let attempt = tryClaim(at: url)
            guard attempt == .taken, interval > 0 else { return attempt }
            let left = deadline - clock()
            guard left > 0 else { return attempt }
            pause(min(interval, left))
        }
    }

    static func tryClaim(at url: URL) -> Claim {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return .unavailable }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return .held(descriptor: descriptor) }
        let taken = errno == EWOULDBLOCK
        close(descriptor)
        return taken ? .taken : .unavailable
    }

    static func release(_ claim: Claim) {
        if case let .held(descriptor) = claim { close(descriptor) }
    }
}
