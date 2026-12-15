import Cocoa

final class WorkspaceOrchestrator {
    private let workspaceManager: WorkspaceManager
    private let tilingEngine: TilingEngine
    private let accessibility: AccessibilityManager
    private let displayManager: DisplayManager
    private let cursorManager: CursorManager
    private let stateCache: WindowStateCache
    private let focusController: FocusStateController
    private let focusBorder: FocusBorder
    private let dimmingOverlay: DimmingOverlay
    private let suppressions: SuppressionRegistry
    private let revalidation: MinimaRevalidation
    var noteAdmission: (TilingEngine.AdmissionResult) -> Void = { _ in }

    var screenUnderCursor: () -> NSScreen? = { NSScreen.main }
    var currentFocusedWindow: () -> HyprWindow? = { nil }
    var actualFocusedWindow: () -> HyprWindow? = { nil }
    var focusTransferredWindow: (HyprWindow) -> Void = { $0.focusWithoutRaise() }
    var modalHolder: (HyprWindow) -> HyprWindow? = { _ in nil }
    var didRevealFloaters: (Set<CGWindowID>) -> Void = { _ in }
    var willParkOutgoing: (Set<CGWindowID>) -> Void = { _ in }
    var willFocusSwitchPick: (HyprWindow) -> Void = { _ in }
    var warpToWindow: (HyprWindow) -> Void = { _ in }
    var warpCursor: (CGPoint) -> Void = { _ in }
    var keepsCursorOnSwitch: () -> Bool = { false }
    var cursorLocation: () -> CGPoint? = { CGEvent(source: nil)?.location }
    private(set) var switchCursorClaim: UserActivationFocus.CursorClaim?
    var transferRejected: ((HyprWindow, String) -> Void)?
    var updateFocusBorder: (HyprWindow) -> Void = { _ in }
    var updatePositionCache: () -> Void = { }
    var tileAllVisibleSpaces: ([HyprWindow]?) -> Void = { _ in }
    var windowsParked: () -> Void = { }
    var allWindows: () -> [HyprWindow] = { [] }
    var retile: (_ prepare: (() -> Void)?, _ completion: (() -> Void)?) -> Void = { _, _ in }
    var onWillSwitch: (_ workspace: Int, _ screen: NSScreen) -> Void = { _, _ in }
    var onDidSwitch: (_ workspace: Int, _ screen: NSScreen) -> Void = { _, _ in }
    var onRevealMissed: () -> Void = { }
    var onFloatersRevealed: (_ windows: [HyprWindow]) -> Void = { _ in }
    var revealRetryWindows: (_ ids: Set<CGWindowID>, _ pid: pid_t) -> [HyprWindow]?
    var unreadableWindowIDs: () -> Set<CGWindowID> = { [] }
    var scheduleRevealRetry: (_ delay: TimeInterval, _ retry: @escaping () -> Void) -> Void = { delay, retry in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
    }
    private var revealRetryPending: Set<CGWindowID> = []
    private var revealRetryAttempt = 0
    private var revealRetryStarted: Date?
    private var revealRetryDue: Date?
    static let revealRetryInterval: TimeInterval = 0.1
    static let revealRetryAttempts = 15
    private var switchesInFlight = 0
    var isSwitchSettled: Bool { switchesInFlight == 0 && revealRetryPending.isEmpty }
    private(set) var departedFocusedFloater: [Int: CGWindowID] = [:]
    private(set) var departedFocusedTile: [Int: CGWindowID] = [:]
    var floatRule: (HyprWindow) -> FloatingRuleVerdict? = { _ in nil }
    var noteManualTile: (CGWindowID) -> Void = { _ in }
    var isScratchpadWindow: (CGWindowID) -> Bool = { _ in false }
    weak var focusBrackets: FocusBrackets?

    init(workspaceManager: WorkspaceManager,
         tilingEngine: TilingEngine,
         accessibility: AccessibilityManager,
         displayManager: DisplayManager,
         cursorManager: CursorManager,
         stateCache: WindowStateCache,
         focusController: FocusStateController,
         focusBorder: FocusBorder,
         dimmingOverlay: DimmingOverlay,
         suppressions: SuppressionRegistry,
         revalidation: MinimaRevalidation) {
        self.revalidation = revalidation
        self.workspaceManager = workspaceManager
        self.tilingEngine = tilingEngine
        self.accessibility = accessibility
        self.displayManager = displayManager
        self.cursorManager = cursorManager
        self.stateCache = stateCache
        self.focusController = focusController
        self.focusBorder = focusBorder
        self.dimmingOverlay = dimmingOverlay
        self.suppressions = suppressions
        self.allWindows = { [weak accessibility] in accessibility?.getAllWindows() ?? [] }
        self.revealRetryWindows = { [weak accessibility] ids, pid in
            accessibility?.revealRetryWindows(ids, ofPID: pid)
        }
        self.unreadableWindowIDs = { [weak accessibility] in accessibility?.unreadableWindowIDs ?? [] }
        self.actualFocusedWindow = { [weak accessibility] in
            accessibility?.getActualFocusedStandardWindow()
        }
        self.warpToWindow = { [weak cursorManager] in cursorManager?.warpToCenter(of: $0) }
        self.warpCursor = { [weak cursorManager] in cursorManager?.warp(to: $0) }
        focusController.onMove = { [weak self] from, to in self?.noteFocusLeft(from, for: to) }
    }

    func moveToNextEmptyWorkspace() {
        guard let focused = actualFocusedWindow(),
              let cached = stateCache.cachedWindows[focused.windowID],
              cached.ownerPID == focused.ownerPID,
              CFEqual(cached.element, focused.element),
              !stateCache.hiddenWindowIDs.contains(focused.windowID),
              !isScratchpadWindow(focused.windowID),
              let sourceWorkspace = workspaceManager.workspaceFor(focused.windowID),
              !ScratchpadID.isScratchpad(sourceWorkspace),
              workspaceManager.isWorkspaceVisible(sourceWorkspace),
              let initialPhysicalScreen = displayManager.screen(for: focused),
              !workspaceManager.isMonitorDisabled(initialPhysicalScreen),
              focused.frame?.isSubstantiallyVisible(
                on: displayManager.cgRect(for: initialPhysicalScreen), threshold: 0.5) == true,
              let home = workspaceManager.homeScreenForWorkspace(sourceWorkspace),
              workspaceManager.screenID(for: home) == workspaceManager.screenID(for: initialPhysicalScreen),
              !focused.isFullscreen else {
            NSSound.beep()
            return
        }
        focused.isFloating = stateCache.floatingWindowIDs.contains(focused.windowID)

        let sourceIDs = workspaceManager.windowIDs(onWorkspace: sourceWorkspace)
        guard sourceIDs.count > 1 else { return }
        if FloatingAdmissionPolicy.reason(rule: nil, isSizeSettable: focused.isResizable) != nil {
            rejectTransfer(focused, message: "This window cannot be tiled")
            return
        }
        let hidden = { self.stateCache.hiddenWindowIDs }
        let destinationOccupants = { (workspace: Int) in
            self.workspaceManager.windowIDs(onWorkspace: workspace).subtracting(hidden())
        }
        guard let destination = workspaceManager.nextEmptyWorkspace(
            after: sourceWorkspace, on: initialPhysicalScreen, ignoring: hidden()
        ) else {
            rejectTransfer(focused, message: "No empty workspace on this display")
            return
        }

        let known = allWindows().reduce(into: [CGWindowID: HyprWindow]()) { $0[$1.windowID] = $1 }
        var sourceWindows: [HyprWindow] = []
        for id in sourceIDs where !stateCache.hiddenWindowIDs.contains(id) {
            guard let window = id == focused.windowID ? focused : (known[id] ?? stateCache.cachedWindows[id]),
                  window.frame != nil else {
                rejectTransfer(focused, message: "Could not verify workspace windows")
                return
            }
            sourceWindows.append(window)
        }

        let initialScreenID = workspaceManager.screenID(for: initialPhysicalScreen)
        let signature = displayManager.refreshedFingerprint()
        guard let physicalScreen = displayManager.screens.first(where: {
            workspaceManager.screenID(for: $0) == initialScreenID
        }), !workspaceManager.isMonitorDisabled(physicalScreen),
        workspaceManager.homeScreenForWorkspace(sourceWorkspace).map({
            workspaceManager.screenID(for: $0) == initialScreenID
        }) == true,
        workspaceManager.workspaceForScreen(physicalScreen) == sourceWorkspace,
        focused.frame?.isSubstantiallyVisible(
            on: displayManager.cgRect(for: physicalScreen), threshold: 0.5) == true else {
            rejectTransfer(focused, message: "Displays changed before the move")
            return
        }
        let wasFloating = stateCache.floatingWindowIDs.contains(focused.windowID)
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.transition)
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        focused.isFloating = false
        let preparedResult = tilingEngine.prepareSoleWindowTransfer(
            focused, sourceWindows: sourceWindows, fromWorkspace: sourceWorkspace,
            toWorkspace: destination, screen: physicalScreen,
            restorationReach: displayManager.cgRect(for: physicalScreen))
        let prepared: TilingEngine.PreparedSoleWindowTransfer
        switch preparedResult {
        case .refusedRestored:
            focused.isFloating = wasFloating
            rejectTransfer(focused, message: "Could not apply the workspace layout")
            return
        case .degraded:
            focused.isFloating = wasFloating
            rejectTransfer(focused, message: "Could not safely restore the window")
            return
        case .prepared(let value):
            prepared = value
        }

