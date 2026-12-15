import AppKit
import Carbon

struct SuperMissWatch {
    static let grace: TimeInterval = 0.15
    static let lead: TimeInterval = 0.05
    static let logInterval: TimeInterval = 10

    struct Miss: Equatable {
        let pressAt: TimeInterval
        let startsEpisode: Bool
        let log: Bool
        let unlogged: Int
        let episodeMisses: Int
    }

    struct Recovery: Equatable {
        let misses: Int
        let duration: TimeInterval
    }

    private var lastSuperDown: TimeInterval?
    private var episodeStart: TimeInterval?
    private var episodeMisses = 0
    private var lastLogAt: TimeInterval?
    private var unlogged = 0
    private var noticeShown = false

    mutating func superDown(at time: TimeInterval) -> Recovery? {
        lastSuperDown = time
        guard let start = episodeStart else { return nil }
        let recovery = Recovery(misses: episodeMisses, duration: time - start)
        episodeStart = nil
        episodeMisses = 0
        noticeShown = false
        return recovery
    }

    mutating func check(pressAt: TimeInterval, now: TimeInterval) -> Miss? {
        if let down = lastSuperDown, down >= pressAt - Self.lead { return nil }
        let starts = episodeStart == nil
        if starts {
            episodeStart = pressAt
            episodeMisses = 0
        }
        episodeMisses += 1
        let due = lastLogAt.map { now - $0 >= Self.logInterval } ?? true
        let skipped = unlogged
        if due {
            lastLogAt = now
            unlogged = 0
        } else {
            unlogged += 1
        }
        return Miss(pressAt: pressAt, startsEpisode: starts, log: due,
                    unlogged: due ? skipped : unlogged, episodeMisses: episodeMisses)
    }

    mutating func claimNotice() -> Bool {
        guard !noticeShown else { return false }
        noticeShown = true
        return true
    }

    mutating func reset() {
        self = SuperMissWatch()
    }
}

struct SecureInputState: Equatable {
    let enabled: Bool
    let pid: pid_t?
    let appName: String?

    static func read() -> SecureInputState {
        let enabled = IsSecureEventInputEnabled()
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]]
        let pid = enabled ? holderPID(consoleUsers: users ?? [], uid: getuid()) : nil
        let name = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        return SecureInputState(enabled: enabled, pid: pid, appName: name)
    }

    static func holderPID(consoleUsers: [[String: Any]], uid: uid_t) -> pid_t? {
        for user in consoleUsers {
            guard (user["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == uid,
                  let raw = user["kCGSSessionSecureInputPID"] as? NSNumber, raw.int32Value > 0 else { continue }
            return raw.int32Value
        }
        return nil
    }

    var holderDescription: String {
        if let appName { return appName }
        if let pid { return "pid \(pid)" }
        return "another app"
    }
}

struct KeyTapInfo: Equatable {
    let pid: pid_t
    let name: String?
    let atHID: Bool
    let enabled: Bool

    var description: String {
        "\(name ?? "?")(\(pid)) \(atHID ? "hid" : "session")\(enabled ? "" : " off")"
    }

    static func readOthers() -> [KeyTapInfo] {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return [] }
        var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &list, &count) == .success else { return [] }
        let own = getpid()
        let keyDown = CGEventMask(1) << CGEventType.keyDown.rawValue
        return list.prefix(Int(count)).compactMap { tap in
            guard tap.tappingProcess != own,
                  tap.options == .defaultTap,
                  tap.eventsOfInterest & keyDown != 0,
                  tap.processBeingTapped == 0,
                  tap.tapPoint == .cghidEventTap || tap.tapPoint == .cgSessionEventTap else { return nil }
            let name = NSRunningApplication(processIdentifier: tap.tappingProcess)?.localizedName
            return KeyTapInfo(pid: tap.tappingProcess, name: name, atHID: tap.tapPoint == .cghidEventTap,
                              enabled: tap.enabled)
        }
    }
}

enum SuperRemapState: Equatable {
    case present
    case missing
    case unreadable

    static func read(_ raw: Any?) -> SuperRemapState {
        guard let list = KeyMappingMerge.parse(raw) else { return .unreadable }
        return list.contains(KeyMappingMerge.ours) ? .present : .missing
    }

    static func keyboardsWithout(_ keyboards: [HIDKeyboardMapping]) -> [String] {
        keyboards.filter { kb in
            guard kb.hasList else { return true }
            guard let list = kb.list else { return false }
            return !list.contains(KeyMappingMerge.ours)
        }.map(\.name)
    }
}

struct SuperMissReport {
    var miss: SuperMissWatch.Miss
    var secureInput: SecureInputState
    var tapEnabled: Bool?
    var lastKeyEventAgo: TimeInterval?
    var hidButtonDown: Bool
    var sessionButtonDown: Bool
    var osXLandButtonDown: Bool
    var menuTracking: Bool
    var lastSyntheticClickAgo: TimeInterval?
    var lastSyntheticClickTarget: String?
    var remap: SuperRemapState
    var keyboardsWithoutRemap: [String]
    var otherKeyTaps: [KeyTapInfo]
    var frontmost: String?

    var line: String {
        func ago(_ t: TimeInterval?) -> String { t.map { String(format: "%.2fs ago", $0) } ?? "never" }
        var parts: [String] = []
        let secure = secureInput.enabled
            ? "on holder=\(secureInput.appName ?? "?")(\(secureInput.pid.map(String.init) ?? "?"))"
            : "off"
        parts.append("secureInput=\(secure)")
        parts.append("tap=\(tapEnabled.map { $0 ? "enabled" : "DISABLED" } ?? "none")")
        parts.append("tapLastKey=\(ago(lastKeyEventAgo))")
        parts.append("mouse hid=\(hidButtonDown ? "down" : "up") session=\(sessionButtonDown ? "down" : "up") "
                     + "osxland=\(osXLandButtonDown ? "down" : "up") menuTracking=\(menuTracking)")
        parts.append("lastSyntheticClick=\(ago(lastSyntheticClickAgo))"
                     + (lastSyntheticClickTarget.map { " \($0)" } ?? ""))
        parts.append("remap=\(remap)")
        if !keyboardsWithoutRemap.isEmpty {
            parts.append("keyboardsWithoutRemap=[\(keyboardsWithoutRemap.joined(separator: ", "))]")
        }
        parts.append("keyTaps=[\(otherKeyTaps.map(\.description).joined(separator: "; "))]")
        parts.append("front=\(frontmost ?? "?")")
        let count = "miss \(miss.episodeMisses) of this run"
            + (miss.unlogged > 0 ? "; \(miss.unlogged) earlier miss(es) not logged" : "")
        return "super miss: Caps Lock went down with no super ↓ within \(Int(SuperMissWatch.grace * 1000)) ms "
            + "(\(count)) — " + parts.joined(separator: " ")
    }
}
