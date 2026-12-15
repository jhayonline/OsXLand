import Cocoa

struct AdmissionPass {
    let engine: TilingEngine
    let revalidation: MinimaRevalidation
    let recovery: AdmissionRecovery

    @discardableResult
    func run(_ windows: [HyprWindow], onWorkspace workspace: Int,
             screen: NSScreen) -> TilingEngine.AdmissionResult {
        let incoming = revalidation.incomingIDs(forWorkspace: workspace, screen: screen)
            .intersection(windows.map(\.windowID))
        let result = incoming.isEmpty
            ? engine.tileWindows(windows, onWorkspace: workspace, screen: screen)
            : engine.revalidateAdmission(windows, incoming: incoming,
                                         onWorkspace: workspace, screen: screen)
        revalidation.noteReveal(incoming, accepted: result.publishedIDs)
        recovery.note(result)
        return result
    }
}

final class AdmissionRecovery {
    enum Phase: Equatable {
        case awaitingRetry
        case awaitingEvidence
        case held
    }

    enum Outcome: String {
        case floatInPlace
        case routeToFittingWorkspace
    }

    var outcome: Outcome = .floatInPlace

    var timeoutRetryDelays: [TimeInterval] = [0.5, 1.0]

    var narrowingRounds = 3

    var vacatedRetryDelays: [TimeInterval] = [0.25, 0.5, 1.0]
    var vacatedSuspensionWaits = 8

    struct AttemptResult {
        var placed: Set<CGWindowID> = []
        var failure: FrameSizingFailure?
        var admission: TilingEngine.AdmissionResult? = nil
    }

