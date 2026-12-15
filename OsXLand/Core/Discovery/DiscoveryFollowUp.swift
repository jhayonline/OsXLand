import ApplicationServices
import CoreGraphics
import Foundation

struct DiscoveryFollowUp {
    static let backoff: [TimeInterval] = [0.3, 0.6, 1.2]
    static let minimumLook: TimeInterval = 0.15
    static let minimumSide: CGFloat = 40

    struct Watch: Equatable {
        let pid: pid_t
        let reason: String
        let since: TimeInterval
        var retries = 0
        let blindRetry: Bool
    }

    enum Outcome: Equatable {
        case admitted(pid: pid_t, windowIDs: [CGWindowID], afterMS: Int, retries: Int, reason: String)
        case retry(pid: pid_t, after: TimeInterval, attempt: Int, unknown: [CGWindowID], reason: String)
        case gaveUp(pid: pid_t, retries: Int, unknown: [CGWindowID], afterMS: Int, reason: String)
        case settled(pid: pid_t, retries: Int, reason: String)
    }

    private(set) var watches: [pid_t: Watch] = [:]
    private(set) var seenByPoll: Set<CGWindowID> = []
    private(set) var asked: Set<CGWindowID> = []
    private(set) var givenUp: Set<CGWindowID> = []
    private(set) var firstSeen: [CGWindowID: TimeInterval] = [:]
    private(set) var lastEvent: [pid_t: (kind: String, at: TimeInterval)] = [:]
    private(set) var lastCreate: [pid_t: TimeInterval] = [:]

    static func unknownOnScreen(_ windows: [StackedWindow], known: Set<CGWindowID>,
                                hidden: Set<CGWindowID>, filtered: Set<CGWindowID> = [],
                                ownPID: pid_t) -> [pid_t: [CGWindowID]] {
        var result: [pid_t: [CGWindowID]] = [:]
        for w in windows where w.layer == 0 && w.alpha > 0.01 && w.ownerPID != ownPID {
            guard let b = w.bounds, b.width >= minimumSide, b.height >= minimumSide,
                  !known.contains(w.windowID), !hidden.contains(w.windowID),
                  !filtered.contains(w.windowID) else { continue }
            result[w.ownerPID, default: []].append(w.windowID)
        }
        return result
    }

    static func heldIDs(_ cache: WindowStateCache, filtered: Set<CGWindowID>) -> Set<CGWindowID> {
        cache.knownWindowIDs.union(cache.reservedHiddenWindowIDs).union(filtered)
    }

    static func unknownOnScreen(_ windows: [StackedWindow], cache: WindowStateCache,
                                filtered: Set<CGWindowID>, ownPID: pid_t) -> [pid_t: [CGWindowID]] {
        unknownOnScreen(windows, known: cache.knownWindowIDs, hidden: cache.reservedHiddenWindowIDs,
                        filtered: filtered, ownPID: ownPID)
    }

    mutating func noteEvent(_ kind: String, pid: pid_t, now: TimeInterval) {
        lastEvent[pid] = (kind, now)
        if kind == "windowCreated" { lastCreate[pid] = now }
    }

    mutating func watch(pid: pid_t, reason: String, blindRetry: Bool, now: TimeInterval) {
        guard watches[pid] == nil else { return }
        watches[pid] = Watch(pid: pid, reason: reason, since: now, blindRetry: blindRetry)
    }

    mutating func unpolled(_ ids: [CGWindowID], now: TimeInterval) -> [CGWindowID] {
        for id in ids where firstSeen[id] == nil { firstSeen[id] = now }
        let fresh = ids.filter { !seenByPoll.contains($0) && !asked.contains($0) }
        asked.formUnion(fresh)
        return fresh
    }

    mutating func ask(_ unknown: [pid_t: [CGWindowID]], reason: String,
                      now: TimeInterval) -> [(pid: pid_t, windowIDs: [CGWindowID])] {
        var result: [(pid: pid_t, windowIDs: [CGWindowID])] = []
        for (pid, ids) in unknown.sorted(by: { $0.key < $1.key }) {
            let fresh = unpolled(ids, now: now)
            guard !fresh.isEmpty else { continue }
            watch(pid: pid, reason: reason, blindRetry: false, now: now)
            result.append((pid, fresh.sorted()))
        }
        return result
    }

