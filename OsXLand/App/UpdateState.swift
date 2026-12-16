import Cocoa

final class UpdateChannel: ObservableObject {
    static let shared = UpdateChannel()

    static let betaUpdatesKey = "OsXLandBetaUpdates"
    static let betaChannel = "beta"
    static let stableDownloadURL = URL(string: "https://github.com/jhayonline/OsXLand/releases/latest/download/OsXLand.dmg")!

    private let defaults: UserDefaults
    let runningVersion: String
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard,
         runningVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") {
        self.defaults = defaults
        self.runningVersion = runningVersion
    }

    var isBetaBuild: Bool { Self.isBeta(runningVersion) }

    var getsBetaUpdates: Bool {
        get { defaults.object(forKey: Self.betaUpdatesKey) as? Bool ?? isBetaBuild }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Self.betaUpdatesKey)
            hyprLog(.notice, .lifecycle, "update: beta updates \(newValue ? "on" : "off")")
            onChange?()
        }
    }

    var allowedChannels: Set<String> {
        getsBetaUpdates ? [Self.betaChannel] : []
    }

    func adoptBetaBuild() {
        guard isBetaBuild, defaults.object(forKey: Self.betaUpdatesKey) == nil else { return }
        defaults.set(true, forKey: Self.betaUpdatesKey)
    }

    func downloadStable(open: (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        getsBetaUpdates = false
        open(Self.stableDownloadURL)
    }

    static func isBeta(_ version: String) -> Bool {
        parse(version)?.beta != nil
    }

    static func baseVersion(_ version: String) -> String {
        guard let range = version.range(of: "-beta.") else { return version }
        return String(version[..<range.lowerBound])
    }

    static func buildNumber(for version: String) -> Int? {
        guard let v = parse(version) else { return nil }
        return v.major * 1_000_000 + v.minor * 10_000 + v.patch * 100 + (v.beta ?? 99)
    }

    private static func parse(_ version: String) -> (major: Int, minor: Int, patch: Int, beta: Int?)? {
        func number(_ text: Substring) -> Int? {
            guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(text), String(value) == text else { return nil }
            return value
        }
        let halves = version.components(separatedBy: "-beta.")
        guard halves.count <= 2 else { return nil }
        let parts = halves[0].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let major = number(parts[0]), let minor = number(parts[1]),
              let patch = number(parts[2]), minor < 100, patch < 100 else { return nil }
        guard halves.count == 2 else { return (major, minor, patch, nil) }
        guard let beta = number(Substring(halves[1])), (1...98).contains(beta) else { return nil }
        return (major, minor, patch, beta)
    }
}

struct IdleInstallConditions: Equatable {
    var idleSeconds: TimeInterval
    var screenLocked: Bool
    var displayAsleep: Bool
    var fullscreenInFront: Bool
}

enum IdleInstallPolicy {
    static let idleThreshold: TimeInterval = 5 * 60
    static let thresholdDefaultsKey = "updateIdleInstallSeconds"

    enum Wait: String, Equatable, CaseIterable {
        case inUse = "the Mac is in use"
        case locked = "the screen is locked"
        case displayAsleep = "the display is asleep"
        case fullscreen = "a fullscreen app is in front"
    }

    static func wait(_ conditions: IdleInstallConditions,
                     threshold: TimeInterval = idleThreshold) -> Wait? {
        if conditions.screenLocked { return .locked }
        if conditions.displayAsleep { return .displayAsleep }
        if conditions.fullscreenInFront { return .fullscreen }
        if conditions.idleSeconds < threshold { return .inUse }
        return nil
    }

    static func threshold(defaults: UserDefaults = .standard) -> TimeInterval {
        let override = defaults.double(forKey: thresholdDefaultsKey)
        return override > 0 ? override : idleThreshold
    }
}

extension IdleInstallConditions {
    static func current(fullscreenInFront: Bool) -> IdleInstallConditions {
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool ?? false)
            || !(session[kCGSessionOnConsoleKey as String] as? Bool ?? true)
        return IdleInstallConditions(
            idleSeconds: idle,
            screenLocked: locked,
            displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            fullscreenInFront: fullscreenInFront)
    }
}

enum UpdateMessages {
    static func ready(_ version: String) -> String {
        "OsXLand \(version) is ready. It installs when the Mac is idle, or now with osxlandctl update"
    }

    static func installing(_ version: String) -> String { "Installing OsXLand \(version); OsXLand restarts" }

    static func found(_ version: String) -> String {
        "Found OsXLand \(version); downloading and installing it, OsXLand restarts when it is done"
    }

    static func installed(_ version: String) -> String { "OsXLand updated to \(version)" }

    static func upToDate(_ version: String) -> String { "OsXLand \(version) is up to date" }

    static func informationOnly(_ version: String, _ url: URL?) -> String {
        "OsXLand \(version) is out but can't install itself" + (url.map { ": \($0.absoluteString)" } ?? "")
    }

    static let busy = "an update check or download is already running; try again shortly"
    static let debugBuild = "this is a Debug build, which does not update itself"
    static let managedElsewhere = "this copy is updated by Nix or a package manager, not by OsXLand"

    static func statusLine(beta: Bool, managedElsewhere: Bool, debugBuild: Bool, onSchedule: Bool = true) -> String {
        if debugBuild { return "off (Debug build)" }
        if managedElsewhere { return "from Nix or a package manager" }
        let channel = "\(beta ? "beta" : "stable") channel"
        return onSchedule ? "automatic, \(channel)" : "only with osxlandctl update (development build), \(channel)"
    }
}

enum UpdateLaunchMemory {
    static let lastRunVersionKey = "OsXLandLastRunVersion"

    static func updatedVersion(current: String, defaults: UserDefaults = .standard) -> String? {
        let last = defaults.string(forKey: lastRunVersionKey)
        defaults.set(current, forKey: lastRunVersionKey)
        guard let last, last != current else { return nil }
        if let now = UpdateChannel.buildNumber(for: current), let before = UpdateChannel.buildNumber(for: last) {
            return now > before ? current : nil
        }
        return current
    }
}
