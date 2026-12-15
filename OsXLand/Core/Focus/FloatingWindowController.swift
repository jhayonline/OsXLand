import Cocoa

enum FloatingAdmissionPolicy {
    enum Reason: String {
        case excludedApp = "excluded app"
        case floatRule = "float rule"
        case fixedSize = "window is not resizable"
        case quickLook = "quick look preview"
        case filePanel = "open or save panel"
        case popUp = "pop-up"
    }

    static func reason(isExcluded: Bool, isSizeSettable: Bool?,
                       isQuickLookPanel: Bool = false) -> Reason? {
        reason(rule: isExcluded ? .float(nil) : nil, isSizeSettable: isSizeSettable,
               isQuickLookPanel: isQuickLookPanel)
    }

    static func reason(rule: FloatingRuleVerdict?, isSizeSettable: Bool?,
                       isQuickLookPanel: Bool = false, isFilePanel: Bool = false,
                       isPopUp: Bool = false) -> Reason? {
        if isQuickLookPanel { return .quickLook }
        if isPopUp { return .popUp }
        switch rule {
        case let .float(decider)?:
            return decider == nil ? .excludedApp : .floatRule
        case .tile?, nil:
            if isFilePanel, rule?.isWindowKind != true { return .filePanel }
            if isSizeSettable == false { return .fixedSize }
            return nil
        }
    }

    static func floatsAsFilePanel(rule: FloatingRuleVerdict?, isFilePanel: () -> Bool) -> Bool {
        guard rule?.isWindowKind != true, rule?.floats != true else { return false }
        return isFilePanel()
    }

    static func isPopup(isSizeSettable: Bool?, title: String?, hasCloseButton: () -> Bool?) -> Bool {
        guard isSizeSettable == false, title?.isEmpty ?? true else { return false }
        return hasCloseButton() == false
    }

    enum RuleStep: Equatable { case float, tile }

    static let neverTileMessage = "App not allowed to tile. Change it in Settings"
    static let floatRuleMessage = "A float rule covers this window. Change it in Settings"

    static func refusalMessage(for verdict: FloatingRuleVerdict) -> String {
        verdict.rule == nil ? neverTileMessage : floatRuleMessage
    }

    static let quickLookTileMessage = "Quick Look previews stay floating"
    static let notResizableTileMessage = "This window can't be resized, so it stays floating"
    static let modalTileMessage = "A modal dialog stays floating until it closes"
    static let raisedTileMessage = "This panel stays above other windows, so it stays floating"

    static func tileRefusal(isQuickLookPanel: Bool, isSizeSettable: Bool?,
                            popUp: HyprWindow.PopUp? = nil) -> String? {
        if isQuickLookPanel { return quickLookTileMessage }
        if let popUp {
            if popUp.isModal { return modalTileMessage }
            if popUp.staysAbove { return raisedTileMessage }
        }
        if isSizeSettable == false { return notResizableTileMessage }
        return nil
    }
}

enum FloatingFramePlacement {
    struct Plan: Equatable {
        let requested: CGRect
        let target: CGRect
        let source: NSScreen?
        let destination: NSScreen?
        let usable: CGRect?
        var clamped: Bool { target != requested }
    }

    static func plan(_ frame: CGRect, from current: CGRect?, on screen: NSScreen?,
                     displayManager: DisplayManager) -> Plan {
        let destination = screen ?? displayManager.screen(containingMostOf: frame)
        let source = current.flatMap { displayManager.screen(containingMostOf: $0) }
        guard let destination else {
            return Plan(requested: frame, target: frame, source: source, destination: nil, usable: nil)
        }
        let usable = displayManager.cgRect(for: destination)
        return Plan(requested: frame, target: frame.clamped(into: usable), source: source,
                    destination: destination, usable: usable)
    }

    static func logLine(windowID: CGWindowID, reason: String, from current: CGRect?,
                        plan: Plan) -> String {
        var line = "floating frame write: wid=\(windowID) reason=\(reason)"
            + " from=\(current.map(describe) ?? "unread") on \(describe(plan.source))"
            + " to=\(describe(plan.target)) on \(describe(plan.destination))"
        if plan.clamped, let usable = plan.usable {
            line += " clamped from \(describe(plan.requested)) into usable \(describe(usable))"
        }
        return line
    }

    static func describe(_ screen: NSScreen?) -> String {
        guard let screen else { return "no screen" }
        return "'\(screen.localizedName)' @\(String(format: "%g", Double(screen.backingScaleFactor)))x"
    }

    static func describe(_ rect: CGRect) -> String {
        String(format: "(%g, %g, %g, %g)", Double(rect.minX), Double(rect.minY),
               Double(rect.width), Double(rect.height))
    }
}

extension HyprWindow {
    @discardableResult
    func placeFloating(_ frame: CGRect, reason: String, on screen: NSScreen? = nil,
                       from current: CGRect? = nil,
                       displayManager: DisplayManager) -> CGRect {
        let before = current ?? self.frame
        let plan = FloatingFramePlacement.plan(frame, from: before, on: screen,
                                               displayManager: displayManager)
        hyprLog(.notice, .floating, FloatingFramePlacement.logLine(
            windowID: windowID, reason: reason, from: before, plan: plan))
        setFrame(plan.target)
        return plan.target
    }
}

struct TileAttemptChrome: Equatable {
    var outline: Bool
    var border: Bool
    var brackets: Bool
    var dim: Bool
    var errorFlash: Bool = false

