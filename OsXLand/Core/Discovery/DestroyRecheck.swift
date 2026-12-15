import CoreGraphics
import Foundation

struct DestroyRecheck {
    static let maxAttempts = 3
    static let delay: TimeInterval = 0.35

    private(set) var pending: [pid_t: Int] = [:]

    mutating func noteDestroy(pid: pid_t) {
        pending[pid] = 0
    }

    mutating func resolve(goneIDs: Set<CGWindowID>,
                          ownersBefore: [CGWindowID: pid_t],
                          runningPIDs: Set<pid_t>) -> Bool {
        for (pid, attempts) in pending {
            let sawClose = goneIDs.contains { ownersBefore[$0] == pid }
            let tracked = ownersBefore.values.contains(pid)
            if sawClose || !runningPIDs.contains(pid) || !tracked {
                pending.removeValue(forKey: pid)
                continue
            }
            let next = attempts + 1
            if next >= Self.maxAttempts {
                pending.removeValue(forKey: pid)
            } else {
                pending[pid] = next
            }
        }
        return !pending.isEmpty
    }
}
