import Foundation

enum SuppressionKey: String {
    case activationSwitch = "activation-switch"
    case mouseFocus = "mouse-focus"
    case workspaceTransition = "workspace-transition"
}

enum SuppressionSource {
    case workspaceSwitch
    case other
}

enum SuppressionDelay {
    static let activationSwitch: TimeInterval = 0.5
    static let commandActivation: TimeInterval = 2.0
    static let mouseFocus: TimeInterval = 0.15
    static let transition: TimeInterval = 1.5
    static let displaySettle: TimeInterval = 3.0
    static let systemInterruption: TimeInterval = 4.0
}

final class SuppressionRegistry {
    private var until: [SuppressionKey: Date] = [:]
    private var otherUntil: [SuppressionKey: Date] = [:]

    func suppress(_ key: SuppressionKey, for duration: TimeInterval, reason: String? = nil,
                  source: SuppressionSource = .other) {
        let newExpiry = Date().addingTimeInterval(duration)
        if source == .other, otherUntil[key].map({ $0 < newExpiry }) ?? true {
            otherUntil[key] = newExpiry
        }
        if let existing = until[key], existing > newExpiry {
            return
        }
        until[key] = newExpiry
        if let reason = reason {
            hyprLog(.notice, .state, "suppress \(key.rawValue) for \(duration)s — \(reason)")
        } else {
            hyprLog(.debug, .state, "suppress \(key.rawValue) for \(duration)s")
        }
    }

    func isSuppressed(_ key: SuppressionKey) -> Bool {
        guard let expiry = until[key] else { return false }
        if Date() >= expiry {
            until.removeValue(forKey: key)
            return false
        }
        return true
    }

    func isHeldOnlyByWorkspaceSwitch(_ key: SuppressionKey) -> Bool {
        guard isSuppressed(key) else { return false }
        guard let other = otherUntil[key] else { return true }
        if Date() >= other {
            otherUntil.removeValue(forKey: key)
            return true
        }
        return false
    }

    func remaining(_ key: SuppressionKey) -> TimeInterval? {
        guard isSuppressed(key), let expiry = until[key] else { return nil }
        return expiry.timeIntervalSinceNow
    }

    func clear(_ key: SuppressionKey) {
        until.removeValue(forKey: key)
        otherUntil.removeValue(forKey: key)
    }

    func clearAll() {
        until.removeAll()
        otherUntil.removeAll()
        expectedActivations.removeAll()
    }

    private var expectedActivations: [pid_t: Date] = [:]
    var frontmostPID: () -> pid_t? = { nil }

    func expectActivation(of pid: pid_t, ttl: TimeInterval = 5) {
        guard pid != frontmostPID() else { return }
        expectedActivations[pid] = Date().addingTimeInterval(ttl)
    }

    func consumeExpectedActivation(of pid: pid_t) -> Bool {
        guard let expiry = expectedActivations.removeValue(forKey: pid) else { return false }
        return Date() < expiry
    }
}
