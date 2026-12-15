import Cocoa

struct WindowChanges {
    let newWindows: [HyprWindow]

    let newOnDisabledMonitor: Set<CGWindowID>

    let returned: [HyprWindow]

    let goneIDs: Set<CGWindowID>

    let fullyForgottenIDs: Set<CGWindowID>

    let screenDrift: [(windowID: CGWindowID, fromWorkspace: Int, toWorkspace: Int)]

    let focusedWindowGone: Bool
    let requestsRecheck: Bool
    var heldForInterruption = false
    var returnedFromUserHide: Set<CGWindowID> = []
    var reopenedOntoHiddenWorkspace: Set<CGWindowID> = []
    var unfloated: Set<CGWindowID> = []
    var ruleFloated: Set<CGWindowID> = []
    var reopenedAfterClose: Set<CGWindowID> = []
    var tabSwitches: [TabSwitch] = []
    var focusedPopUpGone = false

    var needsRetile: Bool {
        !newWindows.isEmpty || !goneIDs.isEmpty || !returned.isEmpty || !screenDrift.isEmpty
            || !unfloated.isEmpty || !ruleFloated.isEmpty || tabSwitches.contains { !$0.keepsFrame }
    }
}

final class WindowDiscoveryService {
    private let stateCache: WindowStateCache
    private let accessibility: AccessibilityManager
    private let displayManager: DisplayManager
    private let workspaceManager: WorkspaceManager

    private let bundleIDForPID: (pid_t) -> String?
    private let isWindowSizeSettable: (HyprWindow) -> Bool?

    private var massGoneSkips = 0

    private var userHiddenIDs: Set<CGWindowID> = []

    private var minimizedOrAppHiddenIDs: Set<CGWindowID> = []

    private var reservationChecks: [CGWindowID: ReservationCheck] = [:]
    private var offSpaceSeen: [CGWindowID: OffSpaceStanding] = [:]
    static let maxReverifyAttempts = 5

    private var hiddenAt: [CGWindowID: Date] = [:]
    private var driftExemptions: [CGWindowID: Date] = [:]
    static let driftExemptionSpan: TimeInterval = 2

    func exemptFromDrift(_ windowID: CGWindowID) {
        driftExemptions[windowID] = now().addingTimeInterval(Self.driftExemptionSpan)
    }

    func endDriftExemption(_ windowID: CGWindowID) {
        driftExemptions.removeValue(forKey: windowID)
    }

    var driftExemptWindowIDs: Set<CGWindowID> { Set(driftExemptions.keys) }
    private static let flapWindowSec: TimeInterval = 5.0

    private var interruptions: [String: Date] = [:]
    private var interruptionHoldLogged = false
    static let interruptionCap: TimeInterval = 12 * 60 * 60
    var now: () -> Date = { Date() }

    private static let interruptionSpans: [String: (reason: String, begins: Bool)] = [
        "com.apple.screenIsLocked": ("locked", true),
        "com.apple.screenIsUnlocked": ("locked", false),
        NSWorkspace.screensDidSleepNotification.rawValue: ("screens asleep", true),
        NSWorkspace.screensDidWakeNotification.rawValue: ("screens asleep", false),
        NSWorkspace.sessionDidResignActiveNotification.rawValue: ("session inactive", true),
        NSWorkspace.sessionDidBecomeActiveNotification.rawValue: ("session inactive", false),
    ]

    private var quickLookPanelIDs: Set<CGWindowID> = []
    private var popUpIDs: Set<CGWindowID> = []

    init(stateCache: WindowStateCache,
         accessibility: AccessibilityManager,
         displayManager: DisplayManager,
         workspaceManager: WorkspaceManager,
         bundleIDForPID: @escaping (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
         isWindowSizeSettable: @escaping (HyprWindow) -> Bool? = { $0.isResizable },
         windowTitle: @escaping (HyprWindow) -> String? = { $0.title },
         hasCloseButton: @escaping (HyprWindow) -> Bool? = { $0.hasCloseButton }) {
        self.stateCache = stateCache
        self.accessibility = accessibility
        self.displayManager = displayManager
        self.workspaceManager = workspaceManager
        self.bundleIDForPID = bundleIDForPID
        self.isWindowSizeSettable = isWindowSizeSettable
        self.windowTitle = windowTitle
        self.hasCloseButton = hasCloseButton
    }

    private let windowTitle: (HyprWindow) -> String?
    private let hasCloseButton: (HyprWindow) -> Bool?

    private var heldUnreadableIDs: Set<CGWindowID> = []
    private var heldListedIDs: Set<CGWindowID> = []
    private var listedSince: [CGWindowID: Date] = [:]
    private var heldBehindFullScreenIDs: Set<CGWindowID> = []
    private var inFullScreenIDs: Set<CGWindowID> = []

    static let listedHoldSpan: TimeInterval = 5.0

    var heldWindowIDs: Set<CGWindowID> {
        heldUnreadableIDs.union(heldListedIDs).union(heldBehindFullScreenIDs).union(tabHolds.keys)
    }

    var secondsUntilAHoldEnds: TimeInterval? {
        let now = self.now()
        let ends = listedSince.values.map { $0.addingTimeInterval(Self.listedHoldSpan) }
            .filter { $0 > now }
            + tabHolds.values.map { $0.since.addingTimeInterval($0.reason.span) }
        return ends.min().map { max(0.1, $0.timeIntervalSince(now)) }
    }

    enum TabHoldReason: Equatable {
        case standIn(CGWindowID)
        case unsized(CGWindowID)
        case orderedOut

        var span: TimeInterval {
            switch self {
            case .standIn: return WindowDiscoveryService.listedHoldSpan
            case .unsized: return 1
            case .orderedOut: return 0.5
            }
        }
    }

    private var tabHolds: [CGWindowID: (reason: TabHoldReason, since: Date)] = [:]
    private var lastWalkFrames: [CGWindowID: CGRect] = [:]
    private var lastWalkElements: [CGWindowID: AXUIElement] = [:]

    var onScreenWindows: () -> [StackedWindow] = { WindowStacking.onScreen() ?? [] }
    var windowSpaces: (Set<CGWindowID>) -> SpaceAnswers = { _ in SpaceAnswers() }
    var windowsOnFullScreenSpaces: (Set<CGWindowID>) -> Set<CGWindowID> = { _ in [] }
    var isOrderedOutBesideAnother: (CGWindowID, pid_t) -> Bool = { id, pid in
        WindowStacking.isOrderedOut(id, besideAnotherOf: pid)
    }
    var elementAnswers: (CGWindowID, AXUIElement) -> Bool? = { _, element in
        var value: AnyObject?
        return WindowDiscoveryService.roleAnswer(
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value))
    }

    static func roleAnswer(_ error: AXError) -> Bool? {
        switch AXFault.classify(error, .read) {
        case .none: return true
        case .stale: return false
        default: return nil
        }
    }

