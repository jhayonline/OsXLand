import Cocoa

enum UpdateNotice: Equatable {
    case available(version: String)
    case ready(version: String)

    var version: String {
        switch self {
        case .available(let version), .ready(let version): return version
        }
    }
}

final class UpdateState: ObservableObject {
    static let shared = UpdateState()
    @Published var notice: UpdateNotice?
}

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

enum UpdatePresentation {
    struct SidebarRow: Equatable {
        let title: String
        let detail: String?
        let icon: String
        let highlighted: Bool
        let enabled: Bool
    }

    static func versionLabel(version: String, build: String?) -> String {
        guard let build, !build.isEmpty, build != version,
              build != UpdateChannel.buildNumber(for: version).map(String.init) else { return "v\(version)" }
        return "v\(version) (\(build))"
    }

    static func sidebarRow(for notice: UpdateNotice?, canCheckForUpdates: Bool) -> SidebarRow {
        let enabled = canActivate(notice: notice, canCheckForUpdates: canCheckForUpdates)
        switch notice {
        case nil:
            return SidebarRow(title: "Check for Updates", detail: canCheckForUpdates ? nil : "Checking…",
                              icon: "arrow.down.circle", highlighted: false, enabled: enabled)
        case .available(let version):
            return SidebarRow(title: "Show Update", detail: "OsXLand \(version) is available",
                              icon: "arrow.down.circle.fill", highlighted: true, enabled: enabled)
        case .ready(let version):
            return SidebarRow(title: "Restart to Update", detail: "OsXLand \(version) is ready to install",
                              icon: "arrow.clockwise.circle.fill", highlighted: true, enabled: enabled)
        }
    }

    static func canActivate(notice: UpdateNotice?, canCheckForUpdates: Bool) -> Bool {
        if case .ready = notice { return true }
        return canCheckForUpdates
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

enum UpdateWindows {
    static let sparkleBundleID = "org.sparkle-project.Sparkle"

    static func isUpdateWindow(_ window: NSWindow,
                               bundleID: (AnyClass) -> String? = { Bundle(for: $0).bundleIdentifier }) -> Bool {
        let owners: [AnyObject?] = [window.windowController, window.delegate, window]
        return owners.contains { owner in
            owner.map { bundleID(type(of: $0)) == sparkleBundleID } ?? false
        }
    }

    static func float(_ window: NSWindow, bringForward: Bool) {
        if window.level.rawValue < Constants.interfaceWindowLevel.rawValue {
            window.level = Constants.interfaceWindowLevel
        }
        if bringForward && window.isVisible {
            window.orderFrontRegardless()
        }
    }

    @discardableResult
    static func floatAll(in windows: [NSWindow], bringForward: Bool,
                         bundleID: (AnyClass) -> String? = { Bundle(for: $0).bundleIdentifier }) -> Int {
        let ours = windows.filter { isUpdateWindow($0, bundleID: bundleID) }
        ours.forEach { float($0, bringForward: bringForward) }
        return ours.count
    }
}
