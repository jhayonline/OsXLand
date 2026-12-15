import Foundation

final class SwitchCoalescer {
    private enum Kind: Equatable { case switchTo, cycleNext, cyclePrevious }

    private let lock = NSLock()
    private var seq: UInt64 = 0
    private var run: UInt64 = 0
    private var lastKind: Kind?
    private var queued: [(seq: UInt64, run: UInt64, value: Int, merged: Int)] = []

    private static func kind(_ action: Action) -> (Kind, Int)? {
        switch action {
        case .switchWorkspace(let n): return (.switchTo, n)
        case .cycleWorkspace(1): return (.cycleNext, 1)
        case .cycleWorkspace(-1): return (.cyclePrevious, -1)
        default: return nil
        }
    }

    func enqueue(_ action: Action) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        seq += 1
        let k = Self.kind(action)
        if k == nil || k?.0 != lastKind { run += 1 }
        lastKind = k?.0
        if let k { queued.append((seq, run, k.1, 1)) }
        return seq
    }

    func admit(_ action: Action, token: UInt64,
               sameMonitor: (Int, Int) -> Bool) -> (action: Action, merged: Int)? {
        lock.lock()
        guard let i = queued.firstIndex(where: { $0.seq == token }) else {
            lock.unlock()
            return (action, 1)
        }
        let mine = queued.remove(at: i)
        if case .cycleWorkspace = action {
            defer { lock.unlock() }
            if let j = queued[i...].firstIndex(where: { $0.run == mine.run }) {
                queued[j].value += mine.value
                queued[j].merged += mine.merged
                return nil
            }
            return (.cycleWorkspace(mine.value), mine.merged)
        }
        let later = queued[i...].filter { $0.run == mine.run }.map(\.value)
        lock.unlock()
        return later.contains { sameMonitor($0, mine.value) } ? nil : (action, 1)
    }
}