    private struct Record {
        let workspace: Int
        let screen: NSScreen
        let sinceGeneration: UInt64
        let firstFailure: FrameSizingFailure?
        var phase: Phase
        var attempted = false
        var timeouts = 0
        var fitDrop = false
        var fitRefused = false
    }

    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
    }
    var retryDelay: TimeInterval = 0.25

    var workspaceFor: (CGWindowID) -> Int? = { _ in nil }
    var homeScreenForWorkspace: (Int) -> NSScreen? = { _ in nil }
    var isWorkspaceVisible: (Int) -> Bool = { _ in false }
    var isFloating: (CGWindowID) -> Bool = { _ in false }
    var liveWindow: (CGWindowID) -> HyprWindow? = { _ in nil }
    var isReadable: (HyprWindow) -> Bool = { $0.frame != nil }
    var isDisplayTransitionPending: () -> Bool = { false }
    var isSessionInterrupted: () -> Bool = { false }

    var attempt: (_ workspace: Int, _ screen: NSScreen,
                  _ bypass: [CGWindowID: UInt64],
                  _ keepOnTimeout: Bool) -> AttemptResult = { _, _, _, _ in AttemptResult() }
    var sharingOneBudget: (() -> Void) -> Void = { $0() }
    var budgetLeft: () -> Bool = { true }
    var floatInPlace: (HyprWindow, String) -> Void = { _, _ in }
    var usableFrame: (NSScreen) -> CGRect? = { _ in nil }
    var frameOf: (HyprWindow) -> CGRect? = { $0.frame }
    var placeOnScreen: (HyprWindow, CGRect, NSScreen) -> Void = { _, _, _ in }
    var isResizable: (HyprWindow) -> Bool? = { _ in nil }
    static let fixedSizeCause = "declares one fixed size"
    static let fitDropCause = "fitDrop"
    var isTiled: (CGWindowID) -> Bool = { _ in false }
    var retileAfterFallback: (_ workspace: Int, _ screen: NSScreen) -> Set<CGWindowID> = { _, _ in [] }
    var clearUnverified: (Int, NSScreen) -> Void = { _, _ in }
    var retileVacated: (_ workspace: Int, _ screen: NSScreen) -> TilingEngine.AdmissionResult? = { _, _ in nil }
    var isLayoutSuspended: () -> Bool = { false }
    var terminalOutcome: (_ workspace: Int, _ screen: NSScreen,
                          _ result: TilingEngine.AdmissionResult?) -> Void = { _, _, _ in }

    private var records: [CGWindowID: Record] = [:]

    private struct VacatedRetry {
        let screen: NSScreen
        var attempts = 0
        var waits = 0
        var token: UInt64
    }
    private var vacatedRetries: [Int: VacatedRetry] = [:]
    private var vacatedToken: UInt64 = 0
    private var runningVacatedRetry = false
    private var token: UInt64 = 0

    var pendingWindowIDs: Set<CGWindowID> { Set(records.keys) }

    func phase(of windowID: CGWindowID) -> Phase? { records[windowID]?.phase }
    func hasActiveRetry(workspace: Int, screen: NSScreen) -> Bool {
        records.values.contains {
            $0.workspace == workspace && $0.screen == screen && $0.phase == .awaitingRetry
        }
    }

    func note(_ result: TilingEngine.AdmissionResult) {
        guard !ScratchpadID.isScratchpad(result.workspace) else { return }

        noteVacated(result)

        for id in result.publishedIDs where records[id] != nil {
            resolve(id, reason: "tiled")
        }

        let dropped = recordDrops(result.droppedIDs, workspace: result.workspace, screen: result.screen,
                                  generation: result.generation, failure: result.failure)
        let stranded = result.strandedIDs.subtracting(result.droppedIDs).filter { records[$0] == nil }
        guard !stranded.isEmpty else {
            if dropped { armDrops() }
            return
        }
        func cause(_ id: CGWindowID) -> FrameSizingFailure? {
            result.failure ?? (result.fitRefusedIDs.contains(id) ? .noFittingSlot(id) : nil)
        }
        for id in stranded {
            records[id] = Record(workspace: result.workspace, screen: result.screen,
                                 sinceGeneration: result.generation,
                                 firstFailure: cause(id),
                                 phase: .awaitingRetry,
                                 attempted: result.refusedIDs.contains(id),
                                 fitRefused: result.fitRefusedIDs.contains(id))
        }
        let judged = stranded.filter { result.refusedIDs.contains($0) }
        let retrying = stranded.subtracting(judged)
        if !retrying.isEmpty {
            hyprLog(.notice, .tiling,
                    Self.strandedLog(ids: retrying, workspace: result.workspace,
                                     retryIn: Int(retryDelay * 1000), cause: result.failure))
        }
        if !judged.isEmpty {
            let named = judged.filter { result.fitRefusedIDs.contains($0) }.min()
            hyprLog(.notice, .tiling,
                    Self.strandedLog(ids: judged, workspace: result.workspace,
                                     retryIn: nil, cause: result.failure ?? named.flatMap(cause)))
        }
        arm()
    }

    func noteDropped(_ drops: [TilingEngine.FitDrop]) {
        var any = false
        for drop in drops {
            any = recordDrops(drop.ids, workspace: drop.workspace, screen: drop.screen,
                              generation: drop.generation, failure: nil) || any
        }
        if any { armDrops() }
    }

    private func recordDrops(_ ids: Set<CGWindowID>, workspace: Int, screen: NSScreen,
                             generation: UInt64, failure: FrameSizingFailure?) -> Bool {
        let ids = ids.filter { records[$0]?.fitDrop != true || records[$0]?.workspace != workspace }
        guard !ids.isEmpty, !ScratchpadID.isScratchpad(workspace) else { return false }
        for id in ids {
            records[id] = Record(workspace: workspace, screen: screen, sinceGeneration: generation,
                                 firstFailure: failure, phase: .awaitingRetry, attempted: true,
                                 fitDrop: true)
        }
        hyprLog(.notice, .tiling, Self.strandedLog(ids: ids, workspace: workspace, retryIn: nil,
                                                   cause: failure, fitDrop: true))
        return true
    }

    func cancel(_ windowID: CGWindowID, reason: String) {
        guard records.removeValue(forKey: windowID) != nil else { return }
        hyprLog(.notice, .tiling, "admission retry cancelled: ids=[\(windowID)] reason=\(reason)")
    }

    func cancelAll(reason: String) {
        if !vacatedRetries.isEmpty {
            hyprLog(.notice, .tiling, "vacated layout retry cancelled: ws\(vacatedRetries.keys.sorted()) reason=\(reason)")
            vacatedRetries.removeAll()
        }
        guard !records.isEmpty else { return }
        let ids = Set(records.keys)
        records.removeAll()
        token &+= 1
        hyprLog(.notice, .tiling, "admission retry cancelled: ids=\(Self.list(ids)) reason=\(reason)")
    }

    func forget(_ windowID: CGWindowID) {
        records.removeValue(forKey: windowID)
    }

    private func resolve(_ windowID: CGWindowID, reason: String) {
        guard records.removeValue(forKey: windowID) != nil else { return }
        hyprLog(.notice, .tiling, "admission recovery resolved: \(windowID) (\(reason))")
    }

    private func noteVacated(_ result: TilingEngine.AdmissionResult) {
        guard !runningVacatedRetry else { return }
        if result.published {
            if vacatedRetries.removeValue(forKey: result.workspace) != nil {
                hyprLog(.notice, .tiling, "vacated layout retry settled: ws\(result.workspace) — another pass filled it")
            }
            return
        }
        guard result.vacated, let failure = result.failure, failure.isAXFailure,
              result.strandedIDs.isEmpty, vacatedRetries[result.workspace] == nil,
              let delay = vacatedRetryDelays.first else { return }
        vacatedToken &+= 1
        vacatedRetries[result.workspace] = VacatedRetry(screen: result.screen, token: vacatedToken)
        hyprLog(.notice, .tiling, "vacated layout retry scheduled: ws\(result.workspace)"
                + " in \(Int((delay * 1000).rounded()))ms cause=\(failure.trace)")
        armVacated(result.workspace, after: delay)
    }

    private func armVacated(_ workspace: Int, after delay: TimeInterval) {
        guard let armed = vacatedRetries[workspace]?.token else { return }
        schedule(delay) { [weak self] in
            guard let self, self.vacatedRetries[workspace]?.token == armed else { return }
            self.runVacated(workspace)
        }
    }

    private func runVacated(_ workspace: Int) {
        guard var retry = vacatedRetries[workspace] else { return }
        let dropped: String?
        if !isWorkspaceVisible(workspace) {
            dropped = "workspace hidden"
        } else if homeScreenForWorkspace(workspace) != retry.screen {
            dropped = "screen changed"
        } else if isDisplayTransitionPending() {
            dropped = "display transition"
        } else if isSessionInterrupted() {
            dropped = "session interrupted"
        } else {
            dropped = nil
        }
        if let dropped {
            vacatedRetries.removeValue(forKey: workspace)
            hyprLog(.notice, .tiling, "vacated layout retry dropped: ws\(workspace) — \(dropped)")
            return
        }
        if isLayoutSuspended() {
            guard retry.waits < vacatedSuspensionWaits, let wait = vacatedRetryDelays.first else {
                vacatedRetries.removeValue(forKey: workspace)
                hyprLog(.notice, .tiling, "vacated layout retry dropped: ws\(workspace) — layout stayed suspended")
                return
            }
            retry.waits += 1
            vacatedToken &+= 1
            retry.token = vacatedToken
            vacatedRetries[workspace] = retry
            armVacated(workspace, after: wait)
            return
        }
        retry.attempts += 1
        runningVacatedRetry = true
        let result = retileVacated(workspace, retry.screen)
        runningVacatedRetry = false
        guard let result, !result.published, result.vacated, result.strandedIDs.isEmpty,
              let failure = result.failure, failure.isAXFailure else {
            vacatedRetries.removeValue(forKey: workspace)
            hyprLog(.notice, .tiling, "vacated layout retry \(retry.attempts): ws\(workspace) "
                    + (result?.failure.map { "ended: \($0.trace)" } ?? "filled the gap"))
            return
        }
        guard retry.attempts < vacatedRetryDelays.count else {
            vacatedRetries.removeValue(forKey: workspace)
            hyprLog(.notice, .tiling, "vacated layout retry gave up: ws\(workspace) after"
                    + " \(retry.attempts) passes cause=\(failure.trace)")
            return
        }
        let delay = vacatedRetryDelays[retry.attempts]
        vacatedToken &+= 1
        retry.token = vacatedToken
        vacatedRetries[workspace] = retry
        hyprLog(.notice, .tiling, "vacated layout retry \(retry.attempts) failed: ws\(workspace)"
                + " cause=\(failure.trace) — again in \(Int((delay * 1000).rounded()))ms")
        armVacated(workspace, after: delay)
    }

    private func arm(after delay: TimeInterval? = nil) {
        token &+= 1
        let armed = token
        schedule(delay ?? retryDelay) { [weak self] in
            guard let self, self.token == armed else { return }
            self.run(ids: self.records.filter { $0.value.phase == .awaitingRetry }.map(\.key))
        }
    }

    private func armDrops() {
        let armed = token
        schedule(retryDelay) { [weak self] in
            guard let self, self.token == armed else { return }
            self.run(ids: self.records.filter { $0.value.fitDrop && $0.value.phase == .awaitingRetry }.map(\.key))
        }
    }

    func noteEvidence(for windowID: CGWindowID) {
        guard records[windowID]?.phase == .awaitingEvidence else { return }
        run(ids: [windowID])
    }

    private func run(ids: [CGWindowID]) {
        var byKey: [Int: (screen: NSScreen, bypass: [CGWindowID: UInt64], keepOnTimeout: Bool)] = [:]
        var floated: [Int: NSScreen] = [:]
        for id in ids.sorted() {
            guard let record = records[id] else { continue }
            switch readiness(id, record: record) {
            case .gone:
                forget(id)
            case let .userActed(reason):
                cancel(id, reason: reason)
            case .notYet:
                hold(id)
            case .ready:
                if !record.fitDrop, !isTiled(id), let window = liveWindow(id), isResizable(window) == false {
                    hyprLog(.notice, .tiling, "admission recovery: \(id) \(Self.fixedSizeCause)"
                            + " — floated in place on ws\(record.workspace) without a retry")
                    floatInPlace(window, Self.fixedSizeCause)
                    records.removeValue(forKey: id)
                    clearUnverified(record.workspace, record.screen)
                    floated[record.workspace] = record.screen
                    continue
                }
                guard !record.attempted else {
                    if finish(id, retryFailure: nil) { floated[record.workspace] = record.screen }
                    continue
                }
                var entry = byKey[record.workspace]
                    ?? (screen: record.screen, bypass: [:], keepOnTimeout: false)
                entry.bypass[id] = record.sinceGeneration
                entry.keepOnTimeout = entry.keepOnTimeout
                    || record.timeouts >= timeoutRetryDelays.count
                byKey[record.workspace] = entry
            }
        }

        var backoff: TimeInterval?
        var dropped = false
        for (workspace, entry) in byKey.sorted(by: { $0.key < $1.key }) {
            for id in entry.bypass.keys { records[id]?.attempted = true }
            var bypass = entry.bypass
            var narrowings = 0
            var lastAdmission: TilingEngine.AdmissionResult?
            sharingOneBudget {
                while true {
                    let trace = bypass.keys.sorted().map { "\($0):\(bypass[$0]!)" }
                        .joined(separator: ",")
                    hyprLog(.notice, .tiling, "admission retry attempt: ws\(workspace)"
                            + " bypassMinimaBefore=[\(trace)]"
                            + (entry.keepOnTimeout ? " keepOnTimeout=true" : "")
                            + (narrowings > 0 ? " narrowed=\(narrowings)" : ""))
                    let result = attempt(workspace, entry.screen, bypass, entry.keepOnTimeout)
                    lastAdmission = result.admission
                    if let admission = result.admission {
                        dropped = recordDrops(admission.droppedIDs, workspace: workspace, screen: entry.screen,
                                              generation: admission.generation, failure: admission.failure)
                            || dropped
                    }
                    let refused = result.admission?.refusedIDs ?? []
                    for id in result.admission?.fitRefusedIDs ?? [] { records[id]?.fitRefused = true }
                    for id in bypass.keys.sorted() where result.placed.contains(id) {
                        resolvePlaced(id, failure: result.failure, keepOnTimeout: entry.keepOnTimeout)
                    }
                    let waiting = Set(bypass.keys).subtracting(result.placed)
                    if narrowings < narrowingRounds,
                       let giveUp = Self.narrowing(of: waiting, refused: refused, failure: result.failure),
                       roomForAnotherRound(workspace) {
                        narrowings += 1
                        hyprLog(.notice, .tiling, "admission recovery narrowed: floating \(Self.list(giveUp))"
                                + " ws\(workspace) cause=\(Self.text(result.failure))"
                                + " — retrying \(Self.list(waiting.subtracting(giveUp))) without them"
                                + " (round \(narrowings) of \(narrowingRounds))")
                        for id in giveUp.sorted() {
                            let cause: FrameSizingFailure? = refused.contains(id) ? .noFittingSlot(id) : result.failure
                            if finish(id, retryFailure: cause) { floated[workspace] = entry.screen }
                        }
                        bypass = bypass.filter { waiting.contains($0.key) && !giveUp.contains($0.key) }
                        continue
                    }
                    var timedOut: Set<CGWindowID> = []
                    var keyBackoff: TimeInterval?
                    let lost = Self.unavailableIncumbent(result.failure,
                                                         newcomers: Set(entry.bypass.keys))
                    for id in waiting.sorted() {
                        if !refused.contains(id),
                           let delay = rearmAfterTimeout(id, failure: result.failure,
                                                         staleMembership: lost != nil) {
                            timedOut.insert(id)
                            keyBackoff = min(keyBackoff ?? delay, delay)
                        } else if let failure = result.failure, failure.isTimeout, !refused.contains(id) {
                            holdUnanswered(id, workspace: workspace, failure: failure)
                        } else if finish(id, retryFailure: refused.contains(id) ? .noFittingSlot(id) : result.failure) {
                            floated[workspace] = entry.screen
                        }
                    }
                    if let keyBackoff {
                        backoff = min(backoff ?? keyBackoff, keyBackoff)
                        if let lost {
                            hyprLog(.notice, .tiling, "admission retry lost window \(lost):"
                                    + " ids=\(Self.list(timedOut)) ws\(workspace)"
                                    + " cause=\(Self.text(result.failure)) — not a refusal,"
                                    + " retrying in \(Int((keyBackoff * 1000).rounded()))ms"
                                    + " with a fresh window walk")
                        } else {
                            hyprLog(.notice, .tiling, "admission retry timed out: ids=\(Self.list(timedOut))"
                                    + " ws\(workspace) cause=\(Self.text(result.failure))"
                                    + " — not a refusal, retrying in \(Int((keyBackoff * 1000).rounded()))ms")
                        }
                    }
                    break
                }
            }
            let settled = entry.bypass.keys.allSatisfy {
                records[$0] == nil || records[$0]?.phase == .held
            }
            if settled, floated[workspace] == nil {
                terminalOutcome(workspace, entry.screen, lastAdmission)
            }
        }
        if let backoff { arm(after: backoff) } else if dropped { armDrops() }

        for (workspace, screen) in floated.sorted(by: { $0.key < $1.key }) {
            retileWhatIsLeft(workspace, screen)
        }
    }

    private func roomForAnotherRound(_ workspace: Int) -> Bool {
        guard !budgetLeft() else { return true }
        hyprLog(.notice, .tiling, "admission recovery stops narrowing: ws\(workspace)"
                + " — the rounds' main-thread budget is spent")
        return false
    }

    private func resolvePlaced(_ id: CGWindowID, failure: FrameSizingFailure?, keepOnTimeout: Bool) {
        if let failure, failure.isTimeout, keepOnTimeout {
            resolve(id, reason: "kept tiled unverified after"
                    + " \((records[id]?.timeouts ?? 0) + 1) timed-out retries,"
                    + " last=\(failure)")
        } else if let failure {
            resolve(id, reason: "in the tree although the retry failed (\(failure))")
        } else {
            resolve(id, reason: "retry tiled it")
        }
    }

    static func narrowing(of waiting: Set<CGWindowID>, refused: Set<CGWindowID>,
                          failure: FrameSizingFailure?) -> Set<CGWindowID>? {
        guard let failure, !failure.isTimeout else { return nil }
        let named = failure.namedWindowIDs.intersection(waiting)
        guard !named.isEmpty else { return nil }
        let giveUp = named.union(refused.intersection(waiting))
        return giveUp.count < waiting.count ? giveUp : nil
    }

    static func unavailableIncumbent(_ failure: FrameSizingFailure?,
                                     newcomers: Set<CGWindowID>) -> CGWindowID? {
        switch failure {
        case let .windowUnavailable(id)? where !newcomers.contains(id):
            return id
        case let .cleanupFailed(_, primary: primary?, _)?:
            return unavailableIncumbent(primary, newcomers: newcomers)
        default:
            return nil
        }
    }

    private func holdUnanswered(_ id: CGWindowID, workspace: Int, failure: FrameSizingFailure) {
        guard var record = records[id] else { return }
        record.phase = .held
        record.attempted = true
        records[id] = record
        hyprLog(.notice, .tiling, "admission recovery held: ids=[\(id)] ws\(workspace)"
                + " — last retry timed out without a complete write (\(failure)); in no tree, not floated")
    }

    private func rearmAfterTimeout(_ id: CGWindowID, failure: FrameSizingFailure?,
                                   staleMembership: Bool = false) -> TimeInterval? {
        guard let failure, failure.isTimeout || staleMembership, var record = records[id],
              record.timeouts < timeoutRetryDelays.count else { return nil }
        let delay = timeoutRetryDelays[record.timeouts]
        record.timeouts += 1
        record.attempted = false
        record.phase = .awaitingRetry
        records[id] = record
        return delay
    }

    private func retileWhatIsLeft(_ workspace: Int, _ screen: NSScreen) {
        let held = retileAfterFallback(workspace, screen).filter { records[$0] == nil }
        guard !held.isEmpty else {
            terminalOutcome(workspace, screen, nil)
            return
        }
        for id in held {
            records[id] = Record(workspace: workspace, screen: screen,
                                 sinceGeneration: 0, firstFailure: nil,
                                 phase: .held, attempted: true)
        }
        hyprLog(.notice, .tiling, "admission recovery held: ids=\(Self.list(held))"
                + " ws\(workspace) — in no tree, not floated")
        terminalOutcome(workspace, screen, nil)
    }

    private enum Readiness {
        case ready
        case notYet
        case userActed(String)
        case gone
    }

    private func readiness(_ id: CGWindowID, record: Record) -> Readiness {
        guard let window = liveWindow(id) else { return .gone }
        guard !isDisplayTransitionPending() else { return .notYet }
        guard !isSessionInterrupted() else { return .notYet }
        guard workspaceFor(id) == record.workspace else { return .userActed("moved workspace") }
        guard homeScreenForWorkspace(record.workspace) == record.screen else {
            return .userActed("screen changed")
        }
        guard !isFloating(id) else { return .userActed("user floated it") }
        guard isWorkspaceVisible(record.workspace) else { return .notYet }
        guard isReadable(window) else { return .notYet }
        return .ready
    }

    private func hold(_ id: CGWindowID) {
        guard records[id]?.phase != .awaitingEvidence else { return }
        records[id]?.phase = .awaitingEvidence
        hyprLog(.notice, .tiling, "admission recovery pending: \(id) not judgeable yet — waiting for evidence")
        if let record = records[id] {
            terminalOutcome(record.workspace, record.screen, nil)
        }
    }

    @discardableResult
    private func finish(_ id: CGWindowID, retryFailure: FrameSizingFailure?) -> Bool {
        guard let record = records[id] else { return false }
        switch readiness(id, record: record) {
        case .gone:
            forget(id)
            return false
        case let .userActed(reason):
            cancel(id, reason: reason)
            return false
        case .notYet:
            hold(id)
            return false
        case .ready:
            break
        }
        if isTiled(id) {
            resolve(id, reason: "tiled meanwhile")
            return false
        }
        guard let window = liveWindow(id) else { forget(id); return false }
        let cause = record.fitDrop ? "cause=\(Self.fitDropCause)"
            : "first=\(Self.text(record.firstFailure)) retry=\(Self.text(retryFailure))"
        if outcome == .routeToFittingWorkspace {
            hyprLog(.notice, .tiling, "admission recovery policy routeToFittingWorkspace"
                    + " is not wired — floating \(id) in place instead")
        }
        hyprLog(.notice, .tiling, "admission recovery fallback: policy=\(outcome.rawValue)"
                + " floated \(id) in place on ws\(record.workspace) \(cause)")
        if record.fitDrop || record.fitRefused { bringOnScreen(window, screen: record.screen) }
        floatInPlace(window, record.fitDrop ? Self.fitDropCause : cause)
        records.removeValue(forKey: id)
        clearUnverified(record.workspace, record.screen)
        return true
    }

    private func bringOnScreen(_ window: HyprWindow, screen: NSScreen) {
        guard let usable = usableFrame(screen), let frame = frameOf(window),
              let target = Self.visibleFrame(for: frame, on: usable) else { return }
        hyprLog(.notice, .tiling, "admission recovery: \(window.windowID) stands off screen at \(frame)"
                + " — centered on its screen before it floats")
        placeOnScreen(window, target, screen)
    }

    static func visibleFrame(for frame: CGRect, on usable: CGRect) -> CGRect? {
        guard !frame.isSubstantiallyVisible(on: usable) else { return nil }
        let size = CGSize(width: min(frame.width, usable.width), height: min(frame.height, usable.height))
        return CGRect(x: usable.midX - size.width / 2, y: usable.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func strandedLog(ids: Set<CGWindowID>, workspace: Int,
                            retryIn delayMS: Int?, cause: FrameSizingFailure?,
                            fitDrop: Bool = false) -> String {
        let head: String
        if fitDrop {
            return "admission fit drop: ids=\(list(ids)) ws\(workspace)"
                + " — no layout holds them with the rest, floating in place at the next turn"
                + " cause=\(fitDropCause)"
        } else if let delayMS {
            head = "admission retry scheduled: ids=\(list(ids)) ws\(workspace) in \(delayMS)ms"
        } else {
            head = "admission refusal judged: ids=\(list(ids)) ws\(workspace)"
                + " — floating in place at the next turn"
        }
        return head + " cause=\(text(cause))"
    }

    private static func list(_ ids: Set<CGWindowID>) -> String {
        "[" + ids.sorted().map(String.init).joined(separator: ", ") + "]"
    }

    private static func text(_ failure: FrameSizingFailure?) -> String {
        failure.map { "\($0)" } ?? "none"
    }
}