    func onScreenMS(_ id: CGWindowID, now: TimeInterval) -> Int? {
        firstSeen[id].map { Int(((now - $0) * 1000).rounded()) }
    }

    mutating func afterPoll(admitted: [pid_t: [CGWindowID]], unknown: [pid_t: [CGWindowID]],
                            lookedAt: Set<CGWindowID>? = nil, now: TimeInterval) -> [Outcome] {
        let onScreen = Set(unknown.values.joined())
        for id in onScreen where firstSeen[id] == nil { firstSeen[id] = now }
        firstSeen = firstSeen.filter { onScreen.contains($0.key) }
        seenByPoll = lookedAt.map(onScreen.intersection) ?? onScreen
        asked = []
        givenUp.formIntersection(onScreen)

        var outcomes: [Outcome] = []
        for pid in watches.keys.sorted() {
            guard var w = watches[pid] else { continue }
            let afterMS = Int(((now - w.since) * 1000).rounded())
            if let ids = admitted[pid], !ids.isEmpty {
                outcomes.append(.admitted(pid: pid, windowIDs: ids.sorted(), afterMS: afterMS,
                                          retries: w.retries, reason: w.reason))
                watches[pid] = nil
                continue
            }
            if now - w.since < Self.minimumLook { continue }
            let left = (unknown[pid] ?? []).filter { !givenUp.contains($0) }.sorted()
            let evidence = !left.isEmpty || (w.blindRetry && w.retries == 0)
            if w.retries < Self.backoff.count, evidence {
                outcomes.append(.retry(pid: pid, after: Self.backoff[w.retries], attempt: w.retries + 1,
                                       unknown: left, reason: w.reason))
                w.retries += 1
                watches[pid] = w
            } else if left.isEmpty {
                outcomes.append(.settled(pid: pid, retries: w.retries, reason: w.reason))
                watches[pid] = nil
            } else {
                outcomes.append(.gaveUp(pid: pid, retries: w.retries, unknown: left,
                                        afterMS: afterMS, reason: w.reason))
                givenUp.formUnion(left)
                watches[pid] = nil
            }
        }
        return outcomes
    }

    mutating func forget(pid: pid_t) {
        watches[pid] = nil
        lastEvent[pid] = nil
        lastCreate[pid] = nil
    }
}

struct UnseenWindowWatch {
    static let listInterval: TimeInterval = 0.5
    static let hoverRecheck: TimeInterval = 1
    static let notReadyLooks = 6

    enum Verdict: Equatable {
        case candidate
        case rejected
        case notReady
    }

    private(set) var settled: Set<CGWindowID> = []
    private(set) var knownOnScreen: Set<CGWindowID> = []
    private(set) var looks: [CGWindowID: Int] = [:]
    private var hoverLooked: [CGWindowID: TimeInterval] = [:]

    mutating func hoverShouldLook(_ id: CGWindowID, now: TimeInterval) -> Bool {
        hoverLooked = hoverLooked.filter { now - $0.value < Self.hoverRecheck }
        guard hoverLooked[id] == nil else { return false }
        hoverLooked[id] = now
        return true
    }

    mutating func listTick(listed: [CGWindowID], skip: Set<CGWindowID>,
                           describe: ([CGWindowID]) -> [StackedWindow],
                           isRegular: (pid_t) -> Bool, ownPID: pid_t) -> [pid_t: [CGWindowID]] {
        let present = Set(listed)
        settled.formIntersection(present)
        looks = looks.filter { present.contains($0.key) }
        let fresh = listed.filter { $0 != 0 && !skip.contains($0) && !settled.contains($0) }
        guard !fresh.isEmpty else { return [:] }
        let described = describe(fresh)
        settled.formUnion(Set(fresh).subtracting(described.map(\.windowID)))
        var result: [pid_t: [CGWindowID]] = [:]
        for window in described {
            let id = window.windowID
            switch Self.verdict(window, isRegular: isRegular, ownPID: ownPID) {
            case .candidate:
                settled.insert(id)
                looks[id] = nil
                result[window.ownerPID, default: []].append(id)
            case .rejected:
                settled.insert(id)
                looks[id] = nil
            case .notReady:
                let count = (looks[id] ?? 0) + 1
                if count >= Self.notReadyLooks {
                    settled.insert(id)
                    looks[id] = nil
                } else {
                    looks[id] = count
                }
            }
        }
        return result
    }