        guard signature == displayManager.refreshedFingerprint() else {
            tilingEngine.markWorkspaceGeometryUnverified(
                sourceWorkspace, screen: physicalScreen, windowIDs: sourceIDs)
            focused.isFloating = wasFloating
            rejectTransfer(focused, message: "Displays changed during the move")
            return
        }
        guard destinationOccupants(destination).isEmpty,
              workspaceManager.homeScreenForWorkspace(destination).map({
                  workspaceManager.screenID(for: $0) == workspaceManager.screenID(for: physicalScreen)
              }) == true else {
            if case .degraded = tilingEngine.restorePreparedSoleWindowTransfer(prepared) {
                tilingEngine.markWorkspaceGeometryUnverified(
                    sourceWorkspace, screen: physicalScreen, windowIDs: sourceIDs)
            }
            focused.isFloating = wasFloating
            rejectTransfer(focused, message: "Displays changed during the move")
            return
        }

        let park = workspaceManager.hidePosition()
        let parked = sourceWindows.filter { $0.windowID != focused.windowID }
        if case .degraded = tilingEngine.parkPreparedSourceWindows(
            prepared, excluding: focused.windowID, at: park,
            displayFrames: displayManager.screens.map { displayManager.cgFullRect(for: $0) }) {
            let restoration = tilingEngine.restorePreparedSoleWindowTransfer(
                prepared)
            focused.isFloating = wasFloating
            let message: String
            switch restoration {
            case .restored: message = "Could not hide the current workspace"
            case .degraded:
                tilingEngine.markWorkspaceGeometryUnverified(
                    sourceWorkspace, screen: physicalScreen, windowIDs: sourceIDs)
                message = "Could not safely restore the workspace"
            }
            rejectTransfer(focused, message: message)
            return
        }

        guard signature == displayManager.refreshedFingerprint() else {
            tilingEngine.markWorkspaceGeometryUnverified(
                sourceWorkspace, screen: physicalScreen, windowIDs: sourceIDs)
            focused.isFloating = wasFloating
            rejectTransfer(focused, message: "Displays changed during the move")
            return
        }
        guard workspaceManager.workspaceFor(focused.windowID) == sourceWorkspace,
              workspaceManager.windowIDs(onWorkspace: sourceWorkspace) == sourceIDs,
              destinationOccupants(destination).isEmpty,
              workspaceManager.homeScreenForWorkspace(destination).map({
                  workspaceManager.screenID(for: $0) == initialScreenID
              }) == true,
              tilingEngine.commitPreparedSoleWindowTransfer(prepared) else {
            if case .degraded = tilingEngine.restorePreparedSoleWindowTransfer(prepared) {
                tilingEngine.markWorkspaceGeometryUnverified(
                    sourceWorkspace, screen: physicalScreen, windowIDs: sourceIDs)
            }
            focused.isFloating = wasFloating
            rejectTransfer(focused, message: "The workspace move was superseded")
            return
        }

        revalidation.cancel(focused.windowID, reason: "full workspace move")
        for window in parked where stateCache.floatingWindowIDs.contains(window.windowID) {
            if let original = tilingEngine.capturedFrame(for: window.windowID, in: prepared) {
                workspaceManager.setSavedFloatingFrame(original, for: window.windowID)
            }
        }
        tilingEngine.removeWindowMembershipOnly(focused, fromWorkspace: sourceWorkspace)
        stateCache.floatingWindowIDs.remove(focused.windowID)
        noteManualTile(focused.windowID)
        workspaceManager.clearSavedFloatingFrame(for: focused.windowID)
        if wasFloating, let original = tilingEngine.capturedFrame(for: focused.windowID, in: prepared) {
            stateCache.originalFrames[focused.windowID] = original
        }
        focused.isFloating = false
        workspaceManager.moveWindow(focused.windowID, toWorkspace: destination)
        _ = workspaceManager.switchWorkspace(destination, cursorScreen: physicalScreen)

        onWillSwitch(destination, physicalScreen)
        dimmingOverlay.beginInstantSwitch(incoming: [focused.windowID],
                                          outgoing: sourceIDs.subtracting([focused.windowID]))
        focusBorder.beginInstantSwitch(outgoing: sourceIDs.subtracting([focused.windowID]))
        defer { dimmingOverlay.endInstantSwitch(); focusBorder.endInstantSwitch() }
        for window in parked { focusBorder.dropFloatingBorder(for: window.windowID) }
        willParkOutgoing(Set(parked.map(\.windowID)))
        CATransaction.flush()

