import Foundation

enum PollTrigger: String {
    case event
    case reconcile
    case create
    case focus
    case newWindow = "new-window"
    case followUp = "follow-up"
    case destroy
    case hold
    case axRetry = "ax-retry"
    case recheck
    case activation
    case launch
    case terminate
    case visibility
    case park
    case reveal
    case drag

    var looksForNewWindow: Bool {
        self == .create || self == .followUp || self == .newWindow
    }

    var isNewWindowWork: Bool { looksForNewWindow || self == .focus || self == .axRetry }
}

final class PollingScheduler {
    static let defaultReconcileInterval: TimeInterval = 10.0
    static let deferStep: TimeInterval = 0.3
    static let trailingSlack: TimeInterval = 0.02

    struct Fire: Equatable {
        let triggers: [PollTrigger]
        let waitedMS: Int
        let deferredMS: Int
        let deferredBy: String?
        var admitOnly = false

        var isReconcileOnly: Bool { triggers == [.reconcile] && !admitOnly }

        var summary: String {
            var line = triggers.map(\.rawValue).joined(separator: "+") + ", waited \(waitedMS)ms"
            if let deferredBy, deferredMS > 0 { line += ", deferred \(deferredMS)ms by \(deferredBy)" }
            if admitOnly { line += ", admit-only during the switch hold" }
            return line
        }
    }

    enum ScheduleOutcome: Equatable {
        case armed(dueMS: Int)
        case advanced(dueMS: Int)
        case coalesced(pendingDueMS: Int?)
        case trailing(dueMS: Int, pendingDueMS: Int?)
        case beforeStart

        var description: String {
            func due(_ ms: Int?) -> String { ms.map { "due in \($0)ms" } ?? "deferred" }
            switch self {
            case .armed(let ms): return "poll due in \(ms)ms"
            case .advanced(let ms): return "pending poll moved up, due in \(ms)ms"
            case .coalesced(let ms): return "rides the pending poll (\(due(ms)))"
            case .trailing(let ms, let pending):
                return "pending poll (\(due(pending))) kept, trailing poll due in \(ms)ms"
            case .beforeStart: return "held until startup"
            }
        }
    }

    private let periodicInterval: TimeInterval
    private var timer: Timer?
    private let listCheckInterval: TimeInterval
    private var listTimer: Timer?
    var onListCheck: (() -> Void)?
    private var isStarted = false
    private var pendingPoll = false
    private var pendingDelay: TimeInterval?
    private var pendingDeadline: DispatchTime?
    private var pendingTriggers: [PollTrigger] = []
    private var pendingRequestedAt: DispatchTime?
    private var deferredSince: DispatchTime?
    private var deferredBy: String?
    private var trailingDeadline: DispatchTime?
    private var trailingTriggers: [PollTrigger] = []
    private var scheduleGeneration: UInt64 = 0
    private let onPoll: () -> Void
    private var admitDue: DispatchTime?
    private var admitTriggers: [PollTrigger] = []
    private var admitRequestedAt: DispatchTime?
    private var admitGeneration: UInt64 = 0

    private(set) var currentFire: Fire?

    var isSuppressed: () -> Bool = { false }
    var suppressionReason: () -> String = { "suppression" }
    var suppressionEndsIn: () -> TimeInterval? = { nil }
    var admitsNewWindowsDuringHold: () -> Bool = { false }
    var onAdmitDuringHold: (() -> Void)?

    var now: () -> DispatchTime = { .now() }
    var arm: (TimeInterval, @escaping () -> Void) -> Void = { delay, block in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
    }

    init(periodicInterval: TimeInterval = PollingScheduler.defaultReconcileInterval,
         listCheckInterval: TimeInterval = UnseenWindowWatch.listInterval,
         onPoll: @escaping () -> Void) {
        self.periodicInterval = periodicInterval
        self.listCheckInterval = listCheckInterval
        self.onPoll = onPoll
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        timer = Timer.scheduledTimer(withTimeInterval: periodicInterval, repeats: true) { [weak self] _ in
            self?.reconcileTick()
        }
        if onListCheck != nil, listCheckInterval > 0 {
            let list = Timer(timeInterval: listCheckInterval, repeats: true) { [weak self] _ in
                self?.onListCheck?()
            }
            list.tolerance = listCheckInterval / 5
            RunLoop.main.add(list, forMode: .default)
            listTimer = list
        }
        if pendingPoll, let delay = pendingDelay {
            pendingRequestedAt = now()
            pendingDeadline = now() + delay
            armFire(after: delay, generation: scheduleGeneration)
        }
    }

    func reconcileTick() {
        guard !isSuppressed() else {
            schedule(after: 0, trigger: .reconcile)
            return
        }
        run(Fire(triggers: [.reconcile], waitedMS: 0, deferredMS: 0, deferredBy: nil))
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        listTimer?.invalidate()
        listTimer = nil
        isStarted = false
        clearPending()
        clearAdmit()
        scheduleGeneration &+= 1
        admitGeneration &+= 1
    }

