import Foundation

enum DisplaySettle {
    static let normalStabilityWindow: TimeInterval = 2.0
    static let wakeSettleWindow: TimeInterval = 5.0
    static let recentWakeSpan: TimeInterval = 20.0

    static func isSpuriousNotification(transitionPending: Bool,
                                       fingerprint: @autoclosure () -> String,
                                       lastSettledFingerprint: String) -> Bool {
        !transitionPending && fingerprint() == lastSettledFingerprint
    }

    static func savesDepartingLayout(transitionPending: Bool, settledKey: String) -> Bool {
        !transitionPending && !settledKey.isEmpty
    }

    static func isRecentWake(sinceInterruption seconds: TimeInterval) -> Bool {
        seconds < recentWakeSpan
    }

    static func stabilityWindow(recentWake: Bool) -> TimeInterval {
        recentWake ? wakeSettleWindow : normalStabilityWindow
    }

    static func resettlesAfterInterruption(transitionPending: Bool,
                                           sessionInterrupted: @autoclosure () -> Bool) -> Bool {
        transitionPending && !sessionInterrupted()
    }

    static func restoresAfterSettle(from departedKey: String, to settledKey: String) -> Bool {
        departedKey != settledKey
    }

    enum TimerDecision: Equatable {
        case superseded
        case deferredByInterruption
        case stillChanging
        case backAsItWas
        case reconcile(fingerprint: String)
    }

    static func timerDecision(generationAtSchedule: Int,
                              currentGeneration: Int,
                              sessionInterrupted: @autoclosure () -> Bool,
                              fingerprintAtSchedule: String,
                              lastSettledFingerprint: String,
                              currentFingerprint: () -> String) -> TimerDecision {
        guard generationAtSchedule == currentGeneration else { return .superseded }
        if sessionInterrupted() { return .deferredByInterruption }
        let fingerprint = currentFingerprint()
        if fingerprint != fingerprintAtSchedule { return .stillChanging }
        if fingerprint == lastSettledFingerprint { return .backAsItWas }
        return .reconcile(fingerprint: fingerprint)
    }
}