        focusTransferredWindow(focused)
        warpToWindow(focused)
        focusController.recordFocus(focused.windowID, reason: "moveToNextEmptyWorkspace")
        stateCache.cachedWindows[focused.windowID] = focused
        updatePositionCache()
        updateFocusBorder(focused)
        NotificationCenter.default.post(name: .osXLandWorkspaceChanged, object: nil)
        onDidSwitch(destination, physicalScreen)
    }

    private func noteDepartedFocus(hiding: Set<CGWindowID>) {
        let focused = focusController.lastFocusedID
        guard focused != 0, hiding.contains(focused),
              let workspace = workspaceManager.workspaceFor(focused) else { return }
        rememberDepartedFocus(focused, on: workspace)
    }

    func noteFocusLeft(_ from: CGWindowID, for to: CGWindowID) {
        guard from != 0, to != 0, let workspace = workspaceManager.workspaceFor(from),
              !ScratchpadID.isScratchpad(workspace),
              workspaceManager.workspaceFor(to) != workspace else { return }
        rememberDepartedFocus(from, on: workspace)
    }

    private func rememberDepartedFocus(_ id: CGWindowID, on workspace: Int) {
        if stateCache.floatingWindowIDs.contains(id) {
            departedFocusedFloater[workspace] = id
            departedFocusedTile.removeValue(forKey: workspace)
        } else {
            departedFocusedFloater.removeValue(forKey: workspace)
            departedFocusedTile[workspace] = id
        }
    }

    private func takeDepartedFocus(_ number: Int, among windows: [HyprWindow])
        -> (floater: HyprWindow?, tile: HyprWindow?) {
        let floater = departedFocusedFloater.removeValue(forKey: number).flatMap { id in
            windows.first { $0.windowID == id && stateCache.floatingWindowIDs.contains(id)
                && workspaceManager.savedFloatingFrame(for: id) == nil }
        }
        let tile = departedFocusedTile.removeValue(forKey: number).flatMap { id in
            windows.first { $0.windowID == id && !stateCache.floatingWindowIDs.contains(id) }
        }
        return (floater, tile)
    }

    private func rejectTransfer(_ window: HyprWindow, message: String) {
        if let transferRejected {
            transferRejected(window, message)
            return
        }
        NSSound.beep()
        if let frame = window.frame {
            focusBorder.flashError(around: frame, windowID: window.windowID,
                                   message: message)
        }
    }

    func switchWorkspace(_ number: Int, preferredWindowID: CGWindowID? = nil,
                         preferredFrame: CGRect? = nil, activatedPID: pid_t? = nil) {
        guard let currentScreen = screenUnderCursor() else {
            hyprLog(.notice, .workspace, "switch to \(number) skipped: no screens")
            return
        }
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.transition,
                              source: .workspaceSwitch)
        switchCursorClaim = nil
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        switchesInFlight += 1
        defer { switchesInFlight -= 1 }

        onWillSwitch(number, workspaceManager.homeScreenForWorkspace(number) ?? currentScreen)

        let switchStart = Date()
        let allWindows = self.allWindows()
        let walkMS = Self.ms(since: switchStart)
        let result = workspaceManager.switchWorkspace(number, cursorScreen: currentScreen)
        if !result.alreadyVisible { didRevealFloaters(result.toShow) }
        let maximizedHere = tilingEngine.maximizedWindowID(onWorkspace: number)

        func land(on pick: HyprWindow, reason: String) {
            let best = modalHolder(pick) ?? pick
            var decision = UserActivationFocus.SwitchKey.focusPick
            if let pid = activatedPID {
                let readStart = Date()
                let key = accessibility.focusedWindowID(ofPID: pid)
                let listed = key.flatMap { id in WindowStacking.onScreen()?.first { $0.windowID == id } }
                decision = UserActivationFocus.switchKey(
                    pick: pick.windowID, best: best.windowID, keyWindowID: key,
                    workspaceOf: workspaceManager.workspaceFor,
                    isWorkspaceVisible: workspaceManager.isWorkspaceVisible,
                    isOnScreen: { _ in listed?.isVisible ?? false })
                let seen = listed.map { "listed, alpha \($0.alpha)" } ?? "not listed on screen"
                hyprLog(.notice, .focus, "switch: ws\(number) for the activation of pid=\(pid): its key window "
                        + "\(key.map(String.init) ?? "nil") (\(seen), ws \(key.flatMap(workspaceManager.workspaceFor).map(String.init) ?? "none"), "
                        + "read in \(Self.ms(since: readStart))ms) — pick \(best.windowID): \(decision)")
            }
            var keptWindow: HyprWindow?
            switch decision {
            case .focusPick:
                willFocusSwitchPick(best)
                best.focus()
            case .pickAlreadyKey:
                break
            case .keep(let kept):
                keptWindow = allWindows.first { $0.windowID == kept } ?? stateCache.cachedWindows[kept]
                if keptWindow == nil {
                    hyprLog(.notice, .focus, "switch: ws\(number) kept key window \(kept) not admitted yet")
                }
            }
            let plan = UserActivationFocus.switchWarp(decision, best: best.windowID,
                                                      preferredWindowID: preferredWindowID,
                                                      keptAdmitted: keptWindow.map { workspaceManager.workspaceFor($0.windowID) != nil } ?? false,
                                                      keepsCursor: keepsCursorOnSwitch())
            let onto = plan.windowID.flatMap { id in [best, keptWindow].compactMap { $0 }.first { $0.windowID == id } } ?? best
            let target = onto.windowID
            let point = warp(plan, onto: onto,
                             placedFrame: target == preferredWindowID ? preferredFrame : nil,
                             workspace: number, screen: result.screen, cursorScreen: currentScreen)
            if let pid = activatedPID {
                switchCursorClaim = point.map { .init(pid: pid, windowID: target, point: $0) }
                hyprLog(.notice, .focus, "switch: ws\(number) cursor for the activation of pid=\(pid): \(plan)"
                        + (point.map { " at (\(Int($0.x)),\(Int($0.y))), a window it makes key next takes it" } ?? ", no warp onto a window"))
            }
            let recorded = keptWindow ?? best
            focusController.recordFocus(recorded.windowID, reason: keptWindow == nil ? reason : "\(reason)-kept-key")
            updateFocusBorder(recorded)
        }

        if result.alreadyVisible {
            let visibleWindows = allWindows.filter { result.toShow.contains($0.windowID) }
            let focusedHere = visibleWindows.first { $0.windowID == focusController.lastFocusedID }
            let departed = focusedHere == nil ? takeDepartedFocus(number, among: visibleWindows) : (floater: nil, tile: nil)
            if let pick = visibleWindows.first(where: { $0.windowID == preferredWindowID })
                ?? departed.floater
                ?? visibleWindows.first(where: { $0.windowID == maximizedHere })
                ?? focusedHere
                ?? departed.tile
                ?? visibleWindows.first(where: { !stateCache.floatingWindowIDs.contains($0.windowID) })
                ?? visibleWindows.first {
                land(on: pick, reason: "switchWorkspace-already-visible")
            } else {
                warpToEmptyScreen(result.screen, cursorScreen: currentScreen)
                focusBorder.hide(); dimmingOverlay.hideAll()
            }
            NotificationCenter.default.post(name: .osXLandWorkspaceChanged, object: nil)
            onDidSwitch(number, result.screen)
            return
        }

        noteDepartedFocus(hiding: result.toHide)
        var droppedChrome = false
        if let brackets = focusBrackets, let tracked = brackets.trackedWindowID,
           result.toHide.contains(tracked) {
            brackets.hide(fade: false)
            droppedChrome = true
        }
        if let tracked = focusBorder.trackedWindowID, result.toHide.contains(tracked) {
            focusBorder.hide(fade: false)
            droppedChrome = true
        }
        if droppedChrome { CATransaction.flush() }

        dimmingOverlay.beginInstantSwitch(incoming: result.toShow, outgoing: result.toHide)
        focusBorder.beginInstantSwitch(outgoing: result.toHide)
        defer { dimmingOverlay.endInstantSwitch(); focusBorder.endInstantSwitch() }

        let revealFirst = !result.toShow.subtracting(stateCache.hiddenWindowIDs).isEmpty
        var parkStart = Date(), parkEnd = parkStart
        let outgoing = result.toHide.compactMap { wid in
            allWindows.first(where: { $0.windowID == wid }) ?? stateCache.cachedWindows[wid]
        }
        func parkOutgoing() {
            for w in outgoing { focusBorder.dropFloatingBorder(for: w.windowID) }
            willParkOutgoing(result.toHide)
            CATransaction.flush()
            parkStart = Date()
            for w in outgoing {
                if stateCache.floatingWindowIDs.contains(w.windowID) { workspaceManager.saveFloatingFrame(w) }
                workspaceManager.hideInCorner(w, on: result.screen)
                focusBorder.dropFloatingBorder(for: w.windowID)
            }
            parkEnd = Date()
            windowsParked()
        }
        if !revealFirst { parkOutgoing() }

        var unrevealed: [CGWindowID] = []
        for wid in result.toShow where stateCache.floatingWindowIDs.contains(wid) {
            if let w = allWindows.first(where: { $0.windowID == wid }) ?? stateCache.cachedWindows[wid] {
                workspaceManager.restoreFloatingFrame(w)
            } else if workspaceManager.savedFloatingFrame(for: wid) != nil, !isGhost(wid) {
                unrevealed.append(wid)
            }
        }
        if !unrevealed.isEmpty {
            hyprLog(.notice, .lifecycle, "switch: \(unrevealed.count) floater(s) to reveal not readable: \(unrevealed.sorted()), retrying their app, repair poll requested")
            onRevealMissed()
            retryReveal(unrevealed)
        }

        let tileStart = Date()
        tileAllVisibleSpaces(allWindows)
        let tileEnd = Date()
        let tileMS = Self.ms(since: tileStart)
        if revealFirst { parkOutgoing() }

        let heldTiles = tilingEngine.heldMembers(onWorkspace: number)
            .intersection(unreadableWindowIDs())
            .subtracting(stateCache.floatingWindowIDs)
            .subtracting(stateCache.hiddenWindowIDs)
        if !heldTiles.isEmpty {
            hyprLog(.notice, .lifecycle, "switch: \(heldTiles.count) tile(s) held on ws\(number), their app did not answer: \(heldTiles.sorted()), retrying their app, repair poll requested")
            onRevealMissed()
            retryReveal(heldTiles.sorted())
        }

        let newWorkspaceWindows = allWindows.filter { result.toShow.contains($0.windowID) }
        let preferred = newWorkspaceWindows.first { $0.windowID == preferredWindowID }
        let departed = takeDepartedFocus(number, among: newWorkspaceWindows)
        let maximized = newWorkspaceWindows.first { $0.windowID == maximizedHere }
        let tiled = newWorkspaceWindows.first { !stateCache.floatingWindowIDs.contains($0.windowID) }
        if let pick = preferred ?? departed.floater ?? maximized ?? departed.tile ?? tiled ?? newWorkspaceWindows.first {
            land(on: pick, reason: "switchWorkspace-after-show")
        } else {
            warpToEmptyScreen(result.screen, cursorScreen: currentScreen)
            focusBorder.hide(); dimmingOverlay.hideImmediately()
        }

        NotificationCenter.default.post(name: .osXLandWorkspaceChanged, object: nil)
        onDidSwitch(number, result.screen)
        let totalMS = Self.ms(since: switchStart)
        let at = { (date: Date) in Self.ms(between: switchStart, and: date) }
        let phases = "park \(result.toHide.count) \(at(parkStart))-\(at(parkEnd))ms, "
            + "retile \(at(tileStart))-\(at(tileEnd))ms"
        if totalMS > Self.slowSwitchMS {
            hyprLog(.notice, .lifecycle, "switch: ws\(number) took \(totalMS)ms (walk \(walkMS)ms, retile \(tileMS)ms, focus and rest \(totalMS - walkMS - tileMS)ms; \(phases))")
        } else {
            hyprLog(.debug, .lifecycle, "switch: ws\(number) took \(totalMS)ms (walk \(walkMS)ms, retile \(tileMS)ms, focus and rest \(totalMS - walkMS - tileMS)ms; \(phases))")
        }
    }

    static let slowSwitchMS = 250

    private func isGhost(_ id: CGWindowID) -> Bool {
        stateCache.hiddenWindowIDs.contains(id) && !stateCache.reservedHiddenWindowIDs.contains(id)
    }

    func retryReveal(_ ids: [CGWindowID]) {
        let starting = revealRetryPending.isEmpty
        revealRetryPending.formUnion(ids)
        revealRetryAttempt = 0
        revealRetryStarted = Date()
        if starting { scheduleNextRevealRetry() }
    }

    private func scheduleNextRevealRetry() {
        revealRetryDue = Date().addingTimeInterval(Self.revealRetryInterval)
        scheduleRevealRetry(Self.revealRetryInterval) { [weak self] in self?.attemptReveal() }
    }

    private var msSinceRetryStarted: Int { revealRetryStarted.map(Self.ms(since:)) ?? 0 }

    private static func ms(since start: Date) -> Int {
        ms(between: start, and: Date())
    }

    private static func ms(between start: Date, and end: Date) -> Int {
        Int((end.timeIntervalSince(start) * 1000).rounded())
    }

    private func attemptReveal() {
        revealRetryPending = revealRetryPending.filter { id in
            guard let ws = workspaceManager.workspaceFor(id), workspaceManager.isWorkspaceVisible(ws) else { return false }
            if stateCache.floatingWindowIDs.contains(id) {
                return workspaceManager.savedFloatingFrame(for: id) != nil
            }
            return !stateCache.hiddenWindowIDs.contains(id)
                && tilingEngine.heldMembers(onWorkspace: ws).contains(id)
        }
        guard !revealRetryPending.isEmpty else { return }
        revealRetryAttempt += 1
        let late = revealRetryDue.map(Self.ms(since:)) ?? 0
        let byApp = Dictionary(grouping: revealRetryPending) { stateCache.windowOwners[$0] }
        var revealed: [HyprWindow] = []
        defer { if !revealed.isEmpty { onFloatersRevealed(revealed) } }
        var listedTiles: [CGWindowID: Int] = [:]
        for (pid, ids) in byApp {
            guard let pid else { continue }
            let readStart = Date()
            guard let windows = revealRetryWindows(Set(ids), pid) else {
                hyprLog(.notice, .lifecycle, "reveal retry: attempt \(revealRetryAttempt) ran \(late)ms late, pid \(pid) list read failed in \(Self.ms(since: readStart))ms for \(ids.sorted())")
                continue
            }
            let readMS = Self.ms(since: readStart)
            for w in windows where !stateCache.floatingWindowIDs.contains(w.windowID) {
                listedTiles[w.windowID] = readMS
            }
            for w in windows where stateCache.floatingWindowIDs.contains(w.windowID) {
                let restoreStart = Date()
                workspaceManager.restoreFloatingFrame(w)
                revealed.append(w)
                revealRetryPending.remove(w.windowID)
                hyprLog(.notice, .lifecycle, "reveal retry: \(w.windowID) readable on attempt \(revealRetryAttempt), restored its saved frame"
                        + " (ran \(late)ms late, list read \(readMS)ms, restore \(Self.ms(since: restoreStart))ms)")
            }
        }
        if !listedTiles.isEmpty { revealHeldTiles(listedTiles, late: late) }
        guard !revealRetryPending.isEmpty else { return }
        guard revealRetryAttempt < Self.revealRetryAttempts else {
            hyprLog(.notice, .lifecycle, "reveal retry: \(revealRetryPending.sorted()) still not readable after \(revealRetryAttempt) attempts"
                    + " (\(msSinceRetryStarted)ms after the switch), left to the repair poll, poll requested")
            revealRetryPending.removeAll()
            onRevealMissed()
            return
        }
        scheduleNextRevealRetry()
    }

    private func revealHeldTiles(_ listed: [CGWindowID: Int], late: Int) {
        let walkStart = Date()
        let walk = allWindows()
        let walkMS = Self.ms(since: walkStart)
        let read = Set(walk.map(\.windowID))
        let back = Set(listed.keys).intersection(read)
        for id in Set(listed.keys).subtracting(back).sorted() {
            hyprLog(.notice, .lifecycle, "reveal retry: tile \(id) listed on attempt \(revealRetryAttempt) but the walk did not read it"
                    + " (ran \(late)ms late, list read \(listed[id] ?? 0)ms, walk \(walkMS)ms), asking again")
        }
        guard !back.isEmpty else { return }
        _ = tilingEngine.releaseHeldWindows(readable: read)
        let tileStart = Date()
        tileAllVisibleSpaces(walk)
        let tileEnd = Date()
        let tileMS = Self.ms(since: tileStart)
        revealRetryPending.subtract(back)
        for id in back.sorted() {
            hyprLog(.notice, .lifecycle, "reveal retry: tile \(id) readable on attempt \(revealRetryAttempt), retiled \(msSinceRetryStarted)ms after the switch"
                    + " (ran \(late)ms late, list read \(listed[id] ?? 0)ms, walk \(walkMS)ms, retile \(tileMS)ms)")
        }
    }

    func repairUnrevealedFloaters(_ allWindows: [HyprWindow]) {
        var revealed: [HyprWindow] = []
        defer { if !revealed.isEmpty { onFloatersRevealed(revealed) } }
        for w in allWindows where stateCache.floatingWindowIDs.contains(w.windowID) {
            guard let ws = workspaceManager.workspaceFor(w.windowID),
                  !ScratchpadID.isScratchpad(ws),
                  workspaceManager.isWorkspaceVisible(ws),
                  workspaceManager.savedFloatingFrame(for: w.windowID) != nil
            else { continue }
            if let frame = w.frame, displayManager.screens.contains(where: { screen in
                frame.isSubstantiallyVisible(on: displayManager.cgRect(for: screen))
            }) { continue }
            hyprLog(.notice, .lifecycle, "reveal repair: '\(w.title ?? "?")' (\(w.windowID)) on visible ws\(ws) still parked, restoring its saved frame")
            workspaceManager.restoreFloatingFrame(w)
            revealed.append(w)
        }
    }

    private func warp(_ plan: UserActivationFocus.SwitchWarp, onto window: HyprWindow,
                      placedFrame: CGRect?, workspace: Int, screen: NSScreen,
                      cursorScreen: NSScreen) -> CGPoint? {
        switch plan {
        case .follow:
            let point = followPoint(for: window, workspace: workspace, screen: screen,
                                    placedFrame: placedFrame)
            warpCursor(point)
            return point
        case .center:
            guard let center = window.onScreenCenter else { return nil }
            warpCursor(center)
            return center
        case .screenOnly:
            warpToScreenCenterIfElsewhere(screen, cursorScreen: cursorScreen)
            return nil
        }
    }

    func followNewKeyWindow(_ window: HyprWindow, frame: CGRect?, reason: String) {
        guard let claim = switchCursorClaim else { return }
        let cursor = cursorLocation()
        let decision = UserActivationFocus.newKeyCursor(claim: claim, windowID: window.windowID,
                                                        pid: window.ownerPID, cursor: cursor, frame: frame)
        if claim.pid == window.ownerPID { switchCursorClaim = nil }
        let at = cursor.map { "(\(Int($0.x)),\(Int($0.y)))" } ?? "nil"
        switch decision {
        case .warp(let point):
            warpCursor(point)
            hyprLog(.notice, .focus, "\(reason) \(window.windowID) of pid=\(window.ownerPID): cursor \(at) → "
                    + "(\(Int(point.x)),\(Int(point.y))), off \(claim.windowID) where the switch put it")
        case .leave(let why):
            hyprLog(.notice, .focus, "\(reason) \(window.windowID) of pid=\(window.ownerPID): cursor stays at \(at): \(why)")
        }
    }

    func noteAppActivated(pid: pid_t) {
        guard let claim = switchCursorClaim, claim.pid != pid else { return }
        switchCursorClaim = nil
        hyprLog(.notice, .focus, "switch cursor claim for pid=\(claim.pid) dropped: pid=\(pid) activated")
    }

    private func warpToEmptyScreen(_ screen: NSScreen, cursorScreen: NSScreen) {
        if keepsCursorOnSwitch() {
            warpToScreenCenterIfElsewhere(screen, cursorScreen: cursorScreen)
        } else {
            let rect = displayManager.cgRect(for: screen)
            warpCursor(CGPoint(x: rect.midX, y: rect.midY))
        }
    }

    private func warpToScreenCenterIfElsewhere(_ screen: NSScreen, cursorScreen: NSScreen) {
        guard workspaceManager.screenID(for: screen) != workspaceManager.screenID(for: cursorScreen) else { return }
        let rect = displayManager.cgRect(for: screen)
        warpCursor(CGPoint(x: rect.midX, y: rect.midY))
    }

    func moveToWorkspace(_ number: Int, follow: Bool = false) {
        guard Constants.workspaceRange.contains(number) else {
            hyprLog(.notice, .workspace, "moveToWorkspace(\(number)): no such workspace — ignored")
            NSSound.beep()
            return
        }
        guard let focused = currentFocusedWindow() else { return }
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.transition)
        tilingEngine.primeMinimumSizes([focused])
        guard let screen = displayManager.screen(for: focused) ?? displayManager.screens.first else { return }

        let onDisabledMonitor = workspaceManager.isMonitorDisabled(screen)

        let currentWorkspace = onDisabledMonitor ? nil : Optional(workspaceManager.workspaceForScreen(screen))

        if let cw = currentWorkspace, number == cw {
            hyprLog(.debug, .workspace, "window already on workspace \(number)")
            return
        }

        let isFloating = stateCache.floatingWindowIDs.contains(focused.windowID)

        hyprLog(.notice, .workspace, "moveToWorkspace(\(number)): '\(focused.title ?? "?")' (\(focused.windowID)) floating=\(isFloating) follow=\(follow) currentWs=\(currentWorkspace.map(String.init) ?? "nil") srcScreen=\(screen.localizedName)")

        let isNeverTile = floatRule(focused) != nil
        let willTile = ((onDisabledMonitor && !isNeverTile) || !isFloating) && !focused.isQuickLookPanel

        let targetScreen = workspaceManager.homeScreenForWorkspace(number) ?? screen
        let targetVisible = workspaceManager.screenForWorkspace(number) != nil

        revalidation.cancel(focused.windowID, reason: "moved again")

        var decision = MinimaRevalidation.Decision.admit
        if willTile {
            let outlook = tilingEngine.admissionOutlook(focused, onWorkspace: number, screen: targetScreen)
            decision = MinimaRevalidation.decide(outlook, destinationVisible: targetVisible)
            if decision == .refuse {
                hyprLog(.notice, .workspace, "workspace \(number) can't fit \(focused.windowID)"
                        + " on \(targetScreen.localizedName) — rejected move")
                NSSound.beep()
                if let frame = focused.frame {
                    focusBorder.flashError(around: frame, windowID: focused.windowID,
                                           message: "Won't fit on workspace \(number)")
                }
                return
            }

            if workspaceManager.screenForWorkspace(number) == nil {
                let excluded = ActionDispatcher.admissionExclusions(
                    floatingWindowIDs: stateCache.floatingWindowIDs,
                    hiddenWindowIDs: stateCache.hiddenWindowIDs,
                    reservedHiddenWindowIDs: stateCache.reservedHiddenWindowIDs)
                let tiledCount = workspaceManager.windowIDs(onWorkspace: number)
                    .subtracting(excluded).count
                let maxDepth = tilingEngine.maxDepth(for: targetScreen)
                let maxWindows = RetileAllPlanner.workspaceCapacity(maxDepth: maxDepth)
                if tiledCount >= maxWindows {
                    hyprLog(.notice, .workspace, "workspace \(number) full: incoming=\(focused.windowID)"
                            + " tiled=\(tiledCount) max=\(maxWindows) axis=count source=structural"
                            + " — rejected move")
                    NSSound.beep()
                    if let frame = focused.frame {
                        focusBorder.flashError(around: frame, windowID: focused.windowID,
                                               message: UserConfig.workspaceDisplayName(
                                                number, names: UserConfig.shared.workspaceNames) + " is full")
                    }
                    return
                }
            }
        }

        switch decision {
        case .revalidateHere:
            guard revalidateVisibleDestination(focused, workspace: number, screen: targetScreen,
                                               from: screen) else {
                hyprLog(.notice, .workspace, "moveToWorkspace(\(number)): revalidation refused"
                        + " incoming=\(focused.windowID) — \(focused.windowID) stays on"
                        + " ws\(currentWorkspace.map(String.init) ?? "none")")
                NSSound.beep()
                if let frame = focused.frame {
                    focusBorder.flashError(around: frame, windowID: focused.windowID,
                                           message: "Won't fit on workspace \(number)")
                }
                return
            }
        case .parkForReveal:
            revalidation.park(focused.windowID, toWorkspace: number, screen: targetScreen,
                              sourceWorkspace: currentWorkspace, sourceScreen: screen)
        case .admit, .refuse:
            break
        }

        if onDisabledMonitor && isFloating && willTile {
            stateCache.setFloating(false, window: focused)
            hyprLog(.debug, .workspace, "unfloating '\(focused.title ?? "?")' from disabled monitor → workspace \(number)")
        }

        if follow && !targetVisible {
            if !isFloating, let cw = currentWorkspace {
                tilingEngine.removeWindowMembershipOnly(focused, fromWorkspace: cw)
            }
            workspaceManager.moveWindow(focused.windowID, toWorkspace: number)
            let carried = willTile ? nil : carryFloaterToScreen(focused, targetScreen)
            hyprLog(.notice, .workspace, "moveToWorkspace(\(number)): following '\(focused.title ?? "?")' (\(focused.windowID)) to \(targetScreen.localizedName) tiled=\(willTile)")
            switchWorkspace(number, preferredWindowID: focused.windowID, preferredFrame: carried)
            return
        }

        var carriedFrame: CGRect?

        retile({ [self] in
            if !isFloating, let cw = currentWorkspace {
                tilingEngine.removeWindowMembershipOnly(focused, fromWorkspace: cw)
            }

            workspaceManager.moveWindow(focused.windowID, toWorkspace: number)

            if targetVisible {
                hyprLog(.notice, .workspace, "moveToWorkspace(\(number)): target visible — placing '\(focused.title ?? "?")' (\(focused.windowID)) on \(targetScreen.localizedName) tiled=\(willTile)")
                if !willTile {
                    carriedFrame = carryFloaterToScreen(focused, targetScreen)
                }
            } else {
                if isFloating && !onDisabledMonitor {
                    workspaceManager.saveFloatingFrame(focused)
                } else if isFloating && isNeverTile, let frame = focused.frame {
                    workspaceManager.setSavedFloatingFrame(
                        Self.carriedFloaterFrame(frame, from: displayManager.cgRect(for: screen),
                                                 to: displayManager.cgRect(for: targetScreen)),
                        for: focused.windowID)
                }
                hyprLog(.notice, .workspace, "moveToWorkspace(\(number)): parking '\(focused.title ?? "?")' (\(focused.windowID)) homeScreen=\(targetScreen.localizedName) at \(workspaceManager.hidePosition())")
                workspaceManager.hideInCorner(focused, on: targetScreen)
            }
        }, { [self] in
            if targetVisible {
                focused.focusWithoutRaise()
                warpCursor(followPoint(for: focused, workspace: number, screen: targetScreen,
                                       placedFrame: carriedFrame))
                focusController.recordFocus(focused.windowID, reason: "moveToWorkspace-follow")
                updateFocusBorder(focused)
            } else {
                refocusAfterMove(on: screen, excluding: focused.windowID)
            }
            NotificationCenter.default.post(name: .osXLandWorkspaceChanged, object: nil)
        })
    }

    private func revalidateVisibleDestination(_ window: HyprWindow, workspace: Int,
                                              screen: NSScreen, from sourceScreen: NSScreen) -> Bool {
        let all = allWindows()
        stateCache.stampFloating(all)
        let assigned = workspaceManager.windowIDs(onWorkspace: workspace)
        var windows = all.filter {
            assigned.contains($0.windowID) && $0.windowID != window.windowID && !$0.isFloating
        }
        let incoming = all.first { $0.windowID == window.windowID } ?? window
        let wasFloating = incoming.isFloating
        incoming.isFloating = false
        windows.append(incoming)

        let result = tilingEngine.revalidateAdmission(
            windows, incoming: [window.windowID], onWorkspace: workspace, screen: screen,
            restorationReach: displayManager.cgRect(for: sourceScreen))
        guard result.publishedIDs.contains(window.windowID) else {
            incoming.isFloating = wasFloating
            return false
        }
        return true
    }

    @discardableResult
    private func carryFloaterToScreen(_ window: HyprWindow, _ screen: NSScreen) -> CGRect? {
        guard let frame = window.frame else { return nil }
        let targetRect = displayManager.cgRect(for: screen)
        if frame.isSubstantiallyVisible(on: targetRect, threshold: 0.5) { return frame }

        let sourceScreen = displayManager.screen(for: window) ?? screen
        let carried = window.placeFloating(
            Self.carriedFloaterFrame(frame, from: displayManager.cgRect(for: sourceScreen), to: targetRect),
            reason: "carry to another screen", on: screen, from: frame, displayManager: displayManager)
        return carried
    }

    static func carriedFloaterFrame(_ frame: CGRect, from sourceRect: CGRect, to targetRect: CGRect) -> CGRect {
        if frame.isSubstantiallyVisible(on: targetRect, threshold: 0.5) { return frame }
        let relX = sourceRect.width > 0 ? (frame.midX - sourceRect.minX) / sourceRect.width : 0.5
        let relY = sourceRect.height > 0 ? (frame.midY - sourceRect.minY) / sourceRect.height : 0.5
        let size = CGSize(width: min(frame.width, targetRect.width),
                          height: min(frame.height, targetRect.height))
        var origin = CGPoint(x: targetRect.minX + relX * targetRect.width - size.width / 2,
                             y: targetRect.minY + relY * targetRect.height - size.height / 2)
        origin.x = max(targetRect.minX, min(origin.x, targetRect.maxX - size.width))
        origin.y = max(targetRect.minY, min(origin.y, targetRect.maxY - size.height))
        return CGRect(origin: origin, size: size)
    }

    func placePinnedFloater(_ window: HyprWindow, onWorkspace workspace: Int, fromWorkspace source: Int?) {
        guard let home = workspaceManager.homeScreenForWorkspace(workspace) else { return }
        let id = window.windowID
        let parked = source.map { !workspaceManager.isWorkspaceVisible($0) } ?? false
        let start = parked ? workspaceManager.savedFloatingFrame(for: id) : window.frame
        let targetVisible = workspaceManager.isWorkspaceVisible(workspace)
        hyprLog(.notice, .workspace, "window rule: floater '\(window.title ?? "?")' (\(id)) → ws\(workspace)"
                + " visible=\(targetVisible) parked=\(parked)")
        guard let start else {
            if !targetVisible { workspaceManager.hideInCorner(window, on: home) }
            return
        }
        let sourceRect = displayManager.screen(at: CGPoint(x: start.midX, y: start.midY))
            .map(displayManager.cgRect(for:)) ?? displayManager.cgRect(for: home)
        let carried = Self.carriedFloaterFrame(start, from: sourceRect, to: displayManager.cgRect(for: home))
        if targetVisible {
            workspaceManager.clearSavedFloatingFrame(for: id)
            window.placeFloating(carried, reason: "window rule", on: home, from: start,
                                 displayManager: displayManager)
        } else {
            workspaceManager.setSavedFloatingFrame(carried, for: id)
            workspaceManager.hideInCorner(window, on: home)
        }
    }

    private func followPoint(for window: HyprWindow, workspace: Int, screen: NSScreen,
                             placedFrame: CGRect? = nil) -> CGPoint {
        let rect = displayManager.cgRect(for: screen)
        let candidates: [(String, () -> CGRect?)] = [
            ("slot", { self.tilingEngine.intendedRect(for: window.windowID, onWorkspace: workspace, screen: screen) }),
            ("placed frame", { placedFrame }),
            ("live frame", { window.frame }),
        ]
        let (point, source) = Self.followPoint(in: rect, candidates: candidates)
        hyprLog(.notice, .workspace, "follow warp: \(window.windowID) → ws\(workspace)"
                + " \(screen.localizedName) at (\(Int(point.x)),\(Int(point.y))) from \(source)")
        return point
    }

    static func followPoint(in rect: CGRect,
                            candidates: [(String, () -> CGRect?)]) -> (CGPoint, String) {
        for (name, read) in candidates {
            guard let frame = read() else { continue }
            let mid = CGPoint(x: frame.midX, y: frame.midY)
            if rect.contains(mid) { return (mid, name) }
        }
        return (CGPoint(x: rect.midX, y: rect.midY), "screen middle")
    }

    private func refocusAfterMove(on screen: NSScreen, excluding movedID: CGWindowID) {
        guard !workspaceManager.isMonitorDisabled(screen) else { return }
        let ws = workspaceManager.workspaceForScreen(screen)
        let remaining = workspaceManager.windowIDs(onWorkspace: ws)
            .subtracting(stateCache.hiddenWindowIDs)
            .subtracting([movedID])
            .filter { stateCache.cachedWindows[$0] != nil }
            .sorted()
        let pick = remaining.first { !stateCache.floatingWindowIDs.contains($0) } ?? remaining.first
        guard let wid = pick, let w = stateCache.cachedWindows[wid] else {
            focusBorder.hide(); dimmingOverlay.hideAll()
            return
        }
        w.focusWithoutRaise()
        focusController.recordFocus(wid, reason: "moveToWorkspace-refocus")
        updateFocusBorder(w)
    }

    struct BatchMoveResult {
        enum Refusal: Equatable {
            case sourceMonitorDisabled
            case destinationMonitorDisabled
            case scratchpad
            case full(tiled: Int, capacity: Int)
            case wontFit
            case sizingRefused
        }

        var moved: [CGWindowID: Int] = [:]
        var refused: [CGWindowID: Refusal] = [:]

        var isComplete: Bool { refused.isEmpty }
    }

    private struct PlannedMove {
        let window: HyprWindow
        let source: Int?
        let destination: Int
        let tiled: Bool
        let sourceScreen: NSScreen
        let targetScreen: NSScreen
        let targetVisible: Bool
        var id: CGWindowID { window.windowID }
    }

    @discardableResult
    func moveWindows(_ moves: [(window: HyprWindow, workspace: Int)]) -> BatchMoveResult {
        var result = BatchMoveResult()
        guard !moves.isEmpty else { return result }
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.transition)
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        tilingEngine.primeMinimumSizes(moves.map(\.window))

        var plans: [PlannedMove] = []
        var seen: Set<CGWindowID> = []
        for (window, number) in moves where seen.insert(window.windowID).inserted {
            let id = window.windowID
            let source = workspaceManager.workspaceFor(id)
            if source == number { continue }
            if ScratchpadID.isScratchpad(number) || (source.map(ScratchpadID.isScratchpad) ?? false)
                || isScratchpadWindow(id) {
                result.refused[id] = .scratchpad
                continue
            }
            let physical = displayManager.screen(for: window)
            if let physical, workspaceManager.isMonitorDisabled(physical) {
                result.refused[id] = .sourceMonitorDisabled
                continue
            }
            guard let targetScreen = workspaceManager.homeScreenForWorkspace(number),
                  !workspaceManager.isMonitorDisabled(targetScreen) else {
                result.refused[id] = .destinationMonitorDisabled
                continue
            }
            plans.append(PlannedMove(
                window: window, source: source, destination: number,
                tiled: !stateCache.floatingWindowIDs.contains(id),
                sourceScreen: physical ?? source.flatMap(workspaceManager.homeScreenForWorkspace) ?? targetScreen,
                targetScreen: targetScreen,
                targetVisible: workspaceManager.screenForWorkspace(number) != nil))
        }

        var known: [CGWindowID: HyprWindow] = [:]
        let all = allWindows()
        stateCache.stampFloating(all)
        for window in all { known[window.windowID] = window }
        for plan in plans { known[plan.id] = plan.window }

        var refusedGroups: [Int: BatchMoveResult.Refusal] = [:]
        var laidOut: [Int: (screen: NSScreen, ids: Set<CGWindowID>)] = [:]
        var attempted: Set<CGWindowID> = []
        var accepted: [PlannedMove] = []
        var outlooks: [Int: TilingEngine.AdmissionOutlook] = [:]
        while true {
            (accepted, outlooks) = settleBatch(plans, refusing: &refusedGroups, known: known)
            guard let failed = layOutVisibleDestinations(accepted, outlooks: outlooks, known: known,
                                                         laidOut: &laidOut, attempted: &attempted) else { break }
            refusedGroups[failed] = .sizingRefused
        }

        for plan in accepted {
            revalidation.cancel(plan.id, reason: "moved again")
            if plan.tiled, let source = plan.source {
                tilingEngine.removeWindowMembershipOnly(plan.window, fromWorkspace: source)
            }
            workspaceManager.moveWindow(plan.id, toWorkspace: plan.destination)
            if plan.targetVisible {
                if !plan.tiled { carryFloaterToScreen(plan.window, plan.targetScreen) }
            } else {
                if !plan.tiled { workspaceManager.saveFloatingFrame(plan.window) }
                workspaceManager.hideInCorner(plan.window, on: plan.targetScreen)
                if plan.tiled, case .revalidatable = outlooks[plan.destination] {
                    revalidation.park(plan.id, toWorkspace: plan.destination, screen: plan.targetScreen,
                                      sourceWorkspace: plan.source, sourceScreen: plan.sourceScreen)
                }
            }
            hyprLog(.debug, .workspace, "moveWindows: \(plan.id) ws\(plan.source.map(String.init) ?? "none") → ws\(plan.destination)")
            result.moved[plan.id] = plan.destination
        }

        for plan in plans where result.moved[plan.id] == nil {
            guard let reason = refusedGroups[plan.destination] else { continue }
            result.refused[plan.id] = reason
            if attempted.contains(plan.id), let source = plan.source,
               !workspaceManager.isWorkspaceVisible(source) {
                workspaceManager.hideInCorner(plan.window, on: plan.sourceScreen)
            }
        }
        for (id, reason) in result.refused.sorted(by: { $0.key < $1.key }) {
            hyprLog(.notice, .workspace, "moveWindows: \(id) skipped: \(reason)")
        }

        if !result.moved.isEmpty || !laidOut.isEmpty {
            tileAllVisibleSpaces(nil)
        }
        if !result.moved.isEmpty {
            NotificationCenter.default.post(name: .osXLandWorkspaceChanged, object: nil)
        }
        return result
    }

    private func settleBatch(_ plans: [PlannedMove],
                             refusing refused: inout [Int: BatchMoveResult.Refusal],
                             known: [CGWindowID: HyprWindow])
        -> ([PlannedMove], [Int: TilingEngine.AdmissionOutlook]) {
        while true {
            let accepted = plans.filter { !$0.tiled || refused[$0.destination] == nil }
            var outlooks: [Int: TilingEngine.AdmissionOutlook] = [:]
            var changed = false
            for workspace in Set(accepted.filter(\.tiled).map(\.destination)).sorted() {
                let screen = accepted.first { $0.destination == workspace }!.targetScreen
                let ids = projectedTiledIDs(workspace, accepted)
                let capacity = RetileAllPlanner.workspaceCapacity(maxDepth: tilingEngine.maxDepth(for: screen))
                if ids.count > capacity {
                    refused[workspace] = .full(tiled: ids.count, capacity: capacity)
                    changed = true
                    continue
                }
                let arriving = Set(accepted.filter { $0.tiled && $0.destination == workspace }.map(\.id))
                let outlook = tilingEngine.projectedAdmissionOutlook(
                    ids.sorted().compactMap { known[$0] }, incoming: arriving,
                    onWorkspace: workspace, screen: screen)
                if case .refused = outlook {
                    refused[workspace] = .wontFit
                    changed = true
                    continue
                }
                outlooks[workspace] = outlook
            }
            if !changed { return (accepted, outlooks) }
        }
    }

    private func projectedTiledIDs(_ workspace: Int, _ accepted: [PlannedMove]) -> Set<CGWindowID> {
        let excluded = ActionDispatcher.admissionExclusions(
            floatingWindowIDs: stateCache.floatingWindowIDs,
            hiddenWindowIDs: stateCache.hiddenWindowIDs,
            reservedHiddenWindowIDs: stateCache.reservedHiddenWindowIDs)
        let leaving = Set(accepted.filter { $0.source == workspace }.map(\.id))
        let arriving = Set(accepted.filter { $0.tiled && $0.destination == workspace }.map(\.id))
        return workspaceManager.windowIDs(onWorkspace: workspace)
            .subtracting(excluded).subtracting(leaving).union(arriving)
    }

    private func layOutVisibleDestinations(_ accepted: [PlannedMove],
                                           outlooks: [Int: TilingEngine.AdmissionOutlook],
                                           known: [CGWindowID: HyprWindow],
                                           laidOut: inout [Int: (screen: NSScreen, ids: Set<CGWindowID>)],
                                           attempted: inout Set<CGWindowID>) -> Int? {
        var screens: [Int: NSScreen] = laidOut.mapValues(\.screen)
        for plan in accepted where plan.tiled && plan.targetVisible {
            screens[plan.destination] = plan.targetScreen
        }
        for (workspace, screen) in screens.sorted(by: { $0.key < $1.key }) {
            let ids = projectedTiledIDs(workspace, accepted)
            if laidOut[workspace]?.ids == ids { continue }
            let arrivals = accepted.filter { $0.tiled && $0.destination == workspace }
            let arriving = Set(arrivals.map(\.id))
            let windows = ids.sorted().compactMap { known[$0] }
            let reach = arrivals.map { displayManager.cgRect(for: $0.sourceScreen) }.reduce(nil) {
                (union: CGRect?, rect: CGRect) in union.map { $0.union(rect) } ?? rect
            }
            attempted.formUnion(arriving)
            let layout: TilingEngine.AdmissionResult
            if case .revalidatable = outlooks[workspace] {
                layout = tilingEngine.revalidateAdmission(windows, incoming: arriving, onWorkspace: workspace,
                                                          screen: screen, restorationReach: reach)
            } else {
                layout = tilingEngine.tileWindows(windows, onWorkspace: workspace, screen: screen,
                                                  alsoRestoringWithin: reach)
            }
            noteAdmission(layout)
            if layout.published && arriving.isSubset(of: layout.publishedIDs) {
                laidOut[workspace] = (screen, ids)
                continue
            }
            if arriving.isEmpty {
                hyprLog(.notice, .workspace, "moveWindows: ws\(workspace) relayout refused"
                        + " \(layout.failure.map { "\($0)" } ?? "")")
                let strays = tilingEngine.existingTree(forWorkspace: workspace, screen: screen)?
                    .allWindows.filter { !ids.contains($0.windowID) } ?? []
                for window in strays {
                    tilingEngine.removeWindowMembershipOnly(window, fromWorkspace: workspace)
                }
                laidOut[workspace] = (screen, ids)
                continue
            }
            hyprLog(.notice, .workspace, "moveWindows: ws\(workspace) refused its arrivals"
                    + " [\(arriving.sorted().map(String.init).joined(separator: ", "))]"
                    + " \(layout.failure.map { "\($0)" } ?? "no slot")")
            laidOut[workspace] = (screen, ids)
            return workspace
        }
        return nil
    }

    static func nearestScreenIndex(from source: CGRect, direction: Direction,
                                   among frames: [CGRect]) -> Int? {
        let slack: CGFloat = 1
        func lies(_ frame: CGRect) -> Bool {
            switch direction {
            case .left:  return frame.maxX <= source.minX + slack
            case .right: return frame.minX >= source.maxX - slack
            case .up:    return frame.minY >= source.maxY - slack
            case .down:  return frame.maxY <= source.minY + slack
            }
        }
        func distance(_ frame: CGRect) -> CGFloat {
            switch direction {
            case .left:  return source.minX - frame.maxX
            case .right: return frame.minX - source.maxX
            case .up:    return frame.minY - source.maxY
            case .down:  return source.minY - frame.maxY
            }
        }
        func overlap(_ frame: CGRect) -> CGFloat {
            switch direction {
            case .left, .right:
                return max(0, min(frame.maxY, source.maxY) - max(frame.minY, source.minY))
            case .up, .down:
                return max(0, min(frame.maxX, source.maxX) - max(frame.minX, source.minX))
            }
        }
        return frames.indices
            .filter { lies(frames[$0]) }
            .min { lhs, rhs in
                let l = frames[lhs], r = frames[rhs]
                if distance(l) != distance(r) { return distance(l) < distance(r) }
                if overlap(l) != overlap(r) { return overlap(l) > overlap(r) }
                if l.origin.x != r.origin.x { return l.origin.x < r.origin.x }
                return l.origin.y < r.origin.y
            }
    }

    static func monitorDirectionLabel(_ direction: Direction) -> String {
        switch direction {
        case .left:  return "to the left"
        case .right: return "to the right"
        case .up:    return "above"
        case .down:  return "below"
        }
    }

    func moveWindowToMonitor(_ direction: Direction) {
        guard let focused = currentFocusedWindow(),
              let screen = displayManager.screen(for: focused) ?? displayManager.screens.first else {
            NSSound.beep()
            return
        }

        let enabled = displayManager.screens.filter { !workspaceManager.isMonitorDisabled($0) }
        guard let index = Self.nearestScreenIndex(
            from: screen.frame, direction: direction, among: enabled.map(\.frame)) else {
            hyprLog(.debug, .workspace, "moveWindowToMonitor(\(direction.rawValue)): no monitor in that direction")
            NSSound.beep()
            if let frame = focused.frame {
                focusBorder.flashError(around: frame, windowID: focused.windowID,
                                       message: "No monitor \(Self.monitorDirectionLabel(direction))")
            }
            return
        }

        moveToWorkspace(workspaceManager.workspaceForScreen(enabled[index]))
    }
}
