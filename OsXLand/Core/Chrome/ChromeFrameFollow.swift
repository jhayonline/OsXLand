import Foundation
import CoreGraphics

final class ChromeFrameFollow {
    static let settleDelay: TimeInterval = 0.12
    static let retryDelay: TimeInterval = 1.0 / 60
    static let maxRereads = 6

    private let isTracked: (CGWindowID) -> Bool
    private let follow: ([CGWindowID]) -> [CGWindowID]
    private let settle: () -> Void
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private var pending: [CGWindowID] = []
    private var followQueued = false
    private var settleGeneration = 0
    private var rereads: [CGWindowID: Int] = [:]
    private var rereadQueued = false

    init(isTracked: @escaping (CGWindowID) -> Bool,
         follow: @escaping ([CGWindowID]) -> [CGWindowID],
         settle: @escaping () -> Void,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, body in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
         }) {
        self.isTracked = isTracked
        self.follow = follow
        self.settle = settle
        self.schedule = schedule
    }

    func noteFrameChange(_ id: CGWindowID) {
        guard isTracked(id) else { return }
        rereads[id] = nil
        if !pending.contains(id) { pending.append(id) }
        if !followQueued {
            followQueued = true
            schedule(0) { [weak self] in self?.flush() }
        }
        settleGeneration += 1
        let generation = settleGeneration
        schedule(Self.settleDelay) { [weak self] in
            guard let self, self.settleGeneration == generation else { return }
            self.settle()
        }
    }

    private func flush() {
        followQueued = false
        let ids = pending
        pending = []
        guard !ids.isEmpty else { return }
        for id in follow(ids) { rereads[id] = 0 }
        queueReread()
    }

    private func reread() {
        rereadQueued = false
        let ids = rereads.keys.sorted().filter { !pending.contains($0) }
        guard !ids.isEmpty else { return }
        let notMoved = Set(follow(ids))
        for id in ids {
            let done = (rereads[id] ?? 0) + 1
            rereads[id] = notMoved.contains(id) && done < Self.maxRereads ? done : nil
        }
        queueReread()
    }

    private func queueReread() {
        guard !rereads.isEmpty, !rereadQueued else { return }
        rereadQueued = true
        schedule(Self.retryDelay) { [weak self] in self?.reread() }
    }
}