    static func clearing(_ id: CGWindowID, borderTrackedID: CGWindowID?, bracketsTrackedID: CGWindowID?,
                         errorFlashID: CGWindowID? = nil, scrimShowing: Bool) -> Self {
        Self(outline: true, border: borderTrackedID == id, brackets: bracketsTrackedID == id,
             dim: !scrimShowing, errorFlash: errorFlashID == id)
    }
}

struct FloatToTileRejectionMessage {
    static func text(for failure: TilingEngine.ForceInsertFailure, toggleChord: String? = nil) -> String {
        switch failure {
        case .noFittingSlot:
            return "No room to tile this window"
        case .layoutRejected(.geometryMismatch):
            return "This window did not accept the tile size"
        case .layoutRejected:
            return "Could not apply the tiled layout"
        case let .keepsFixedSize(fixed):
            let kept = "It keeps its \(fixed.axis.rawValue) at \(Int(fixed.length))"
            guard let toggleChord else { return "\(kept). No key set for Toggle Floating" }
            return "\(kept). \(toggleChord) again to try anyway"
        }
    }
}

struct RaiseBehindThrottle {
    struct Pair: Hashable, CustomStringConvertible {
        let floater: CGWindowID
        let tile: CGWindowID
        var description: String { "\(floater)/\(tile)" }
    }

    enum Decision: Equatable {
        case raise
        case cooldownStarted(reason: String, duration: TimeInterval)
        case coolingDown(reason: String, remaining: TimeInterval)
    }

    var ineffectiveCooldown: TimeInterval = 30
    var frontedIneffectiveCooldown: TimeInterval = 1
    var frontedRetryLimit = 3
    private var frontedMisses: [Pair: Int] = [:]
    static let frontedIneffectiveReason = "ineffective after fronting"
    var burstCooldown: TimeInterval = 10
    var burstLimit = 4
    var burstWindow: TimeInterval = 5

    private var attempts: [Pair: [TimeInterval]] = [:]
    private var cooldowns: [Pair: (until: TimeInterval, reason: String)] = [:]
    mutating func decide(_ pair: Pair, now: TimeInterval) -> Decision {
        prune(now)
        if let cooldown = cooldowns[pair] {
            return .coolingDown(reason: cooldown.reason, remaining: cooldown.until - now)
        }
        let recent = attempts[pair, default: []]
        if recent.count >= burstLimit {
            return startCooldown(pair, reason: "burst", for: burstCooldown, now: now)
        }
        attempts[pair] = recent + [now]
        return .raise
    }

    mutating func noteIneffective(_ pair: Pair, now: TimeInterval, fronted: Bool = false) {
        if fronted {
            let misses = frontedMisses[pair, default: 0] + 1
            frontedMisses[pair] = misses
            cooldowns[pair] = (now + frontedIneffectiveCooldown * pow(2, Double(misses - 1)),
                               Self.frontedIneffectiveReason)
        } else {
            cooldowns[pair] = (now + ineffectiveCooldown, "ineffective")
        }
        attempts[pair] = nil
    }

    func retriesAfterMiss(_ pair: Pair) -> Bool {
        frontedMisses[pair, default: 0] < frontedRetryLimit
    }

    mutating func noteFrontedRaiseLanded(_ pair: Pair) {
        frontedMisses[pair] = nil
    }

    mutating func clearUnfrontedCooldown(_ pair: Pair) {
        guard let reason = cooldowns[pair]?.reason, reason != Self.frontedIneffectiveReason else { return }
        cooldowns[pair] = nil
    }

    mutating func cooldown(_ pair: Pair, now: TimeInterval) -> (reason: String, remaining: TimeInterval)? {
        prune(now)
        return cooldowns[pair].map { ($0.reason, $0.until - now) }
    }

    private mutating func startCooldown(_ pair: Pair, reason: String, for duration: TimeInterval,
                                        now: TimeInterval) -> Decision {
        cooldowns[pair] = (now + duration, reason)
        attempts[pair] = nil
        return .cooldownStarted(reason: reason, duration: duration)
    }

    private mutating func prune(_ now: TimeInterval) {
        cooldowns = cooldowns.filter { $0.value.until > now }
        attempts = attempts.compactMapValues { times in
            let kept = times.filter { now - $0 < burstWindow }
            return kept.isEmpty ? nil : kept
        }
    }
}

final class FloatingWindowController {
    private let stateCache: WindowStateCache
    private let suppressions: SuppressionRegistry
    private let workspaceManager: WorkspaceManager
    private let tilingEngine: TilingEngine
    private let displayManager: DisplayManager
    private let accessibility: AccessibilityManager
    private let cursorManager: CursorManager
    private var maximizedFrames: [CGWindowID: (restore: CGRect, full: CGRect)] = [:]
    private let focusController: FocusStateController
    private let focusBorder: FocusBorder
    private let dimmingOverlay: DimmingOverlay

    var retile: ((@escaping () -> Void) -> Void)?
    var updateFocusBorder: ((HyprWindow) -> Void)?
    var updatePositionCache: (() -> Void)?
    var isMenuTracking: () -> Bool = { false }
    var isScratchpadVisible: () -> Bool = { false }
    var repairsSuspended: () -> Bool = { false }
    var excludedBundleIDs: () -> Set<String> = { [] }
    var floatingRules: () -> [FloatingRule] = { [] }
    var isDisplayTransitionPending: () -> Bool = { false }
    var onMaximizeEnded: (NSScreen) -> Void = { _ in }
    private var appliedRuleBook: FloatingRuleBook?
    private var fixedSizeRefusals: [CGWindowID: TimeInterval] = [:]
    static let tryAnywayWindow: TimeInterval = 5