    private func leaver(_ id: CGWindowID, runningPIDs: Set<pid_t>) -> TabSwitchPairing.Leaver? {
        guard let pid = stateCache.windowOwners[id], runningPIDs.contains(pid),
              !quickLookPanelIDs.contains(id),
              stateCache.cachedWindows[id]?.isQuickLookPanel != true,
              !popUpIDs.contains(id),
              stateCache.cachedWindows[id]?.isPopUpWindow != true else { return nil }
        let frames = [stateCache.tiledPositions[id], lastWalkFrames[id]].compactMap { $0 }
        return frames.isEmpty ? nil : TabSwitchPairing.Leaver(windowID: id, pid: pid, frames: frames)
    }

    private func arrivals(in snapshot: [HyprWindow]) -> [TabSwitchPairing.Arrival] {
        snapshot.filter { !stateCache.knownWindowIDs.contains($0.windowID) && !$0.isQuickLookPanel
            && !$0.isPopUpWindow }
            .map { TabSwitchPairing.Arrival(windowID: $0.windowID, pid: $0.ownerPID,
                                            frame: $0.cachedFrame ?? $0.frame) }
    }

    private func tabHolds(for leavers: [TabSwitchPairing.Leaver], arrivals: [TabSwitchPairing.Arrival],
                          currentIDs: Set<CGWindowID>,
                          state: (CGWindowID, pid_t) -> AccessibilityManager.HiddenWindowState?)
        -> (held: Set<CGWindowID>, deferred: Set<CGWindowID>, looks: Set<CGWindowID>) {
        let now = self.now()
        var held: Set<CGWindowID> = []
        var deferred: Set<CGWindowID> = []
        var looks: Set<CGWindowID> = []
        var kept: [CGWindowID: (reason: TabHoldReason, since: Date)] = [:]
        let stack = leavers.isEmpty ? [] : onScreenWindows().filter { $0.layer == 0 && $0.isVisible }
        for leaver in leavers.sorted(by: { $0.windowID < $1.windowID }) {
            let reason: TabHoldReason
            if let standIn = stack.first(where: {
                $0.ownerPID == leaver.pid && !stateCache.knownWindowIDs.contains($0.windowID)
                    && !currentIDs.contains($0.windowID) && TabSwitchPairing.stands($0.bounds, inPlaceOf: leaver)
            }) {
                reason = .standIn(standIn.windowID)
            } else if let unsized = arrivals.first(where: {
                $0.pid == leaver.pid && TabSwitchPairing.isUnsized($0.frame)
            }) {
                reason = .unsized(unsized.windowID)
            } else if state(leaver.windowID, leaver.pid) != .present,
                      isOrderedOutBesideAnother(leaver.windowID, leaver.pid) {
                if let element = lastWalkElements[leaver.windowID] ?? stateCache.cachedWindows[leaver.windowID]?.element,
                   elementAnswers(leaver.windowID, element) == false {
                    if tabHolds[leaver.windowID] == nil {
                        hyprLog(.notice, .discovery, "\(leaver.windowID) ordered out with its AX element gone"
                                + " — a close, not a tab switch")
                    }
                    continue
                }
                reason = .orderedOut
            } else {
                continue
            }
            let previous = tabHolds[leaver.windowID]
            let since = previous?.reason == reason ? previous!.since : now
            guard now.timeIntervalSince(since) < reason.span else {
                hyprLog(.notice, .discovery, "tab hold ran out: \(leaver.windowID) (\(reason)) — handled as a close")
                continue
            }
            kept[leaver.windowID] = (reason, since)
            held.insert(leaver.windowID)
            switch reason {
            case .standIn(let id): looks.insert(id)
            case .unsized(let id): deferred.insert(id); looks.insert(id)
            case .orderedOut: looks.insert(leaver.windowID)
            }
            if previous?.reason != reason {
                hyprLog(previous == nil ? .notice : .debug, .discovery,
                        "holding \(leaver.windowID) in place for a tab switch (\(reason))")
            }
        }
        for id in tabHolds.keys.sorted() where kept[id] == nil {
            hyprLog(.notice, .discovery, "tab hold ended: \(id)")
        }
        tabHolds = kept
        return (held, deferred, looks)
    }

    private func handOver(_ hiddenID: CGWindowID, to shown: HyprWindow) {
        let id = shown.windowID
        stateCache.hiddenWindowIDs.remove(id)
        stateCache.knownWindowIDs.insert(id)
        stateCache.windowOwners[id] = shown.ownerPID
        hiddenAt.removeValue(forKey: id)
        fixedSizeRechecks[id] = nil
        titleRuleRechecks[id] = nil
        stateCache.setFloating(stateCache.floatingWindowIDs.contains(hiddenID), window: shown)
        if let original = stateCache.originalFrames[hiddenID] { stateCache.originalFrames[id] = original }

        stateCache.knownWindowIDs.remove(hiddenID)
        stateCache.hiddenWindowIDs.insert(hiddenID)
        stateCache.reservedHiddenWindowIDs.remove(hiddenID)
        stateCache.tiledPositions.removeValue(forKey: hiddenID)
        stateCache.cachedWindows.removeValue(forKey: hiddenID)
        userHiddenIDs.remove(hiddenID)
        minimizedOrAppHiddenIDs.remove(hiddenID)
        reservationChecks[hiddenID] = nil
        hiddenAt.removeValue(forKey: hiddenID)
        hyprLog(.debug, .discovery, "native tab switch: \(hiddenID) → \(id) — the shown tab takes its place")
    }

    private var readinessRetries: [CGWindowID: (attempts: Int, due: Date)] = [:]
    static let readinessDelays: [TimeInterval] = [0.25, 0.5, 1, 2]

    private var fixedSizeRechecks: [CGWindowID: (attempts: Int, due: Date)] = [:]
    static let fixedSizeRecheckDelays: [TimeInterval] = [0.5, 1, 2]

    private var titleRuleRechecks: [CGWindowID: (attempts: Int, due: Date, title: String?, floating: Bool)] = [:]
    static let titleRuleRecheckDelays: [TimeInterval] = [0.5, 1, 2, 4]
    private var ruleBook = FloatingRuleBook.empty
    var hasManualChoice: (CGWindowID) -> Bool = { _ in false }

    var secondsUntilARetryIsDue: TimeInterval? {
        let now = self.now()
        let dues = readinessRetries.values.map(\.due) + fixedSizeRechecks.values.map(\.due)
            + titleRuleRechecks.values.map(\.due)
        let ours = dues.filter { $0 != .distantFuture }.min()
            .map { $0 > now ? max(0.05, $0.timeIntervalSince(now)) : Self.overdueRetry }
        return [ours, accessibility.secondsUntilABackoffEnds].compactMap { $0 }.min()
    }
    static let overdueRetry: TimeInterval = 0.5

    var windowsAwaitingALook: Set<CGWindowID> {
        Set(readinessRetries.filter { $0.value.due != .distantFuture }.keys)
    }

