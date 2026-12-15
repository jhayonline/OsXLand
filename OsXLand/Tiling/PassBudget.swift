import Foundation

struct PassBudget {
    static let total: TimeInterval = 2.0
    static let floor: TimeInterval = 0.25

    let started: TimeInterval

    func remaining(at now: TimeInterval) -> TimeInterval {
        Self.total - (now - started)
    }

    func forCandidate(at now: TimeInterval) -> TimeInterval {
        max(Self.floor, remaining(at: now))
    }

    func forLaterPass(at now: TimeInterval) -> TimeInterval? {
        let left = remaining(at: now)
        return left >= Self.floor ? left : nil
    }
}