    private(set) var manualChoices: [CGWindowID: Bool] = [:]
    var windowListForZOrder: () -> [[String: Any]]? = {
        CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]]
    }
    var performRaise: (HyprWindow) -> AXError = {
        AXUIElementPerformAction($0.element, kAXRaiseAction as CFString)
    }
    var frontApp: (HyprWindow) -> Void = { $0.makeFrontAndKeyWithoutRaise() }
    var secondsSinceLastKey: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }
    var isMouseDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var scheduleAfter: (TimeInterval, @escaping () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
    }
    var restoreFocusLifting: (HyprWindow) -> Void = { $0.focus() }
    var windowFrameForZOrder: (HyprWindow) -> CGRect? = { $0.frame }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var findPopup: ([StackedWindow], pid_t?) -> StackedWindow? = { windows, front in
        WindowStacking.openPopup(in: windows, frontmostPID: front, ownPID: getpid())
    }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var throttle = RaiseBehindThrottle()
    var onRestack: () -> Void = {}
    var isWindowSizeSettable: (HyprWindow) -> Bool? = { $0.isResizable }
    var rejectFloatToTile: ((HyprWindow, TilingEngine.ForceInsertFailure) -> Void)?
    var willTryTile: (HyprWindow) -> Void = { _ in }
    var didTryTile: (HyprWindow) -> Void = { _ in }
    var drawnFrame: (HyprWindow) -> CGRect? = { _ in nil }
    var axFrame: (HyprWindow) -> CGRect? = { _ in nil }
    var restoreFrame: (HyprWindow, CGRect) -> Void = { _, _ in }
    var refuseFloatToTile: ((HyprWindow, String) -> Void)?

    private var isRaising = false

    static let verifyDelay: TimeInterval = 0.05
    static let clickRaiseDelay: TimeInterval = 0.04
    static let frontedRecheckDelay: TimeInterval = 0.06
    static let frontedRechecks = 3
    static let frontedRaiseBusy: TimeInterval = 0.4
    static let typingQuietWindow: TimeInterval = 0.25
    private var frontedRaiseBusyUntil: TimeInterval = 0
    private var raiseRetryPending = false
    static let popupRetryDelay: TimeInterval = 0.5
    static let popupRetryLimit = 20
    private var popupRetryPending = false
    private var popupRetries = 0
    private var lastDeferredPopupID: CGWindowID = 0

    init(stateCache: WindowStateCache,
         suppressions: SuppressionRegistry,
         workspaceManager: WorkspaceManager,
         tilingEngine: TilingEngine,
         displayManager: DisplayManager,
         accessibility: AccessibilityManager,
         cursorManager: CursorManager,
         focusController: FocusStateController,
         focusBorder: FocusBorder,
         dimmingOverlay: DimmingOverlay) {
        self.stateCache = stateCache
        self.suppressions = suppressions
        self.workspaceManager = workspaceManager
        self.tilingEngine = tilingEngine
        self.displayManager = displayManager
        self.accessibility = accessibility
        self.cursorManager = cursorManager
        self.focusController = focusController
        self.focusBorder = focusBorder
        self.dimmingOverlay = dimmingOverlay
    }

    func toggle(_ window: HyprWindow, on screen: NSScreen, in workspace: Int) {
        if workspaceManager.isMonitorDisabled(screen) {
            hyprLog(.debug, .floating, "toggle: monitor disabled, no tiling available")
            return
        }

        let wasFloating = stateCache.floatingWindowIDs.contains(window.windowID)
        if wasFloating, let message = FloatingAdmissionPolicy.tileRefusal(
            isQuickLookPanel: window.isQuickLookPanel, isSizeSettable: isWindowSizeSettable(window),
            popUp: window.popUp) {
            hyprLog(.notice, .floating, "float→tile refused up front: \(window.windowID) (\(message))")
            refuseFloatToTile?(window, message)
            return
        }
        guard let retile = retile else { return }

        if wasFloating {
            workspaceManager.moveWindow(window.windowID, toWorkspace: workspace)
            let before = drawnFrame(window)
            willTryTile(window)
            retile { [self] in
                stateCache.setFloating(false, window: window)

                switch forceInsert(window, workspace: workspace, screen: screen) {
                case .inserted, .alreadyPresent:
                    noteManualChoice(window.windowID, floating: false)
                    hyprLog(.debug, .floating, "tiling window '\(window.title ?? "?")'")
                case let .failed(reason):
                    floatInPlace(window, reason: "float→tile refused: \(reason)")
                    if let before, Self.movedDuringAttempt(from: before, drawn: drawnFrame(window),
                                                           ax: axFrame(window)) {
                        restoreFrame(window, before)
                    }
                    rejectFloatToTile?(window, reason)
                }
            }
            didTryTile(window)
        } else {
            focusBorder.hide()
            dimmingOverlay.hideAll()
            retile { [self] in
                stateCache.setFloating(true, window: window)
                noteManualChoice(window.windowID, floating: true)
                tilingEngine.removeWindow(window, fromWorkspace: workspace)

                let screenRect = displayManager.cgRect(for: screen)
                if let original = stateCache.originalFrames[window.windowID],
                   original.isSubstantiallyVisible(on: screenRect) {
                    window.placeFloating(original, reason: "float toggle, original frame",
                                         on: screen, displayManager: displayManager)
                } else if let current = window.frame {
                    let centeredOrigin = CGPoint(
                        x: screenRect.midX - current.width / 2,
                        y: screenRect.midY - current.height / 2
                    )
                    window.placeFloating(CGRect(origin: centeredOrigin, size: current.size),
                                         reason: "float toggle, centered (no usable original)",
                                         on: screen, from: current, displayManager: displayManager)
                } else {
                    let size = window.size ?? CGSize(width: 800, height: 600)
                    window.position = CGPoint(x: screenRect.midX - size.width / 2,
                                              y: screenRect.midY - size.height / 2)
                    hyprLog(.notice, .floating, "floating frame write: wid=\(window.windowID)"
                            + " reason=float toggle, centered, position only (frame unreadable)")
                }
            }
        }
    }

    func isMaximized(_ id: CGWindowID) -> Bool { maximizedFrames[id] != nil }

    func handOverMaximize(from hiddenID: CGWindowID, to shownID: CGWindowID) {
        guard let frames = maximizedFrames.removeValue(forKey: hiddenID) else { return }
        maximizedFrames[shownID] = frames
    }

    var maximizedIDs: Set<CGWindowID> { Set(maximizedFrames.keys) }

    func toggleMaximized(_ window: HyprWindow, fullFrame: CGRect, on screen: NSScreen) -> Bool? {
        let current = window.frame
        if let saved = maximizedFrames.removeValue(forKey: window.windowID),
           displayManager.screen(containingMostOf: saved.restore) == screen {
            window.placeFloating(saved.restore, reason: "maximize ended", on: screen, from: current,
                                 displayManager: displayManager)
            return false
        }
        guard let current else { return nil }
        maximizedFrames[window.windowID] = (restore: current, full: fullFrame)
        window.placeFloating(fullFrame, reason: "maximized", on: screen, from: current,
                             displayManager: displayManager)
        return true
    }

    func forgetMaximizedIfMoved(liveFrame: (CGWindowID) -> CGRect?) -> [CGWindowID] {
        var moved: [CGWindowID] = []
        for (id, frames) in maximizedFrames {
            guard let live = liveFrame(id) else { continue }
            if abs(live.minX - frames.full.minX) > TiledDriftMonitor.positionTolerance
                || abs(live.minY - frames.full.minY) > TiledDriftMonitor.positionTolerance
                || abs(live.width - frames.full.width) > TiledDriftMonitor.sizeTolerance
                || abs(live.height - frames.full.height) > TiledDriftMonitor.sizeTolerance {
                moved.append(id)
            }
        }
        moved.forEach { maximizedFrames.removeValue(forKey: $0) }
        return moved
    }

    func forgetMaximized(_ id: CGWindowID) {
        maximizedFrames.removeValue(forKey: id)
    }

    func forgetAllMaximized() {
        maximizedFrames.removeAll()
    }

    private func forceInsert(_ window: HyprWindow, workspace: Int,
                             screen: NSScreen) -> TilingEngine.ForceInsertResult {
        let now = self.now()
        let askedAgain = fixedSizeRefusals[window.windowID].map { now - $0 <= Self.tryAnywayWindow } ?? false
        fixedSizeRefusals[window.windowID] = nil
        let first = tilingEngine.forceInsertWindow(window, toWorkspace: workspace, on: screen,
                                                   honoringFixedSize: !askedAgain)
        if case .failed(.keepsFixedSize) = first {
            fixedSizeRefusals[window.windowID] = now
            return first
        }
        guard case .failed(.noFittingSlot) = first else { return first }
        guard case .revalidatable = tilingEngine.admissionOutlook(window, onWorkspace: workspace,
                                                                 screen: screen) else { return first }
        hyprLog(.notice, .floating, "float→tile revalidation: \(window.windowID) ws\(workspace)")
        return tilingEngine.forceInsertWindow(window, toWorkspace: workspace, on: screen,
                                              bypassingLearnedMinima: true)
    }

    static func moved(from before: CGRect, to after: CGRect?) -> Bool {
        guard let after else { return true }
        return abs(after.minX - before.minX) > 1 || abs(after.minY - before.minY) > 1
            || abs(after.width - before.width) > 1 || abs(after.height - before.height) > 1
    }

    static func movedDuringAttempt(from before: CGRect, drawn: CGRect?, ax: CGRect?) -> Bool {
        if moved(from: before, to: drawn) { return true }
        guard let ax else { return false }
        return moved(from: before, to: ax)
    }

    func floatInPlace(_ window: HyprWindow, reason: String) {
        stateCache.setFloating(true, window: window)
        stateCache.cachedWindows[window.windowID] = window
        hyprLog(.notice, .floating, "float in place: \(window.windowID) (\(reason))")
    }

    func cycleFocus() {
        guard let firstScreen = displayManager.screens.first else { return }
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)

        let visibleFloaters = stateCache.floatingWindowIDs.sorted().compactMap { wid -> HyprWindow? in
            guard workspaceManager.isWindowVisible(wid) else { return nil }
            return stateCache.cachedWindows[wid] ?? accessibility.getAllWindows().first { $0.windowID == wid }
        }
        guard !visibleFloaters.isEmpty else {
            hyprLog(.debug, .floating, "no visible floating windows")
            return
        }

        let focused = accessibility.getFocusedWindow()
        var target = visibleFloaters[0]
        if let focused = focused,
           let idx = visibleFloaters.firstIndex(where: { $0.windowID == focused.windowID }) {
            target = visibleFloaters[(idx + 1) % visibleFloaters.count]
        }

        if let frame = target.frame {
            let onScreen = displayManager.screens.contains { screen in
                frame.isSubstantiallyVisible(on: displayManager.cgRect(for: screen))
            }
            if !onScreen {
                let screen = firstScreen
                let screenRect = displayManager.cgRect(for: screen)
                let sz = frame.size
                target.placeFloating(CGRect(x: screenRect.midX - sz.width / 2,
                                            y: screenRect.midY - sz.height / 2,
                                            width: sz.width, height: sz.height),
                                     reason: "focus cycle, off-screen floater",
                                     on: screen, from: frame, displayManager: displayManager)
            }
        }

        hyprLog(.debug, .floating, "focused floating window '\(target.title ?? "?")' (\(visibleFloaters.count) total)")

        target.focus()
        cursorManager.warpToCenter(of: target)
        focusController.recordFocus(target.windowID, reason: "cycleFocus")
        target.isFloating = true
        stateCache.cachedWindows[target.windowID] = target
        updateFocusBorder?(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.updatePositionCache?()
        }
    }

    func raiseBehind() {
        guard !repairsSuspended() else { return }
        guard !isRaising else { return }
        guard !isScratchpadVisible() else { return }
        guard !isMenuTracking() else { return }
        guard stateCache.floatingWindowIDs.contains(where: workspaceManager.isWindowVisible) else { return }
        isRaising = true
        defer { isRaising = false }

        guard let windows = windowListForZOrder().map(WindowStacking.decode) else { return }
        let previousFocusID = focusController.lastFocusedID
        let previousFocusGeneration = focusController.generation
        let previousWindow = stateCache.cachedWindows[previousFocusID]
        let focusedTiledPID = previousWindow.flatMap {
            stateCache.floatingWindowIDs.contains($0.windowID) ? nil : $0.ownerPID
        }
        let focusedTile = focusedTiledPID == nil ? nil : previousFocusID
        let candidates = coveredFloaters(in: windows, ignoringTile: focusedTile).filter { pair in
            guard let floater = stateCache.cachedWindows[pair.floater] else { return false }
            guard let focusedTiledPID else { return true }
            return floater.ownerPID != focusedTiledPID
        }
        guard !candidates.isEmpty else { return }

        let frontBefore = frontmostPID()
        if let popup = findPopup(windows, frontBefore) {
            deferForPopup(popup)
            return
        }
        popupRetries = 0
        lastDeferredPopupID = 0

        let frontsApp = focusedTiledPID != nil && frontBefore == focusedTiledPID
        if frontsApp, isMouseDown() { return }
        if frontsApp, deferFrontedRaise() { return }

        let now = self.now()
        var pairs: [RaiseBehindThrottle.Pair] = []
        for pair in candidates {
            if frontsApp {
                throttle.clearUnfrontedCooldown(pair)
                if let cooldown = throttle.cooldown(pair, now: now),
                   cooldown.reason == RaiseBehindThrottle.frontedIneffectiveReason {
                    hyprLog(.debug, .floating, "raise behind cooling: pair=\(pair) reason=\(cooldown.reason) "
                            + "\(String(format: "%.1f", cooldown.remaining))s left")
                } else {
                    pairs.append(pair)
                }
                continue
            }
            switch throttle.decide(pair, now: now) {
            case .raise:
                pairs.append(pair)
            case let .cooldownStarted(reason, duration):
                hyprLog(.notice, .floating, "raise behind cooldown: pair=\(pair) reason=\(reason) for \(Int(duration))s")
            case let .coolingDown(reason, remaining):
                hyprLog(.debug, .floating, "raise behind cooling: pair=\(pair) reason=\(reason) \(String(format: "%.1f", remaining))s left")
            }
        }
        guard !pairs.isEmpty else { return }
        if frontsApp { frontedRaiseBusyUntil = now + Self.frontedRaiseBusy }

        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)

        hyprLog(.notice, .floating, "raise behind: wids=\(pairs.map(\.floater)) under=\(pairs.map(\.tile)) "
                + "focus=\(previousFocusID) front=\(frontBefore.map(String.init) ?? "nil")")
        for pair in pairs {
            guard let w = stateCache.cachedWindows[pair.floater] else { continue }
            suppressions.expectActivation(of: w.ownerPID)
            if frontsApp, w.ownerPID != frontBefore { frontApp(w) }
            let rc = performRaise(w)
            if rc != .success {
                hyprLog(.notice, .floating, "raise behind failed: wid=\(pair.floater) rc=\(rc.rawValue)")
            }
        }
        if frontsApp, let previousWindow { restoreFocusLifting(previousWindow) }

        scheduleAfter(Self.verifyDelay) { [weak self] in
            self?.finishRaise(pairs, frontBefore: frontBefore, frontsApp: frontsApp,
                              rechecks: frontsApp ? Self.frontedRechecks : 0,
                              previousFocusID: previousFocusID,
                              previousFocusGeneration: previousFocusGeneration,
                              previousWindow: previousWindow)
        }
    }

    private func finishRaise(_ pairs: [RaiseBehindThrottle.Pair], frontBefore: pid_t?,
                             frontsApp: Bool, rechecks: Int,
                             previousFocusID: CGWindowID, previousFocusGeneration: UInt64,
                             previousWindow: HyprWindow?) {
        let windows = windowListForZOrder().map(WindowStacking.decode)
        let now = self.now()
        if let windows {
            let focusedTile = previousWindow.flatMap {
                stateCache.floatingWindowIDs.contains($0.windowID) ? nil : previousFocusID
            }
            let stillCovered = Dictionary(coveredFloaters(in: windows, ignoringTile: focusedTile).map { ($0.floater, $0.tile) },
                                          uniquingKeysWith: { first, _ in first })
            if rechecks > 0, pairs.contains(where: { stillCovered[$0.floater] != nil }) {
                scheduleAfter(Self.frontedRecheckDelay) { [weak self] in
                    self?.finishRaise(pairs, frontBefore: frontBefore, frontsApp: frontsApp,
                                      rechecks: rechecks - 1, previousFocusID: previousFocusID,
                                      previousFocusGeneration: previousFocusGeneration,
                                      previousWindow: previousWindow)
                }
                return
            }
            for pair in pairs {
                guard let tile = stillCovered[pair.floater] else {
                    throttle.noteFrontedRaiseLanded(pair)
                    continue
                }
                throttle.noteIneffective(pair, now: now, fronted: frontsApp)
                if frontsApp { retryAfterMiss(pair, now: now) }
                hyprLog(.notice, .floating, "raise behind ineffective: wid=\(pair.floater) still under \(tile) "
                        + "— cooldown \(Int(frontsApp ? throttle.frontedIneffectiveCooldown : throttle.ineffectiveCooldown))s")
            }
        }
        onRestack()

        guard let prev = previousWindow, !stateCache.floatingWindowIDs.contains(prev.windowID) else { return }
        let frontAfter = frontmostPID()
        guard frontBefore == prev.ownerPID, frontAfter != frontBefore else {
            hyprLog(.notice, .floating, "raise behind kept focus: wid=\(previousFocusID) "
                    + "front=\(frontAfter.map(String.init) ?? "nil")")
            return
        }
        guard focusController.lastFocusedID == previousFocusID,
              focusController.generation == previousFocusGeneration,
              stateCache.knownWindowIDs.contains(previousFocusID),
              !stateCache.hiddenWindowIDs.contains(previousFocusID),
              workspaceManager.workspaceFor(previousFocusID) != nil,
              workspaceManager.isWindowVisible(previousFocusID),
              !isMenuTracking(), !isScratchpadVisible() else { return }
        guard let windows else { return }
        if let popup = findPopup(windows, frontAfter) {
            hyprLog(.notice, .floating, "raise behind restore skipped: popup wid=\(popup.windowID) layer=\(popup.layer)")
            return
        }
        hyprLog(.notice, .floating, "raise behind restore: wid=\(previousFocusID) "
                + "(front moved \(frontBefore.map(String.init) ?? "nil") → \(frontAfter.map(String.init) ?? "nil"))")
        restoreFocusLifting(prev)
        updateFocusBorder?(prev)
    }

    func raiseFloatersBeforeFocus(_ target: HyprWindow) {
        guard !repairsSuspended() else { return }
        guard !stateCache.floatingWindowIDs.contains(target.windowID),
              !isScratchpadVisible(), !isMenuTracking(), !isMouseDown(),
              stateCache.floatingWindowIDs.contains(where: workspaceManager.isWindowVisible),
              let windows = windowListForZOrder().map(WindowStacking.decode) else { return }
        let pairs = coveredFloaters(in: windows, ignoringTile: target.windowID).filter {
            stateCache.cachedWindows[$0.floater]?.ownerPID != target.ownerPID
        }
        guard !pairs.isEmpty, findPopup(windows, frontmostPID()) == nil, !deferFrontedRaise() else { return }
        frontedRaiseBusyUntil = now() + Self.frontedRaiseBusy
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        hyprLog(.notice, .floating, "raise before focus: wids=\(pairs.map(\.floater)) "
                + "under=\(pairs.map(\.tile)) focus=\(target.windowID)")
        for pair in pairs {
            guard let w = stateCache.cachedWindows[pair.floater] else { continue }
            suppressions.expectActivation(of: w.ownerPID)
            frontApp(w)
            let rc = performRaise(w)
            if rc != .success {
                hyprLog(.notice, .floating, "raise before focus failed: wid=\(pair.floater) rc=\(rc.rawValue)")
            }
        }
    }

    func liftOverFloaters(_ target: HyprWindow, retrying: Bool = true) {
        guard !repairsSuspended() else { return }
        guard !stateCache.floatingWindowIDs.contains(target.windowID),
              !isScratchpadVisible(), !isMenuTracking(),
              focusController.lastFocusedID == target.windowID else { return }
        let floaters = stateCache.floatingWindowIDs.filter(workspaceManager.isWindowVisible)
        guard !floaters.isEmpty, let windows = windowListForZOrder().map(WindowStacking.decode),
              findPopup(windows, frontmostPID()) == nil else { return }
        let targetFrame = windows.first { $0.windowID == target.windowID }?.bounds
        let over = WindowStacking.floaters(above: target.windowID, among: floaters, in: windows).filter { floater in
            guard let targetFrame, let frame = floater.bounds else { return true }
            return WindowStacking.overlaps(targetFrame, frame)
        }
        guard !over.isEmpty else { return }
        let rc = performRaise(target)
        if rc != .success {
            hyprLog(.notice, .floating, "lift over floaters failed: wid=\(target.windowID) rc=\(rc.rawValue)")
        }
        if retrying {
            scheduleAfter(Self.frontedRecheckDelay) { [weak self] in
                self?.liftOverFloaters(target, retrying: false)
            }
        }
    }

    private func deferFrontedRaise() -> Bool {
        let remaining = frontedRaiseBusyUntil - now()
        if remaining > 0 {
            retryRaiseBehind(after: remaining + 0.02)
            return true
        }
        if secondsSinceLastKey() < Self.typingQuietWindow {
            retryRaiseBehind(after: Self.typingQuietWindow)
            return true
        }
        return false
    }

    private func retryAfterMiss(_ pair: RaiseBehindThrottle.Pair, now: TimeInterval) {
        guard throttle.retriesAfterMiss(pair),
              let rest = throttle.cooldown(pair, now: now)?.remaining else { return }
        retryRaiseBehind(after: rest + 0.05)
    }

    private func retryRaiseBehind(after delay: TimeInterval) {
        guard !raiseRetryPending else { return }
        raiseRetryPending = true
        scheduleAfter(delay) { [weak self] in
            self?.raiseRetryPending = false
            self?.raiseBehind()
        }
    }

    private func deferForPopup(_ popup: StackedWindow) {
        if popup.windowID != lastDeferredPopupID {
            lastDeferredPopupID = popup.windowID
            hyprLog(.notice, .floating, "raise behind deferred: popup wid=\(popup.windowID) "
                    + "pid=\(popup.ownerPID) layer=\(popup.layer)")
        }
        guard !popupRetryPending, popupRetries < Self.popupRetryLimit else { return }
        popupRetryPending = true
        popupRetries += 1
        scheduleAfter(Self.popupRetryDelay) { [weak self] in
            self?.popupRetryPending = false
            self?.raiseBehind()
        }
    }

    func noteManualChoice(_ id: CGWindowID, floating: Bool) {
        if manualChoices[id] != floating {
            hyprLog(.notice, .floating, "manual choice: \(id) \(floating ? "floating" : "tiled") — rules leave it alone")
        }
        manualChoices[id] = floating
    }

    func manualChoice(for id: CGWindowID) -> Bool? { manualChoices[id] }

    func forgetManualChoice(_ id: CGWindowID) {
        manualChoices.removeValue(forKey: id)
    }

    var ruleBook: FloatingRuleBook {
        FloatingRuleBook(rules: floatingRules(), excludedBundleIDs: excludedBundleIDs())
    }

    func floatRule(for window: HyprWindow) -> FloatingRuleVerdict? {
        if manualChoices[window.windowID] == false { return nil }
        guard let verdict = window.floatingVerdict(ruleBook), verdict.floats else { return nil }
        return verdict
    }

    func isNeverTile(_ window: HyprWindow) -> Bool {
        floatRule(for: window) != nil
    }

    static func ruleChangeStep(before: FloatingRuleVerdict?, after: FloatingRuleVerdict?,
                               isFloating: Bool, canTile: Bool) -> FloatingAdmissionPolicy.RuleStep? {
        guard before != after else { return nil }
        if after?.floats == true { return isFloating ? nil : .float }
        guard isFloating, canTile else { return nil }
        if case .tile? = after { return .tile }
        return before?.floats == true ? .tile : nil
    }

    func markRulesApplied() {
        appliedRuleBook = ruleBook
    }

    @discardableResult
    func rulesChanged(windows: [HyprWindow]) -> (floated: [CGWindowID], tiled: [CGWindowID])? {
        guard !isDisplayTransitionPending() else {
            hyprLog(.notice, .floating, "rule change deferred: display transition pending")
            return nil
        }
        let old = appliedRuleBook ?? ruleBook
        appliedRuleBook = ruleBook
        return applyRuleChange(from: old, windows: windows)
    }

    @discardableResult
    func applyRuleChange(from old: FloatingRuleBook, windows: [HyprWindow])
        -> (floated: [CGWindowID], tiled: [CGWindowID]) {
        let new = ruleBook
        guard new != old else { return ([], []) }
        var floated: [HyprWindow] = []
        var tiled: [HyprWindow] = []
        for window in windows {
            let id = window.windowID
            guard stateCache.knownWindowIDs.contains(id), !stateCache.hiddenWindowIDs.contains(id),
                  !window.isQuickLookPanel, !window.isPopUpWindow, manualChoices[id] == nil,
                  let workspace = workspaceManager.workspaceFor(id),
                  !ScratchpadID.isScratchpad(workspace),
                  !(displayManager.screen(for: window).map(workspaceManager.isMonitorDisabled) ?? false)
            else { continue }
            let after = window.floatingVerdict(new)
            let step = Self.ruleChangeStep(
                before: window.floatingVerdict(old), after: after,
                isFloating: stateCache.floatingWindowIDs.contains(id),
                canTile: { FloatingAdmissionPolicy.reason(rule: after, isSizeSettable: isWindowSizeSettable(window),
                                                          isQuickLookPanel: false) == nil }())
            switch step {
            case .float?: floated.append(window)
            case .tile?: tiled.append(window)
            case nil: continue
            }
        }
        guard !floated.isEmpty || !tiled.isEmpty else { return ([], []) }
        hyprLog(.notice, .floating, "rule change: floating \(floated.map(\.windowID).sorted())"
                + " tiling \(tiled.map(\.windowID).sorted())")
        for window in floated + tiled { endMaximize(window) }
        let apply = { [self] in
            for window in floated { floatForRule(window) }
            for window in tiled {
                stateCache.setFloating(false, window: window)
                workspaceManager.clearSavedFloatingFrame(for: window.windowID)
            }
        }
        if let retile { retile(apply) } else { apply() }
        return (floated.map(\.windowID), tiled.map(\.windowID))
    }

    private func endMaximize(_ window: HyprWindow) {
        let id = window.windowID
        if isMaximized(id) {
            forgetMaximized(id)
            if let screen = displayManager.screen(for: window) { onMaximizeEnded(screen) }
        }
        if let location = tilingEngine.maximizeLocation(involving: id) {
            tilingEngine.endMaximize(onWorkspace: location.workspace, screen: location.screen)
        }
    }

    private func floatForRule(_ window: HyprWindow) {
        let id = window.windowID
        stateCache.setFloating(true, window: window)
        guard let workspace = workspaceManager.workspaceFor(id) else { return }
        let original = stateCache.originalFrames[id]
        if let screen = workspaceManager.screenForWorkspace(workspace) {
            if let original, original.isSubstantiallyVisible(on: displayManager.cgRect(for: screen)) {
                window.placeFloating(original, reason: "float rule, original frame",
                                     on: screen, displayManager: displayManager)
            }
            return
        }
        guard let home = workspaceManager.homeScreenForWorkspace(workspace) else { return }
        let usable = displayManager.cgRect(for: home)
        if let original, original.isSubstantiallyVisible(on: usable) {
            workspaceManager.setSavedFloatingFrame(original, for: id)
            return
        }
        let size = original?.size ?? window.cachedFrame?.size ?? CGSize(width: 800, height: 600)
        let centered = CGRect(x: usable.midX - size.width / 2, y: usable.midY - size.height / 2,
                              width: size.width, height: size.height)
        workspaceManager.setSavedFloatingFrame(centered.clamped(into: usable), for: id)
    }

    func shouldAutoFloat(_ window: HyprWindow, excludedBundleIDs: Set<String>,
                         floatingRules: [FloatingRule] = []) -> Bool {
        autoFloatReason(window, excludedBundleIDs: excludedBundleIDs, floatingRules: floatingRules) != nil
    }

    func autoFloatReason(
        _ window: HyprWindow, excludedBundleIDs: Set<String>, floatingRules: [FloatingRule] = []
    ) -> FloatingAdmissionPolicy.Reason? {
        let book = FloatingRuleBook(rules: floatingRules, excludedBundleIDs: excludedBundleIDs)
        let tiledByHand = manualChoices[window.windowID] == false
        let rule = tiledByHand ? nil : window.floatingVerdict(book)
        let filePanel = !tiledByHand && stateCache.filePanelWindowIDs.contains(window.windowID)
        return FloatingAdmissionPolicy.reason(
            rule: rule,
            isSizeSettable: isWindowSizeSettable(window),
            isQuickLookPanel: window.isQuickLookPanel,
            isFilePanel: filePanel,
            isPopUp: !tiledByHand && window.isPopUpWindow
        )
    }

    func coveredFloaters(in windows: [StackedWindow],
                         floatingWindowIDs: Set<CGWindowID>? = nil,
                         tiledPositions: [CGWindowID: CGRect]? = nil,
                         ignoringTile: CGWindowID? = nil) -> [RaiseBehindThrottle.Pair] {
        let floaters = (floatingWindowIDs ?? stateCache.floatingWindowIDs)
            .filter { workspaceManager.isWindowVisible($0) }
        guard !floaters.isEmpty else { return [] }
        let tiles = tiledPositions ?? stateCache.tiledPositions

        var pairs: [RaiseBehindThrottle.Pair] = []
        for (index, entry) in windows.enumerated()
        where floaters.contains(entry.windowID) && WindowStacking.isFloaterLayer(entry.layer) {
            guard let frame = entry.bounds
                    ?? stateCache.cachedWindows[entry.windowID].flatMap(windowFrameForZOrder) else { continue }
            let cover = windows[..<index].first { above in
                guard above.windowID != ignoringTile, above.layer == 0,
                      let rect = above.bounds ?? tiles[above.windowID],
                      tiles[above.windowID] != nil else { return false }
                return WindowStacking.overlaps(rect, frame)
            }
            if let cover {
                pairs.append(RaiseBehindThrottle.Pair(floater: entry.windowID, tile: cover.windowID))
            }
        }
        return pairs
    }

    func floatingWindowsBehindTiled(
        floatingWindowIDs: Set<CGWindowID>,
        tiledPositions: [CGWindowID: CGRect]
    ) -> [CGWindowID] {
        guard let windows = windowListForZOrder().map(WindowStacking.decode) else { return [] }
        return coveredFloaters(in: windows, floatingWindowIDs: floatingWindowIDs,
                               tiledPositions: tiledPositions).map(\.floater)
    }
}