    private func noteNotReady(_ pending: Set<CGWindowID>) {
        let now = self.now()
        readinessRetries = readinessRetries.filter { pending.contains($0.key) }
        let delays = Self.readinessDelays
        for id in pending.sorted() {
            guard let entry = readinessRetries[id] else {
                readinessRetries[id] = (0, now.addingTimeInterval(delays[0]))
                continue
            }
            guard now >= entry.due else { continue }
            let next = entry.attempts + 1
            if next < delays.count {
                readinessRetries[id] = (next, now.addingTimeInterval(delays[next]))
            } else {
                readinessRetries[id] = (next, .distantFuture)
                hyprLog(.debug, .discovery, "window \(id) still not readable after \(next) quick look(s) — left to events and the reconcile")
            }
        }
    }

    private func noteHeld(unreadable: Set<CGWindowID>, listed: Set<CGWindowID>,
                          behindFullScreen: Set<CGWindowID>) {
        if behindFullScreen != heldBehindFullScreenIDs {
            let began = behindFullScreen.subtracting(heldBehindFullScreenIDs)
            let ended = heldBehindFullScreenIDs.subtracting(behindFullScreen)
            heldBehindFullScreenIDs = behindFullScreen
            if !began.isEmpty {
                hyprLog(.notice, .discovery, "holding \(began.count) window(s) behind a full-screen Space in"
                        + " place: \(began.sorted()) — on a desktop Space their display does not show;"
                        + " held until it does")
            }
            if !ended.isEmpty {
                hyprLog(.notice, .discovery, "full-screen hold ended: \(ended.sorted())")
            }
        }
        if unreadable != heldUnreadableIDs {
            let began = unreadable.subtracting(heldUnreadableIDs)
            let ended = heldUnreadableIDs.subtracting(unreadable)
            heldUnreadableIDs = unreadable
            if !began.isEmpty {
                hyprLog(.notice, .discovery, "holding \(began.count) unreadable window(s) in place: "
                        + "\(began.sorted()) — on screen, but their app did not answer AX")
            }
            if !ended.isEmpty {
                hyprLog(.notice, .discovery, "unreadable window(s) readable again: \(ended.sorted())")
            }
        }
        if listed != heldListedIDs {
            let began = listed.subtracting(heldListedIDs)
            let ended = heldListedIDs.subtracting(listed)
            heldListedIDs = listed
            if !began.isEmpty {
                hyprLog(.notice, .discovery, "holding \(began.count) window(s) off the screen in place: "
                        + "\(began.sorted()) — their app still lists them (another Space, full screen,"
                        + " or a stale snapshot); hidden if not back within"
                        + " \(Int(Self.listedHoldSpan))s")
            }
            if !ended.isEmpty {
                hyprLog(.notice, .discovery, "off-screen hold ended: \(ended.sorted())")
            }
        }
    }

    private func listedButOffScreen(_ candidates: Set<CGWindowID>, runningPIDs: Set<pid_t>,
                                    state: (CGWindowID, pid_t) -> AccessibilityManager.HiddenWindowState?,
                                    leavingFullScreen: Set<CGWindowID> = [])
        -> Set<CGWindowID> {
        let now = self.now()
        var held: Set<CGWindowID> = []
        for id in listedSince.keys where !candidates.contains(id) {
            listedSince.removeValue(forKey: id)
        }
        for id in candidates.sorted() {
            guard let pid = stateCache.windowOwners[id], runningPIDs.contains(pid),
                  !quickLookPanelIDs.contains(id),
                  stateCache.cachedWindows[id]?.isQuickLookPanel != true,
                  leavingFullScreen.contains(id) || state(id, pid) == .present else {
                listedSince.removeValue(forKey: id)
                continue
            }
            let since = listedSince[id] ?? now
            listedSince[id] = since
            if now.timeIntervalSince(since) < Self.listedHoldSpan {
                held.insert(id)
            }
        }
        return held
    }

    func noteSystemInterruption(_ name: String) {
        guard let span = Self.interruptionSpans[name] else { return }
        let wasActive = !interruptions.isEmpty
        if span.begins {
            guard interruptions[span.reason] == nil else { return }
            interruptions[span.reason] = now()
            if !wasActive {
                interruptionHoldLogged = false
                hyprLog(.notice, .discovery, "session interruption began (\(span.reason))"
                        + " — missing windows are not marked gone until it ends")
            }
            return
        }
        guard let since = interruptions.removeValue(forKey: span.reason) else { return }
        let seconds = Int(now().timeIntervalSince(since))
        if interruptions.isEmpty {
            hyprLog(.notice, .discovery, "session interruption ended (\(span.reason)) after \(seconds)s")
        } else {
            hyprLog(.notice, .discovery, "session interruption: \(span.reason) ended after \(seconds)s,"
                    + " still \(interruptions.keys.sorted().joined(separator: ", "))")
        }
    }

    func endSessionInterruption(evidence: String) {
        guard !interruptions.isEmpty else { return }
        hyprLog(.notice, .discovery, "session interruption ended by \(evidence)"
                + " (was \(interruptions.keys.sorted().joined(separator: ", ")))")
        interruptions.removeAll()
    }

    var isSessionInterrupted: Bool { sessionInterruptionActive() }

    private func sessionInterruptionActive() -> Bool {
        guard let start = interruptions.values.min() else { return false }
        let elapsed = now().timeIntervalSince(start)
        guard elapsed < Self.interruptionCap else {
            hyprLog(.notice, .discovery, "session interruption cap reached after \(Int(elapsed))s"
                    + " (\(interruptions.keys.sorted().joined(separator: ", "))) — missing windows count again")
            interruptions.removeAll()
            return false
        }
        return true
    }