    mutating func departures(listed: [CGWindowID], known: Set<CGWindowID>) -> Set<CGWindowID> {
        let onScreen = Set(listed).intersection(known)
        let left = knownOnScreen.intersection(known).subtracting(onScreen)
        knownOnScreen = onScreen
        return left
    }

    static func verdict(_ window: StackedWindow, isRegular: (pid_t) -> Bool, ownPID: pid_t) -> Verdict {
        guard window.layer == 0, window.ownerPID != ownPID else { return .rejected }
        let side = DiscoveryFollowUp.minimumSide
        guard window.alpha > 0.01, let bounds = window.bounds,
              bounds.width >= side, bounds.height >= side else { return .notReady }
        let walkedAnyway = bounds.width >= WindowAdmissionFilter.minimumPopUpSide
            && bounds.height >= WindowAdmissionFilter.minimumPopUpSide
        guard walkedAnyway || isRegular(window.ownerPID) else { return .notReady }
        return .candidate
    }
}

struct CreatedWindow {
    let windowID: CGWindowID?
    let element: AXUIElement?
}

struct CreatedWalkGate {
    static let lookDelays: [TimeInterval] = [0.03, 0.17, DiscoveryFollowUp.backoff[0]]
    static var firstLook: TimeInterval { lookDelays[0] }
    static let blindLooks = 2

    struct Entry {
        let pid: pid_t
        let since: TimeInterval
        let due: TimeInterval
        var look = 1
        var created: [CreatedWindow] = []
    }

    enum Decision: Equatable {
        case walk(pid: pid_t, since: TimeInterval, blindRetry: Bool, reason: String)
        case lookAgain(after: TimeInterval)
        case letGo(pid: pid_t, windowIDs: [CGWindowID])
    }

    private(set) var entries: [Int: Entry] = [:]
    private var nextID = 0

    mutating func note(pid: pid_t, created: CreatedWindow, now: TimeInterval) -> (entry: Int, isNew: Bool) {
        if let (id, _) = entries.first(where: {
            $0.value.pid == pid && $0.value.look == 1 && $0.value.due > now
        }) {
            entries[id]?.created.append(created)
            return (id, false)
        }
        nextID += 1
        entries[nextID] = Entry(pid: pid, since: now, due: now + Self.firstLook, created: [created])
        return (nextID, true)
    }

    mutating func decide(entry id: Int, reason: String?) -> Decision? {
        guard var entry = entries[id] else { return nil }
        if let reason {
            entries[id] = nil
            return .walk(pid: entry.pid, since: entry.since, blindRetry: entry.look <= Self.blindLooks, reason: reason)
        }
        if entry.look < Self.lookDelays.count {
            let delay = Self.lookDelays[entry.look]
            entry.look += 1
            entries[id] = entry
            return .lookAgain(after: delay)
        }
        entries[id] = nil
        return .letGo(pid: entry.pid, windowIDs: entry.created.compactMap(\.windowID).sorted())
    }

    static func walkReason(created: [CreatedWindow], unknownOnScreen: [CGWindowID],
                           isKnown: (CGWindowID) -> Bool,
                           elementLive: (CreatedWindow) -> Bool) -> String? {
        if !unknownOnScreen.isEmpty { return "unknown on screen \(unknownOnScreen.sorted())" }
        for window in created {
            guard let id = window.windowID else { return "window id unread" }
            if isKnown(id), !elementLive(window) { return "AX element re-created for \(id)" }
        }
        return nil
    }

    static func unknownOnScreen(_ windows: [StackedWindow], pid: pid_t, known: Set<CGWindowID>,
                                filtered: Set<CGWindowID>) -> [CGWindowID] {
        windows.filter {
            $0.ownerPID == pid && WindowAdmissionFilter.walkedLayers.contains($0.layer)
                && !known.contains($0.windowID) && !filtered.contains($0.windowID)
        }.map(\.windowID).sorted()
    }

    mutating func reset() {
        entries = [:]
    }
}