    @discardableResult
    func schedule(after delay: TimeInterval = 0.2, trigger: PollTrigger = .event,
                  trailing: Bool = false) -> ScheduleOutcome {
        guard isStarted else {
            if pendingPoll {
                add(trigger, to: &pendingTriggers)
                guard let pending = pendingDelay, delay < pending else { return .beforeStart }
            } else {
                pendingTriggers = [trigger]
            }
            pendingPoll = true
            pendingDelay = delay
            scheduleGeneration &+= 1
            return .beforeStart
        }
        let at = now()
        let deadline = at + delay
        if trigger.isNewWindowWork { noteAdmitRequest(trigger, at: at, delay: delay) }
        if pendingPoll {
            let sooner = pendingDeadline.map { deadline < $0 } ?? false
            if !sooner {
                let pendingDue = pendingDeadline.flatMap { Self.ms(from: at, to: $0) }
                if trailing, pendingDeadline.map({ deadline > $0 + Self.slack }) ?? true {
                    if trailingDeadline.map({ deadline > $0 }) ?? true { trailingDeadline = deadline }
                    add(trigger, to: &trailingTriggers)
                    return .trailing(dueMS: Self.ms(delay), pendingDueMS: pendingDue)
                }
                add(trigger, to: &pendingTriggers)
                return .coalesced(pendingDueMS: pendingDue)
            }
            add(trigger, to: &pendingTriggers)
        } else {
            pendingTriggers = [trigger]
            pendingRequestedAt = at
        }
        let advanced = pendingPoll
        pendingPoll = true
        pendingDelay = delay
        pendingDeadline = deadline
        scheduleGeneration &+= 1
        armFire(after: delay, generation: scheduleGeneration)
        return advanced ? .advanced(dueMS: Self.ms(delay)) : .armed(dueMS: Self.ms(delay))
    }

    private func armFire(after delay: TimeInterval, generation: UInt64) {
        arm(delay) { [weak self] in
            guard let self = self,
                  self.pendingPoll,
                  self.scheduleGeneration == generation else { return }
            guard !self.isSuppressed() else {
                self.noteDeferral()
                let step = self.suppressionEndsIn()
                    .map { min(Self.deferStep, max(0.02, $0 + 0.01)) } ?? Self.deferStep
                self.armFire(after: step, generation: generation)
                return
            }
            self.firePending()
        }
    }

    private func noteAdmitRequest(_ trigger: PollTrigger, at: DispatchTime, delay: TimeInterval) {
        guard onAdmitDuringHold != nil else { return }
        add(trigger, to: &admitTriggers)
        if admitRequestedAt == nil { admitRequestedAt = at }
        let deadline = at + delay
        guard admitDue.map({ deadline < $0 }) ?? true else { return }
        admitDue = deadline
        admitGeneration &+= 1
        armAdmit(after: delay, generation: admitGeneration)
    }

    private func armAdmit(after delay: TimeInterval, generation: UInt64) {
        arm(delay) { [weak self] in
            guard let self, self.admitDue != nil, self.admitGeneration == generation else { return }
            guard self.pendingPoll else {
                self.clearAdmit()
                return
            }
            if self.isSuppressed(), self.admitsNewWindowsDuringHold() {
                self.runAdmit()
                return
            }
            let step = self.suppressionEndsIn()
                .map { min(Self.deferStep, max(0.02, $0 + 0.01)) } ?? Self.deferStep
            self.armAdmit(after: step, generation: generation)
        }
    }

    private func runAdmit() {
        let at = now()
        let fire = Fire(triggers: admitTriggers,
                        waitedMS: admitRequestedAt.flatMap { Self.ms(from: $0, to: at) } ?? 0,
                        deferredMS: 0, deferredBy: nil, admitOnly: true)
        clearAdmit()
        currentFire = fire
        onAdmitDuringHold?()
        currentFire = nil
    }

    private func clearAdmit() {
        admitDue = nil
        admitTriggers = []
        admitRequestedAt = nil
    }

    private func noteDeferral() {
        guard deferredSince == nil else { return }
        let reason = suppressionReason()
        deferredSince = now()
        deferredBy = reason
        let level: LogLevel = pendingTriggers.contains(where: \.looksForNewWindow) ? .notice : .debug
        let triggers = pendingTriggers.map(\.rawValue).joined(separator: "+")
        hyprLog(level, .discovery, "poll deferred: \(reason) (trigger \(triggers))")
    }

    private func firePending() {
        let at = now()
        var triggers = pendingTriggers
        var next: (deadline: DispatchTime, triggers: [PollTrigger])?
        if let trailing = trailingDeadline {
            if trailing > at + Self.slack {
                next = (trailing, trailingTriggers)
            } else {
                for t in trailingTriggers { add(t, to: &triggers) }
            }
        }
        let fire = Fire(triggers: triggers,
                        waitedMS: pendingRequestedAt.flatMap { Self.ms(from: $0, to: at) } ?? 0,
                        deferredMS: deferredSince.flatMap { Self.ms(from: $0, to: at) } ?? 0,
                        deferredBy: deferredBy)
        clearPending()
        run(fire)
        if let next {
            let delay = Double(Self.ms(from: now(), to: next.deadline) ?? 0) / 1000
            for (i, t) in next.triggers.enumerated() {
                schedule(after: delay, trigger: t, trailing: i == 0)
            }
        }
    }

    private func run(_ fire: Fire) {
        clearAdmit()
        currentFire = fire
        onPoll()
        currentFire = nil
    }

    private func clearPending() {
        pendingPoll = false
        pendingDelay = nil
        pendingDeadline = nil
        pendingTriggers = []
        pendingRequestedAt = nil
        deferredSince = nil
        deferredBy = nil
        trailingDeadline = nil
        trailingTriggers = []
    }

    private func add(_ trigger: PollTrigger, to list: inout [PollTrigger]) {
        if !list.contains(trigger) { list.append(trigger) }
    }

    private static let slack = DispatchTimeInterval.milliseconds(Int(trailingSlack * 1000))

    private static func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1000).rounded()) }

    private static func ms(from a: DispatchTime, to b: DispatchTime) -> Int? {
        guard b.uptimeNanoseconds >= a.uptimeNanoseconds else { return nil }
        return Int((b.uptimeNanoseconds - a.uptimeNanoseconds) / 1_000_000)
    }
}