    func computeChanges(snapshot: [HyprWindow],
                        runningPIDs: Set<pid_t>,
                        excludedBundleIDs: Set<String>,
                        floatingRules: [FloatingRule] = [],
                        focusedWindowID: CGWindowID,
                        unreadableWindowIDs: Set<CGWindowID> = []) -> WindowChanges {
        ruleBook = FloatingRuleBook(rules: floatingRules, excludedBundleIDs: excludedBundleIDs)
        let currentIDs = Set(snapshot.map { $0.windowID })

        let missing = stateCache.knownWindowIDs.subtracting(currentIDs)
        let unreadable = missing.intersection(unreadableWindowIDs)
        let spaceAsked = missing.subtracting(unreadable)
            .union(Set(reservationChecks.keys).subtracting(currentIDs))
        let spaces = spaceAsked.isEmpty ? SpaceAnswers() : windowSpaces(spaceAsked)
        offSpaceSeen = offSpaceSeen.filter { missing.contains($0.key) }
        for id in missing {
            if let standing = spaces.offSpace[id] {
                offSpaceSeen[id] = standing
            } else if spaces.answered.contains(id) {
                offSpaceSeen[id] = nil
            }
        }
        let offSpace = offSpaceSeen
        let behindFullScreen = Set(offSpace.filter { $0.value == .behindFullScreen }.keys)
            .intersection(missing)
        var states: [CGWindowID: AccessibilityManager.HiddenWindowState?] = [:]
        func hiddenState(_ id: CGWindowID, pid: pid_t) -> AccessibilityManager.HiddenWindowState? {
            if let asked = states[id] { return asked }
            var state = accessibility.hiddenWindowState(windowID: id, pid: pid)
            if state == .absent, offSpace[id] != nil { state = .present }
            states[id] = state
            return state
        }
        let arrivals = self.arrivals(in: snapshot)
        let leavers = missing.subtracting(unreadable).subtracting(offSpace.keys).sorted()
            .compactMap { id -> TabSwitchPairing.Leaver? in
            guard let leaver = leaver(id, runningPIDs: runningPIDs) else { return nil }
            let state = hiddenState(id, pid: leaver.pid)
            return state == .minimized || state == .appHidden ? nil : leaver
        }
        let byID = Dictionary(snapshot.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let pairs = TabSwitchPairing.pairs(leavers: leavers, arrivals: arrivals)
            .compactMap { hidden, shown -> TabSwitch? in
                guard let window = byID[shown], let leaver = leavers.first(where: { $0.windowID == hidden })
                else { return nil }
                return TabSwitch(hiddenID: hidden, shown: window, keepsFrame: TabSwitchPairing.keepsFrame(
                    window.cachedFrame ?? window.frame, of: leaver))
            }
            .sorted { $0.hiddenID < $1.hiddenID }
        let switched = Set(pairs.map(\.hiddenID))
        let onOwnFullScreenSpace = Set(offSpace.filter { $0.value == .onHiddenFullScreen }.keys)
            .intersection(missing)
        if !onOwnFullScreenSpace.isEmpty {
            hyprLog(.notice, .discovery, "on their own full-screen Space: \(onOwnFullScreenSpace.sorted())"
                    + " — hidden from the desktop now, not held")
        }
        let leavingFullScreen = missing.intersection(inFullScreenIDs).subtracting(onOwnFullScreenSpace)
        let listed = listedButOffScreen(missing.subtracting(unreadable).subtracting(switched)
                                            .subtracting(behindFullScreen).subtracting(onOwnFullScreenSpace),
                                        runningPIDs: runningPIDs, state: hiddenState,
                                        leavingFullScreen: leavingFullScreen)
        let leaving = listed.intersection(leavingFullScreen).subtracting(heldListedIDs)
        if !leaving.isEmpty {
            hyprLog(.notice, .discovery, "leaving native full screen: \(leaving.sorted()) — not listed by their app"
                    + " for a moment; held in place, not a close")
        }
        let tabs = tabHolds(for: leavers.filter { !switched.contains($0.windowID) && !listed.contains($0.windowID) },
                            arrivals: arrivals.filter { arrival in !pairs.contains { $0.shown.windowID == arrival.windowID } },
                            currentIDs: currentIDs, state: hiddenState)
        let held = unreadable.union(listed).union(tabs.held).union(behindFullScreen)
        noteHeld(unreadable: unreadable, listed: listed, behindFullScreen: behindFullScreen)
        noteNotReady(unreadableWindowIDs.subtracting(currentIDs)
            .union(accessibility.unboundWindowIDs.subtracting(currentIDs)
                .subtracting(stateCache.knownWindowIDs).subtracting(stateCache.hiddenWindowIDs))
            .union(tabs.looks))

        let apparentlyGone = missing.subtracting(held).subtracting(switched)
        if !apparentlyGone.isEmpty, sessionInterruptionActive() {
            let line = "session interruption: \(apparentlyGone.count)/\(stateCache.knownWindowIDs.count)"
                + " known windows missing — holding them, nothing marked gone"
            hyprLog(interruptionHoldLogged ? .debug : .notice, .discovery, line)
            interruptionHoldLogged = true
            return WindowChanges(newWindows: [], newOnDisabledMonitor: [], returned: [],
                                 goneIDs: [], fullyForgottenIDs: [], screenDrift: [],
                                 focusedWindowGone: false, requestsRecheck: false,
                                 heldForInterruption: true)
        }
        if apparentlyGone.count >= 3, apparentlyGone.count * 2 > stateCache.knownWindowIDs.count,
           massGoneSkips < 3 {
            massGoneSkips += 1
            hyprLog(.notice, .discovery, "mass-gone guard: \(apparentlyGone.count)/\(stateCache.knownWindowIDs.count) known windows missing from one snapshot — skipping cycle (\(massGoneSkips)/3)")
            return WindowChanges(newWindows: [], newOnDisabledMonitor: [], returned: [],
                                 goneIDs: [], fullyForgottenIDs: [], screenDrift: [],
                                 focusedWindowGone: false, requestsRecheck: true)
        }
        massGoneSkips = 0

        recheckReservations(currentIDs: currentIDs, unreadable: unreadableWindowIDs,
                            runningPIDs: runningPIDs, spaces: spaces)

        var newWindows: [HyprWindow] = []
        var newOnDisabled: Set<CGWindowID> = []
        var returned: [HyprWindow] = []
        var reopenedAfterClose: Set<CGWindowID> = []
        var reopenFloated: Set<CGWindowID> = []
        var reopenTiled: Set<CGWindowID> = []
        var goneIDs: Set<CGWindowID> = []
        var focusedPopUpGone = false
        var fullyForgotten: Set<CGWindowID> = []

        for tab in pairs { handOver(tab.hiddenID, to: tab.shown) }

        for w in snapshot where stateCache.hiddenWindowIDs.contains(w.windowID)
            && !tabs.deferred.contains(w.windowID) {
            stateCache.hiddenWindowIDs.remove(w.windowID)
            stateCache.knownWindowIDs.insert(w.windowID)
            stateCache.windowOwners[w.windowID] = w.ownerPID
            returned.append(w)
            if let t = hiddenAt.removeValue(forKey: w.windowID),
               Date().timeIntervalSince(t) < Self.flapWindowSec {
                let ms = Int(Date().timeIntervalSince(t) * 1000)
                hyprLog(.notice, .discovery, "FLAP: '\(w.title ?? "?")' (\(w.windowID)) returned \(ms)ms after vanishing — likely stale AX snapshot (busy app); each flap retiles the sibling full-screen and back")
            }
            let afterClose = !stateCache.reservedHiddenWindowIDs.contains(w.windowID)
            hyprLog(.notice, .discovery, "window returned: '\(w.title ?? "?")' (\(w.windowID))"
                    + (afterClose ? " — reopened after a close" : ""))
            if afterClose {
                reopenedAfterClose.insert(w.windowID)
                switch reapplyRules(toReopened: w) {
                case .float?: reopenFloated.insert(w.windowID)
                case .tile?: reopenTiled.insert(w.windowID)
                case nil: break
                }
            }
        }

        for w in snapshot where !stateCache.knownWindowIDs.contains(w.windowID)
            && !tabs.deferred.contains(w.windowID) {
            admitNew(w, newOnDisabled: &newOnDisabled)
            newWindows.append(w)
        }

        let unfloatedForSize = recheckFixedSize(snapshot)
        let titled = recheckTitleRules(snapshot)
        let unfloated = unfloatedForSize.union(titled.tiled).union(reopenTiled)

        let gone = apparentlyGone
        for id in gone {
            goneIDs.insert(id)
            let isQuickLookPanel = quickLookPanelIDs.contains(id)
                || stateCache.cachedWindows[id]?.isQuickLookPanel == true
            let isPopUp = popUpIDs.contains(id) || stateCache.cachedWindows[id]?.isPopUpWindow == true
            if isPopUp, id == focusedWindowID { focusedPopUpGone = true }
            stateCache.tiledPositions.removeValue(forKey: id)
            stateCache.cachedWindows.removeValue(forKey: id)

            if isQuickLookPanel {
                let bundle = stateCache.windowOwners[id].flatMap(bundleIDForPID) ?? "?"
                stateCache.forget(id)
                fullyForgotten.insert(id)
                hiddenAt.removeValue(forKey: id)
                hyprLog(.notice, .discovery, "quick look panel gone: \(id) (\(bundle)) — forgotten with its floating state, no ghost")
            } else if isPopUp {
                let bundle = stateCache.windowOwners[id].flatMap(bundleIDForPID) ?? "?"
                stateCache.forget(id)
                fullyForgotten.insert(id)
                hiddenAt.removeValue(forKey: id)
                hyprLog(.notice, .discovery, "pop-up gone: \(id) (\(bundle)) — forgotten with its floating state, no ghost")
            } else if let pid = stateCache.windowOwners[id], runningPIDs.contains(pid) {
                stateCache.knownWindowIDs.remove(id)
                stateCache.hiddenWindowIDs.insert(id)
                hiddenAt[id] = Date()
                let state = hiddenState(id, pid: pid)
                if state != .absent {
                    stateCache.reservedHiddenWindowIDs.insert(id)
                    if offSpace[id] != nil {
                        reservationChecks[id] = .offSpace
                    } else if state == nil {
                        reservationChecks[id] = .unverified(attempts: 0)
                    }
                }
                if state == nil || state == .minimized || state == .appHidden || offSpace[id] != nil {
                    userHiddenIDs.insert(id)
                }
                if state == .minimized || state == .appHidden {
                    minimizedOrAppHiddenIDs.insert(id)
                }
                let bundle = bundleIDForPID(pid) ?? "pid \(pid)"
                let onSpace = offSpace[id] != nil ? " — on another Space, reserved" : ""
                if workspaceManager.isWindowVisible(id) {
                    hyprLog(.notice, .discovery, "window hidden: \(id) (\(bundle))\(onSpace)")
                } else {
                    hyprLog(.notice, .discovery, "window hidden (inactive ws): \(id) (\(bundle))\(onSpace)")
                }
            } else {
                stateCache.forget(id)
                fullyForgotten.insert(id)
                hiddenAt.removeValue(forKey: id)
                hyprLog(.debug, .discovery, "window gone: \(id)")
            }
        }

        let swept = sweepStaleState(runningPIDs: runningPIDs)
        fullyForgotten.formUnion(swept)
        for id in fullyForgotten { driftExemptions.removeValue(forKey: id) }

        let reopened = Set(returned.map { $0.windowID }).subtracting(userHiddenIDs)
        let fromUserHide = Set(returned.map { $0.windowID }).intersection(minimizedOrAppHiddenIDs)
        userHiddenIDs.subtract(returned.map { $0.windowID })
        userHiddenIDs.formIntersection(stateCache.hiddenWindowIDs)
        minimizedOrAppHiddenIDs.subtract(returned.map { $0.windowID })
        minimizedOrAppHiddenIDs.formIntersection(stateCache.hiddenWindowIDs)
        stateCache.reservedHiddenWindowIDs.subtract(returned.map { $0.windowID })
        stateCache.reservedHiddenWindowIDs.formIntersection(stateCache.hiddenWindowIDs)
        reservationChecks = reservationChecks.filter { stateCache.reservedHiddenWindowIDs.contains($0.key) }
        let shownTabs = Set(pairs.map(\.shown.windowID))
        let (drift, reopenedOntoHidden) = detectScreenDrift(
            snapshot.filter { !shownTabs.contains($0.windowID) }, justReturned: reopened)

        quickLookPanelIDs = Set(snapshot.lazy.filter(\.isQuickLookPanel).map(\.windowID))
        popUpIDs = popUpIDs.intersection(stateCache.knownWindowIDs)
            .union(snapshot.lazy.filter(\.isPopUpWindow).map(\.windowID))
        let readKnown = currentIDs.intersection(stateCache.knownWindowIDs)
        inFullScreenIDs = (readKnown.isEmpty ? [] : windowsOnFullScreenSpaces(readKnown))
            .union(inFullScreenIDs.intersection(stateCache.knownWindowIDs).subtracting(currentIDs))
        lastWalkFrames = lastWalkFrames.filter { stateCache.knownWindowIDs.contains($0.key) }
        lastWalkElements = lastWalkElements.filter { stateCache.knownWindowIDs.contains($0.key) }
        for w in snapshot where stateCache.knownWindowIDs.contains(w.windowID) {
            if let frame = w.cachedFrame ?? w.frame { lastWalkFrames[w.windowID] = frame }
            lastWalkElements[w.windowID] = w.element
        }

        let focusedGone = goneIDs.contains(focusedWindowID) && !focusedPopUpGone
        if focusedPopUpGone {
            hyprLog(.notice, .focus, "focused pop-up \(focusedWindowID) gone — focus left to macOS")
        }

        var changes = WindowChanges(
            newWindows: newWindows,
            newOnDisabledMonitor: newOnDisabled,
            returned: returned,
            goneIDs: goneIDs,
            fullyForgottenIDs: fullyForgotten,
            screenDrift: drift,
            focusedWindowGone: focusedGone,
            requestsRecheck: false,
            returnedFromUserHide: fromUserHide,
            reopenedOntoHiddenWorkspace: reopenedOntoHidden,
            unfloated: unfloated
        )
        changes.ruleFloated = titled.floated.union(reopenFloated)
        changes.reopenedAfterClose = reopenedAfterClose
        changes.tabSwitches = pairs
        changes.focusedPopUpGone = focusedPopUpGone
        return changes
    }

    private func admitNew(_ w: HyprWindow, newOnDisabled: inout Set<CGWindowID>) {
        if let frame = w.frame {
            let onScreen = displayManager.screens.contains { screen in
                frame.isSubstantiallyVisible(on: displayManager.cgRect(for: screen))
            }
            if onScreen {
                stateCache.originalFrames[w.windowID] = frame
            }
        }
        stateCache.knownWindowIDs.insert(w.windowID)
        stateCache.windowOwners[w.windowID] = w.ownerPID

        let bundleID = bundleIDForPID(w.ownerPID) ?? w.bundleID
        let verdict = ruleBook.verdict(bundleID: bundleID, title: { self.windowTitle(w) })
        let sizeSettable = isWindowSizeSettable(w)
        stateCache.popupWindowIDs.remove(w.windowID)
        stateCache.filePanelWindowIDs.remove(w.windowID)
        let filePanel = !w.isQuickLookPanel && !w.isPopUpWindow && FloatingAdmissionPolicy.floatsAsFilePanel(
            rule: verdict, isFilePanel: { w.isFilePanel })
        if filePanel { stateCache.filePanelWindowIDs.insert(w.windowID) }
        if w.isPopUpWindow { popUpIDs.insert(w.windowID) }
        if let reason = FloatingAdmissionPolicy.reason(
            rule: verdict,
            isSizeSettable: sizeSettable,
            isQuickLookPanel: w.isQuickLookPanel,
            isFilePanel: filePanel,
            isPopUp: w.isPopUpWindow
        ) {
            stateCache.setFloating(true, window: w)
            let title = windowTitle(w)
            let popup = !w.isQuickLookPanel && !w.isPopUpWindow && FloatingAdmissionPolicy.isPopup(
                isSizeSettable: sizeSettable, title: title, hasCloseButton: { self.hasCloseButton(w) })
            if popup { stateCache.popupWindowIDs.insert(w.windowID) }
            if reason == .fixedSize {
                fixedSizeRechecks[w.windowID] = (0, now().addingTimeInterval(Self.fixedSizeRecheckDelays[0]))
                let declared = w.isSizeSettable == true ? " (declares one fixed size)" : ""
                hyprLog(.notice, .discovery, "auto-float \(reason.rawValue)\(declared): '\(title ?? "?")' (\(w.windowID))"
                        + " \(bundleIDForPID(w.ownerPID) ?? "pid \(w.ownerPID)") — re-checked"
                        + " \(Self.fixedSizeRecheckDelays.count) times over"
                        + " \(Self.fixedSizeRecheckDelays.reduce(0, +))s"
                        + (popup ? "; a pop-up, hover leaves it alone" : ""))
            } else if reason == .popUp, let popUp = w.popUp {
                hyprLog(.notice, .discovery, "auto-float pop-up: '\(title ?? "?")' (\(w.windowID))"
                        + " \(bundleID ?? "pid \(w.ownerPID)") subrole=\(popUp.subrole ?? "nil")"
                        + " modal=\(popUp.isModal) — floats where its app put it")
            } else if reason == .filePanel {
                hyprLog(.notice, .discovery, "auto-float open or save panel: '\(title ?? "?")' (\(w.windowID))"
                        + " \(bundleID ?? "pid \(w.ownerPID)")")
            } else if reason == .floatRule, let rule = verdict?.rule {
                hyprLog(.notice, .discovery, "auto-float float rule: \(w.windowID) \(rule.bundleID)"
                        + " \(rule.matchDescription)")
            } else {
                hyprLog(.debug, .discovery, "auto-float \(reason.rawValue): '\(title ?? "?")'")
            }
            if popup, reason != .fixedSize {
                hyprLog(.notice, .discovery, "auto-float \(reason.rawValue): \(w.windowID) is a pop-up,"
                        + " hover leaves it alone")
                fixedSizeRechecks[w.windowID] = (0, now().addingTimeInterval(Self.fixedSizeRecheckDelays[0]))
            }
        } else if case let .tile(rule)? = verdict, rule.match != nil {
            hyprLog(.notice, .discovery, "tile rule: \(w.windowID) \(rule.bundleID) \(rule.matchDescription)")
        }
        if verdict?.isWindowKind != true, !w.isQuickLookPanel, !w.isPopUpWindow,
           ruleBook.hasTitleRules(bundleID: bundleID) {
            titleRuleRechecks[w.windowID] = (0, now().addingTimeInterval(Self.titleRuleRecheckDelays[0]),
                                             windowTitle(w), stateCache.floatingWindowIDs.contains(w.windowID))
        }

        if let screen = displayManager.screen(for: w), workspaceManager.isMonitorDisabled(screen) {
            if !stateCache.floatingWindowIDs.contains(w.windowID) {
                stateCache.setFloating(true, window: w)
                hyprLog(.debug, .discovery, "auto-float on disabled monitor: '\(w.title ?? "?")'")
            }
            newOnDisabled.insert(w.windowID)
            fixedSizeRechecks[w.windowID] = nil
            titleRuleRechecks[w.windowID] = nil
            hyprLog(.debug, .discovery, "new window (disabled monitor): '\(w.title ?? "?")' (\(w.windowID))")
        } else {
            hyprLog(.debug, .discovery, "new window: '\(w.title ?? "?")' (\(w.windowID))")
        }
    }

    private func reapplyRules(toReopened w: HyprWindow) -> FloatingAdmissionPolicy.RuleStep? {
        let id = w.windowID
        guard !w.isQuickLookPanel, !w.isPopUpWindow,
              !(workspaceManager.workspaceFor(id).map(ScratchpadID.isScratchpad) ?? false),
              !(displayManager.screen(for: w).map(workspaceManager.isMonitorDisabled) ?? false)
        else { return nil }
        let bundleID = bundleIDForPID(w.ownerPID) ?? w.bundleID
        let verdict = ruleBook.verdict(bundleID: bundleID, title: { self.windowTitle(w) })
        let floating = stateCache.floatingWindowIDs.contains(id)
        var step: FloatingAdmissionPolicy.RuleStep?
        if let verdict, verdict.floats, !floating {
            stateCache.setFloating(true, window: w)
            step = .float
        } else if let verdict, !verdict.floats, floating {
            if FloatingAdmissionPolicy.reason(rule: verdict, isSizeSettable: isWindowSizeSettable(w)) == nil {
                stateCache.setFloating(false, window: w)
                step = .tile
            } else {
                fixedSizeRechecks[id] = (0, now().addingTimeInterval(Self.fixedSizeRecheckDelays[0]))
                hyprLog(.notice, .discovery, "reopen: \(id) a tile rule covers it but it is not resizable"
                        + " — stays floating, re-checked")
            }
        }
        if let step, let verdict {
            let rule = verdict.rule.map { "\($0.bundleID) \($0.matchDescription)" } ?? "Never tile"
            hyprLog(.notice, .discovery, "reopen: \(id) \(rule) — \(step == .float ? "floating" : "tiling") it")
        }
        if verdict?.isWindowKind != true, ruleBook.hasTitleRules(bundleID: bundleID) {
            titleRuleRechecks[id] = (0, now().addingTimeInterval(Self.titleRuleRecheckDelays[0]),
                                     windowTitle(w), stateCache.floatingWindowIDs.contains(id))
        }
        return step
    }

    func computeAdmissions(snapshot: [HyprWindow], excludedBundleIDs: Set<String>,
                           floatingRules: [FloatingRule] = [],
                           unreadableWindowIDs: Set<CGWindowID> = []) -> WindowChanges {
        ruleBook = FloatingRuleBook(rules: floatingRules, excludedBundleIDs: excludedBundleIDs)
        var newWindows: [HyprWindow] = []
        var newOnDisabled: Set<CGWindowID> = []
        if !sessionInterruptionActive() {
            let running = Set(snapshot.map(\.ownerPID))
            let leavers = stateCache.knownWindowIDs.subtracting(snapshot.map(\.windowID))
                .compactMap { leaver($0, runningPIDs: running) }
            for w in snapshot where Self.isBrandNew(
                w.windowID, known: stateCache.knownWindowIDs, hidden: stateCache.hiddenWindowIDs,
                unreadable: unreadableWindowIDs, assigned: workspaceManager.workspaceFor(w.windowID) != nil)
                && !leavers.contains(where: {
                    $0.pid == w.ownerPID && TabSwitchPairing.stands(w.cachedFrame ?? w.frame, inPlaceOf: $0)
                }) {
                admitNew(w, newOnDisabled: &newOnDisabled)
                if w.isQuickLookPanel { quickLookPanelIDs.insert(w.windowID) }
                newWindows.append(w)
            }
        }
        return WindowChanges(newWindows: newWindows, newOnDisabledMonitor: newOnDisabled, returned: [],
                             goneIDs: [], fullyForgottenIDs: [], screenDrift: [],
                             focusedWindowGone: false, requestsRecheck: false)
    }

    static func isBrandNew(_ id: CGWindowID, known: Set<CGWindowID>, hidden: Set<CGWindowID>,
                           unreadable: Set<CGWindowID>, assigned: Bool) -> Bool {
        !known.contains(id) && !hidden.contains(id) && !unreadable.contains(id) && !assigned
    }

    private func clearPopupMark(_ id: CGWindowID, because reason: String) {
        guard stateCache.popupWindowIDs.remove(id) != nil else { return }
        hyprLog(.notice, .discovery, "pop-up re-check: \(id) \(reason) — hover focuses it again")
    }

    private func recheckFixedSize(_ snapshot: [HyprWindow]) -> Set<CGWindowID> {
        guard !fixedSizeRechecks.isEmpty else { return [] }
        let now = self.now()
        let byID = Dictionary(snapshot.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var unfloated: Set<CGWindowID> = []
        for (id, entry) in fixedSizeRechecks.sorted(by: { $0.key < $1.key }) {
            guard let w = byID[id] else {
                if !stateCache.knownWindowIDs.contains(id) {
                    fixedSizeRechecks[id] = nil
                } else if now >= entry.due {
                    fixedSizeRechecks[id] = (entry.attempts,
                                             now.addingTimeInterval(Self.fixedSizeRecheckDelays[entry.attempts]))
                }
                continue
            }
            guard now >= entry.due else { continue }
            guard stateCache.floatingWindowIDs.contains(id),
                  let workspace = workspaceManager.workspaceFor(id),
                  !ScratchpadID.isScratchpad(workspace),
                  !(displayManager.screen(for: w).map(workspaceManager.isMonitorDisabled) ?? false) else {
                fixedSizeRechecks[id] = nil
                continue
            }
            if isWindowSizeSettable(w) == true {
                fixedSizeRechecks[id] = nil
                clearPopupMark(id, because: "is resizable now")
                if ruleBook.verdict(bundleID: bundleIDForPID(w.ownerPID) ?? w.bundleID,
                                    title: { self.windowTitle(w) })?
                    .floats == true {
                    hyprLog(.notice, .discovery, "auto-float re-check: \(id) is resizable now"
                            + " but a float rule covers it — stays floating")
                    continue
                }
                stateCache.setFloating(false, window: w)
                unfloated.insert(id)
                titleRuleRechecks[id]?.floating = false
                hyprLog(.notice, .discovery, "auto-float re-check: '\(w.title ?? "?")' (\(id)) is resizable now"
                        + " — handing it back to tiling")
                continue
            }
            if stateCache.popupWindowIDs.contains(id),
               !FloatingAdmissionPolicy.isPopup(isSizeSettable: false, title: windowTitle(w),
                                                hasCloseButton: { self.hasCloseButton(w) }) {
                clearPopupMark(id, because: "has a title or close button now")
            }
            let next = entry.attempts + 1
            if next < Self.fixedSizeRecheckDelays.count {
                fixedSizeRechecks[id] = (next, now.addingTimeInterval(Self.fixedSizeRecheckDelays[next]))
            } else {
                fixedSizeRechecks[id] = nil
                hyprLog(.debug, .discovery, "auto-float re-check: \(id) still not resizable — stays floating")
            }
        }
        return unfloated
    }

    private func recheckTitleRules(_ snapshot: [HyprWindow]) -> (floated: Set<CGWindowID>, tiled: Set<CGWindowID>) {
        guard !titleRuleRechecks.isEmpty else { return ([], []) }
        let now = self.now()
        let byID = Dictionary(snapshot.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var floated: Set<CGWindowID> = []
        var tiled: Set<CGWindowID> = []
        for (id, entry) in titleRuleRechecks.sorted(by: { $0.key < $1.key }) {
            guard let w = byID[id] else {
                if !stateCache.knownWindowIDs.contains(id) {
                    titleRuleRechecks[id] = nil
                } else if now >= entry.due {
                    titleRuleRechecks[id] = (entry.attempts,
                                             now.addingTimeInterval(Self.titleRuleRecheckDelays[entry.attempts]),
                                             entry.title, entry.floating)
                }
                continue
            }
            guard now >= entry.due else { continue }
            let floating = stateCache.floatingWindowIDs.contains(id)
            let workspace = workspaceManager.workspaceFor(id)
            guard floating == entry.floating, !hasManualChoice(id),
                  !(workspace.map(ScratchpadID.isScratchpad) ?? false),
                  !(displayManager.screen(for: w).map(workspaceManager.isMonitorDisabled) ?? false) else {
                titleRuleRechecks[id] = nil
                continue
            }
            let title = workspace == nil ? entry.title : windowTitle(w)
            if workspace != nil, title != entry.title {
                let verdict = ruleBook.verdict(bundleID: bundleIDForPID(w.ownerPID) ?? w.bundleID,
                                               title: { title })
                if let verdict, verdict.isWindowKind {
                    titleRuleRechecks[id] = nil
                    let description = verdict.rule?.matchDescription ?? ""
                    if verdict.floats, !floating {
                        stateCache.setFloating(true, window: w)
                        floated.insert(id)
                        hyprLog(.notice, .discovery, "title rule re-check: \(id) now matches \(description)"
                                + " — floating it")
                    } else if !verdict.floats, floating {
                        if isWindowSizeSettable(w) == false {
                            hyprLog(.notice, .discovery, "title rule re-check: \(id) matches \(description)"
                                    + " but is not resizable — stays floating")
                        } else {
                            stateCache.setFloating(false, window: w)
                            tiled.insert(id)
                            hyprLog(.notice, .discovery, "title rule re-check: \(id) now matches \(description)"
                                    + " — handing it to tiling")
                        }
                    }
                    continue
                }
            }
            let next = entry.attempts + 1
            if next < Self.titleRuleRecheckDelays.count {
                titleRuleRechecks[id] = (next, now.addingTimeInterval(Self.titleRuleRecheckDelays[next]),
                                         title, entry.floating)
            } else {
                titleRuleRechecks[id] = nil
            }
        }
        return (floated, tiled)
    }

    @discardableResult
    func forgetApp(_ pid: pid_t) -> Set<CGWindowID> {
        let ids = Set(stateCache.windowOwners.compactMap { $0.value == pid ? $0.key : nil })
        for id in ids { stateCache.forget(id) }
        return ids
    }

    private func recheckReservations(currentIDs: Set<CGWindowID>, unreadable: Set<CGWindowID>,
                                     runningPIDs: Set<pid_t>, spaces: SpaceAnswers) {
        for (id, check) in reservationChecks.sorted(by: { $0.key < $1.key }) {
            guard stateCache.hiddenWindowIDs.contains(id), stateCache.reservedHiddenWindowIDs.contains(id) else {
                reservationChecks[id] = nil
                continue
            }
            guard !currentIDs.contains(id), !unreadable.contains(id),
                  let pid = stateCache.windowOwners[id], runningPIDs.contains(pid) else { continue }
            let space: ReservationCheck.SpaceRead = spaces.offSpace[id] != nil ? .offSpace
                : spaces.answered.contains(id) ? .elsewhere : .noAnswer
            let ax: (() -> AccessibilityManager.HiddenWindowState?)? = accessibility.isBackingOff(pid: pid)
                ? nil : { self.accessibility.hiddenWindowState(windowID: id, pid: pid) }
            let step = ReservationCheck.step(check, space: space, ax: ax)
            switch step {
            case .keep(let next):
                reservationChecks[id] = next
            case .release:
                reservationChecks[id] = nil
                stateCache.reservedHiddenWindowIDs.remove(id)
                userHiddenIDs.remove(id)
                minimizedOrAppHiddenIDs.remove(id)
                if check == .offSpace {
                    hyprLog(.notice, .discovery, "hidden window \(id) is on no hidden Space and its app no longer"
                            + " lists it — verified closed, releasing its workspace reservation")
                } else {
                    hyprLog(.debug, .discovery, "hidden window \(id) verified closed — releasing its workspace reservation")
                }
            case .settled(let minimizedOrAppHidden):
                reservationChecks[id] = nil
                if minimizedOrAppHidden { minimizedOrAppHiddenIDs.insert(id) }
            }
        }
    }

    private func sweepStaleState(runningPIDs: Set<pid_t>) -> Set<CGWindowID> {
        var forgotten: Set<CGWindowID> = []

        for id in stateCache.hiddenWindowIDs {
            if let pid = stateCache.windowOwners[id], !runningPIDs.contains(pid) {
                stateCache.forget(id)
                forgotten.insert(id)
                hiddenAt.removeValue(forKey: id)
            }
        }
        let live = stateCache.knownWindowIDs.union(stateCache.hiddenWindowIDs)
        for (id, _) in workspaceManager.allWindowWorkspaces() where !live.contains(id) {
            stateCache.forget(id)
            forgotten.insert(id)
        }
        for id in stateCache.floatingWindowIDs where !live.contains(id) {
            stateCache.forget(id); forgotten.insert(id)
        }
        for (id, _) in stateCache.originalFrames where !live.contains(id) {
            stateCache.forget(id); forgotten.insert(id)
        }
        for (id, _) in stateCache.windowOwners where !live.contains(id) {
            stateCache.forget(id); forgotten.insert(id)
        }

        return forgotten
    }

    private func detectScreenDrift(_ allWindows: [HyprWindow],
                                   justReturned: Set<CGWindowID> = [])
        -> (drifts: [(windowID: CGWindowID, fromWorkspace: Int, toWorkspace: Int)],
            reopenedOntoHidden: Set<CGWindowID>) {
        let visibleWorkspaces = Set(workspaceManager.monitorWorkspace.values)
        let clock = now()
        driftExemptions = driftExemptions.filter { $0.value > clock }
        var drifts: [(CGWindowID, Int, Int)] = []
        var reopenedOntoHidden: Set<CGWindowID> = []
        for w in allWindows {
            guard let recordedWs = workspaceManager.workspaceFor(w.windowID) else { continue }
            guard !ScratchpadID.isScratchpad(recordedWs) else { continue }
            let reopenedOntoHiddenWs = justReturned.contains(w.windowID)
                && !visibleWorkspaces.contains(recordedWs)
            let floating = stateCache.floatingWindowIDs.contains(w.windowID)
            guard !floating || reopenedOntoHiddenWs else { continue }
            guard hasSubstantialOnScreenFrame(w),
                  let physicalScreen = majorityOverlapScreen(w) else { continue }
            guard !workspaceManager.isMonitorDisabled(physicalScreen) else { continue }
            let physicalWs = workspaceManager.workspaceForScreen(physicalScreen)
            if driftExemptions[w.windowID] != nil {
                guard physicalWs == recordedWs
                        || workspaceManager.homeScreenForWorkspace(recordedWs) == physicalScreen else { continue }
                driftExemptions.removeValue(forKey: w.windowID)
            }
            guard physicalWs != recordedWs else { continue }
            if !reopenedOntoHiddenWs {
                if let homeScreen = workspaceManager.homeScreenForWorkspace(recordedWs),
                   homeScreen == physicalScreen { continue }
                if !visibleWorkspaces.contains(recordedWs) { continue }
            }
            drifts.append((w.windowID, recordedWs, physicalWs))
            if reopenedOntoHiddenWs { reopenedOntoHidden.insert(w.windowID) }
            hyprLog(.notice, .discovery, "drift: '\(w.title ?? "?")' (\(w.windowID)) ws\(recordedWs) → ws\(physicalWs) (now on \(physicalScreen.localizedName))\(reopenedOntoHiddenWs ? " [reopened onto hidden ws\(floating ? ", floating" : "")]" : "")")
        }
        return (drifts, reopenedOntoHidden)
    }

    private func majorityOverlapScreen(_ w: HyprWindow) -> NSScreen? {
        guard let frame = w.frame else { return nil }
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in displayManager.screens {
            let overlap = frame.intersection(displayManager.cgRect(for: screen))
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (screen, area) }
        }
        return best?.screen
    }

    private func hasSubstantialOnScreenFrame(_ w: HyprWindow) -> Bool {
        guard let frame = w.frame else { return false }
        let frameArea = frame.width * frame.height
        guard frameArea > 0 else { return false }
        var visibleArea: CGFloat = 0
        for screen in displayManager.screens {
            let overlap = frame.intersection(displayManager.cgRect(for: screen))
            if !overlap.isNull { visibleArea += overlap.width * overlap.height }
        }
        return visibleArea / frameArea > 0.5
    }
}

enum ReservationCheck: Equatable {
    case unverified(attempts: Int)
    case offSpace

    enum SpaceRead: Equatable {
        case offSpace
        case elsewhere
        case noAnswer
    }

    enum Step: Equatable {
        case keep(ReservationCheck)
        case release
        case settled(minimizedOrAppHidden: Bool)
    }

    static func step(_ check: ReservationCheck, space: SpaceRead,
                     ax: (() -> AccessibilityManager.HiddenWindowState?)?) -> Step {
        if space == .offSpace { return .keep(.offSpace) }
        if check == .offSpace, space == .noAnswer { return .keep(.offSpace) }
        guard let ax else { return .keep(check) }
        switch ax() {
        case .absent?: return .release
        case .minimized?, .appHidden?: return .settled(minimizedOrAppHidden: true)
        case .present?: return .settled(minimizedOrAppHidden: false)
        case nil:
            guard case let .unverified(attempts) = check else { return .keep(.unverified(attempts: 0)) }
            return attempts + 1 >= WindowDiscoveryService.maxReverifyAttempts
                ? .settled(minimizedOrAppHidden: false) : .keep(.unverified(attempts: attempts + 1))
        }
    }
}
