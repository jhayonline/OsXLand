import Cocoa

final class ActionDispatcher {
    static func admissionExclusions(
        floatingWindowIDs: Set<CGWindowID>,
        hiddenWindowIDs: Set<CGWindowID>,
        reservedHiddenWindowIDs: Set<CGWindowID>
    ) -> Set<CGWindowID> {
        floatingWindowIDs.union(hiddenWindowIDs.subtracting(reservedHiddenWindowIDs))
    }

    static func newWindowIDsForAdmission(
        _ windowIDs: [CGWindowID],
        workspaceFor: (CGWindowID) -> Int?
    ) -> [CGWindowID] {
        windowIDs.filter { !(workspaceFor($0).map(ScratchpadID.isScratchpad) ?? false) }
    }

    static func home(bundleID: String?, isQuickLookPanel: Bool, rules: [WindowRule]) -> AppHome? {
        guard !isQuickLookPanel else { return nil }
        return WindowRule.home(forBundleID: bundleID, in: rules)
    }

    struct PinnedLanding: Equatable {
        let windowID: CGWindowID
        let workspace: Int
        let openedOnWorkspace: Int
    }

    static func pinFollowTarget(_ landings: [PinnedLanding],
                                focusedWindowID: CGWindowID?) -> PinnedLanding? {
        let moved = landings.filter { $0.workspace != $0.openedOnWorkspace }
        return moved.first { $0.windowID == focusedWindowID } ?? moved.first
    }

    enum CursorPlacementGate: Equatable {
        case open
        case reconcilePoll
        case displayTransition
    }

    enum CursorPlacementSkip: String, Equatable {
        case alreadyOnCursorMonitor = "already on the cursor's monitor"
        case reconcilePoll = "reconcile poll"
        case displayTransition = "display transition"
        case pinned
        case floating
        case quickLookPanel = "quick look panel"
        case cursorMonitorDisabled = "cursor monitor disabled"
        case appHasWindowOnScreen = "app has a window on screen"
        case workspaceFull = "workspace full"
    }

    enum CursorPlacement: Equatable {
        case move(toWorkspace: Int)
        case stay(CursorPlacementSkip)
    }

    struct CursorPlacementFacts: Equatable {
        var standsOnCursorMonitor = false
        var gate: CursorPlacementGate = .open
        var isPinned = false
        var isFloating = false
        var isQuickLookPanel = false
        var cursorMonitorEnabled = true
        var appHasOtherWindowOnScreen = false
        var cursorWorkspace: Int
        var cursorWorkspaceHasRoom = true
    }

    static func cursorPlacement(_ facts: CursorPlacementFacts) -> CursorPlacement {
        if facts.standsOnCursorMonitor { return .stay(.alreadyOnCursorMonitor) }
        switch facts.gate {
        case .open: break
        case .reconcilePoll: return .stay(.reconcilePoll)
        case .displayTransition: return .stay(.displayTransition)
        }
        if facts.isPinned { return .stay(.pinned) }
        if facts.isFloating { return .stay(.floating) }
        if facts.isQuickLookPanel { return .stay(.quickLookPanel) }
        if !facts.cursorMonitorEnabled { return .stay(.cursorMonitorDisabled) }
        if facts.appHasOtherWindowOnScreen { return .stay(.appHasWindowOnScreen) }
        if !facts.cursorWorkspaceHasRoom { return .stay(.workspaceFull) }
        return .move(toWorkspace: facts.cursorWorkspace)
    }

    static func existingAssignmentsForAdmission(
        _ assignments: [Int: Set<CGWindowID>],
        fullyForgottenIDs: Set<CGWindowID>
    ) -> [Int: Set<CGWindowID>] {
        assignments.mapValues { $0.subtracting(fullyForgottenIDs) }
    }

    private let stateCache: WindowStateCache
    private let accessibility: AccessibilityManager
    private let displayManager: DisplayManager
    private let cursorManager: CursorManager
    private let workspaceManager: WorkspaceManager
    private let tilingEngine: TilingEngine
    private let focusController: FocusStateController
    private let focusBorder: FocusBorder
    private let keybindOverlay: KeybindOverlayController
    private let appLauncher: AppLauncherManager
    private let workspaceOrchestrator: WorkspaceOrchestrator
    private let floatingController: FloatingWindowController
    private let config: UserConfig
    private let commandRunner = CommandRunner()

    var currentFocusedWindow: () -> HyprWindow? = { nil }
    var updateFocusBorder: (HyprWindow) -> Void = { _ in }
    var updatePositionCache: () -> Void = {}
    var onFloaterMaximizeChanged: (_ screen: NSScreen, _ isOn: Bool) -> Void = { _, _ in }
    var screenUnderCursor: () -> NSScreen? = { NSScreen.main }
    var applyForgottenIDCleanup: (CGWindowID) -> Void = { _ in }
    var retile: ([HyprWindow]) -> [TilingEngine.AdmissionResult] = { _ in [] }
    var refocusUnderCursor: () -> Void = {}
    var isMenuTracking: () -> Bool = { false }
    var heldWindowIDs: () -> Set<CGWindowID> = { [] }
    var openPopup: () -> StackedWindow? = { nil }
    var focusWindow: (HyprWindow, String) -> Void = { window, _ in
        window.focusWithoutRaise()
    }
    var modalHolder: (HyprWindow) -> HyprWindow? = { _ in nil }
    var toggleScratchpad: () -> Void = {}
    var moveToScratchpad: () -> Void = {}
    var toggleCustomScratchpad: (ScratchpadID) -> Void = { _ in }
    var scratchpadLayer: () -> ScratchpadController.Layer? = { nil }
    var scratchpadLayoutChanged: () -> Void = {}
    var refocusScratchpad: () -> Void = {}
    var admitToScratchpad: (HyprWindow) -> Bool = { _ in false }
    var adoptPinnedToScratchpad: (HyprWindow, ScratchpadID) -> Void = { _, _ in }
    var scratchpadDiscovery: (Set<CGWindowID>, [HyprWindow]) -> Void = { _, _ in }
    var scratchpadTabSwitch: (CGWindowID, CGWindowID) -> Void = { _, _ in }
    var refreshPositionCache: ([HyprWindow]) -> Void = { _ in }
    var enforceScratchpadFocus: () -> Void = {}
    var saveLayout: () -> Void = {}
    var restoreLayout: () -> Void = {}
    var retileAll: () -> Void = {}
    var slideSwitch: (_ target: Int, _ forward: Bool?, _ perform: @escaping () -> Void) -> Void = { _, _, perform in perform() }
    var showWindowRules: () -> Void = {}
    var toggleNotch: () -> Void = {}
    var commandWillRun: () -> Void = {}
    var followPinnedWindow: (CGWindowID, Int) -> Void = { _, _ in }
    var exemptFromDrift: (CGWindowID) -> Void = { _ in }
    var endDriftExemption: (CGWindowID) -> Void = { _ in }
    var cancelAdmissionRecovery: (CGWindowID, String) -> Void = { _, _ in }
    var layoutRefused: ((CGWindowID, CGRect, String) -> Void)?

    struct CursorMove: Equatable {
        let targetWorkspace: Int
        let sourceWorkspace: Int
        let sourceScreenName: String
        let origin: CGRect
    }
    private(set) var cursorMoves: [CGWindowID: CursorMove] = [:]

    init(stateCache: WindowStateCache,
         accessibility: AccessibilityManager,
         displayManager: DisplayManager,
         cursorManager: CursorManager,
         workspaceManager: WorkspaceManager,
         tilingEngine: TilingEngine,
         focusController: FocusStateController,
         focusBorder: FocusBorder,
         keybindOverlay: KeybindOverlayController,
         appLauncher: AppLauncherManager,
         workspaceOrchestrator: WorkspaceOrchestrator,
         floatingController: FloatingWindowController,
         config: UserConfig) {
        self.stateCache = stateCache
        self.accessibility = accessibility
        self.displayManager = displayManager
        self.cursorManager = cursorManager
        self.workspaceManager = workspaceManager
        self.tilingEngine = tilingEngine
        self.focusController = focusController
        self.focusBorder = focusBorder
        self.keybindOverlay = keybindOverlay
        self.appLauncher = appLauncher
        self.workspaceOrchestrator = workspaceOrchestrator
        self.floatingController = floatingController
        self.config = config
    }

    func applyChanges(_ changes: WindowChanges, allWindows: [HyprWindow],
                      cursorPlacement gate: CursorPlacementGate = .open)
        -> [TilingEngine.AdmissionResult] {
        for id in changes.reopenedOntoHiddenWorkspace {
            workspaceManager.clearSavedFloatingFrame(for: id)
        }
        applyTabSwitches(changes.tabSwitches)
        let pinnedReopens = pinnedReopenedWindows(changes)
        let pinFollow = admitNewWindows(changes, allWindows: allWindows, gate: gate,
                                        pinnedReopens: pinnedReopens)

        for id in changes.fullyForgottenIDs {
            tilingEngine.removeWindowID(id)
            applyForgottenIDCleanup(id)
        }

        for id in changes.goneIDs {
            tilingEngine.removeWindowID(id)
        }
        for id in changes.reopenedAfterClose {
            tilingEngine.forgetRememberedSlot(id)
            floatingController.forgetManualChoice(id)
        }
        scratchpadDiscovery(changes.goneIDs, changes.returned)

        let pinPlaced = Set(pinnedReopens.map(\.windowID)).union(cursorMoves.keys)
        for drift in changes.screenDrift where !pinPlaced.contains(drift.windowID) {
            if workspaceManager.workspaceFor(drift.windowID).map(ScratchpadID.isScratchpad) ?? false { continue }
            workspaceManager.moveWindow(drift.windowID, toWorkspace: drift.toWorkspace)
        }

        var retileResults: [TilingEngine.AdmissionResult] = []
        if changes.needsRetile {
            let causes = [
                changes.newWindows.isEmpty ? nil : "new=\(changes.newWindows.map(\.windowID).sorted())",
                changes.goneIDs.isEmpty ? nil : "gone=\(changes.goneIDs.sorted())",
                changes.returned.isEmpty ? nil : "returned=\(changes.returned.map(\.windowID).sorted())",
                changes.screenDrift.isEmpty ? nil : "drift=\(changes.screenDrift.map(\.windowID).sorted())",
                changes.unfloated.isEmpty ? nil : "unfloated=\(changes.unfloated.sorted())",
                changes.ruleFloated.isEmpty ? nil : "ruleFloated=\(changes.ruleFloated.sorted())",
                changes.tabSwitches.allSatisfy(\.keepsFrame) ? nil
                    : "tab=\(changes.tabSwitches.filter { !$0.keepsFrame }.map(\.shown.windowID).sorted())",
            ].compactMap { $0 }.joined(separator: " ")
            hyprLog(.notice, .discovery, "discovery retile: \(causes)")
            retileResults = retile(allWindows)
        }
        retileResults += returnRefusedCursorMoves(retileResults, windows: allWindows)
        if !changes.tabSwitches.isEmpty, !changes.needsRetile {
            refreshPositionCache(allWindows)
        }
        focusShownTabs(changes.tabSwitches)

        if changes.focusedWindowGone {
            refocusUnderCursor()
        } else if changes.focusedPopUpGone {
            followFocusAfterPopUp()
        }

        finishDiscoveryPass(pinFollow: pinFollow,
                            newWindowIDs: Set(changes.newWindows.map(\.windowID)).union(changes.reopenedAfterClose),
                            results: retileResults)
        return retileResults
    }

    private func applyTabSwitches(_ switches: [TabSwitch]) {
        for tab in switches {
            let hiddenID = tab.hiddenID, shownID = tab.shown.windowID
            floatingController.handOverMaximize(from: hiddenID, to: shownID)
            if let saved = workspaceManager.savedFloatingFrame(for: hiddenID) {
                workspaceManager.clearSavedFloatingFrame(for: hiddenID)
                workspaceManager.setSavedFloatingFrame(saved, for: shownID)
            }
            cancelAdmissionRecovery(hiddenID, "native tab switch")
            if let workspace = workspaceManager.workspaceFor(hiddenID) {
                workspaceManager.assignWindow(shownID, toWorkspace: workspace)
                if ScratchpadID.isScratchpad(workspace) { scratchpadTabSwitch(hiddenID, shownID) }
            } else {
                workspaceManager.removeWindow(shownID)
            }
            let handedOver = tilingEngine.handOverLeaf(from: hiddenID, to: tab.shown)
            hyprLog(.notice, .discovery, "tab switch: \(hiddenID) → \(shownID)"
                    + " (\(tab.shown.bundleID ?? "pid \(tab.shown.ownerPID)"))"
                    + " ws\(workspaceManager.workspaceFor(shownID).map(String.init) ?? "none")"
                    + (handedOver ? (tab.keepsFrame ? ", leaf handed over" : ", leaf handed over, frame off the tile")
                       : stateCache.floatingWindowIDs.contains(shownID) ? ", floating" : ", no leaf"))
        }
    }

    private func focusShownTabs(_ switches: [TabSwitch]) {
        for tab in switches where focusController.lastFocusedID == tab.hiddenID
            || focusBorder.trackedWindowID == tab.hiddenID {
            focusController.recordFocus(tab.shown.windowID, reason: "tab-switch")
            updateFocusBorder(tab.shown)
        }
    }

    @discardableResult
    func applyAdmissions(_ changes: WindowChanges, allWindows: [HyprWindow],
                         cursorPlacement gate: CursorPlacementGate = .open)
        -> [TilingEngine.AdmissionResult] {
        guard !changes.newWindows.isEmpty else { return [] }
        let pinFollow = admitNewWindows(changes, allWindows: allWindows, gate: gate)
        let tileable = allWindows.filter { stateCache.knownWindowIDs.contains($0.windowID) }
        hyprLog(.notice, .discovery, "discovery retile: new=\(changes.newWindows.map(\.windowID).sorted())"
                + " (admitted during the workspace transition hold)")
        var results = retile(tileable)
        results += returnRefusedCursorMoves(results, windows: tileable)
        finishDiscoveryPass(pinFollow: pinFollow, newWindowIDs: Set(changes.newWindows.map(\.windowID)),
                            results: results)
        return results
    }

    private func pinnedReopenedWindows(_ changes: WindowChanges) -> [HyprWindow] {
        changes.returned.filter { window in
            changes.reopenedOntoHiddenWorkspace.contains(window.windowID)
                && home(for: window) != nil
        }
    }

    private func admitNewWindows(_ changes: WindowChanges, allWindows: [HyprWindow],
                                 gate: CursorPlacementGate,
                                 pinnedReopens: [HyprWindow] = []) -> PinnedLanding? {
        for w in changes.newWindows {
            tilingEngine.forgetAdmittedIdentity(windowID: w.windowID)
        }

        for w in changes.newWindows where !changes.newOnDisabledMonitor.contains(w.windowID) {
            if let scratchpad = homeScratchpad(for: w) {
                adoptPinnedToScratchpad(w, scratchpad)
            } else {
                _ = admitToScratchpad(w)
            }
        }
        for w in pinnedReopens {
            guard let scratchpad = homeScratchpad(for: w) else { continue }
            hyprLog(.notice, .orchestration, "window rule: \(w.bundleID ?? "?") (\(w.windowID)) reopened, pinned to the scratchpad")
            adoptPinnedToScratchpad(w, scratchpad)
        }

        cursorMoves = planCursorMoves(changes, allWindows: allWindows, gate: gate)
        let cursorScreen = screenUnderCursor()
        let cursorReopens = changes.returned.filter { cursorMoves[$0.windowID] != nil }
        let reopenedIDs = Set(pinnedReopens.map(\.windowID)).union(cursorReopens.map(\.windowID))
        let landing = assignNewWindows(
            changes.newWindows.filter { !changes.newOnDisabledMonitor.contains($0.windowID) }
                + pinnedReopens.filter { homeScratchpad(for: $0) == nil } + cursorReopens,
            reopenedIDs: reopenedIDs,
            onScreen: cursorScreen.map { screen in cursorMoves.mapValues { _ in screen } } ?? [:],
            fullyForgottenIDs: changes.fullyForgottenIDs
        )
        cursorMoves = cursorMoves.filter { workspaceManager.workspaceFor($0.key) == $0.value.targetWorkspace }
        for id in cursorMoves.keys { exemptFromDrift(id) }
        return landing
    }

    private func planCursorMoves(_ changes: WindowChanges, allWindows: [HyprWindow],
                                 gate: CursorPlacementGate) -> [CGWindowID: CursorMove] {
        let candidates = changes.newWindows.filter {
            !changes.newOnDisabledMonitor.contains($0.windowID)
                && !(workspaceManager.workspaceFor($0.windowID).map(ScratchpadID.isScratchpad) ?? false)
        } + changes.returned.filter { changes.reopenedAfterClose.contains($0.windowID) }
        guard !candidates.isEmpty, let cursorScreen = screenUnderCursor() else { return [:] }
        let cursorEnabled = !workspaceManager.isMonitorDisabled(cursorScreen)
        let target = workspaceManager.workspaceForScreen(cursorScreen)
        let batch = Set((changes.newWindows + changes.returned).map(\.windowID))
        let quickLook = Set(allWindows.filter(\.isQuickLookPanel).map(\.windowID))
        let sourceScreen: [CGWindowID: NSScreen] = candidates.reduce(into: [:]) { screens, window in
            if let frame = window.cachedFrame ?? window.frame,
               let screen = displayManager.screen(containingMostOf: frame) {
                screens[window.windowID] = screen
            }
        }
        let isPinned = { (w: HyprWindow) in self.home(for: w) != nil }
        let tileable = { (w: HyprWindow) in
            !self.stateCache.floatingWindowIDs.contains(w.windowID) && !w.isQuickLookPanel && !isPinned(w)
        }
        let capacity = workspaceManager.homeScreenForWorkspace(target)
            .map { RetileAllPlanner.workspaceCapacity(maxDepth: tilingEngine.maxDepth(for: $0)) } ?? 0
        let excluded = Self.admissionExclusions(floatingWindowIDs: stateCache.floatingWindowIDs,
                                                hiddenWindowIDs: stateCache.hiddenWindowIDs,
                                                reservedHiddenWindowIDs: stateCache.reservedHiddenWindowIDs)
        let arriving = candidates.filter { sourceScreen[$0.windowID] == cursorScreen && tileable($0) }.count
        var room = capacity - workspaceManager.windowIDs(onWorkspace: target)
            .subtracting(excluded).subtracting(batch).count - arriving

        var moves: [CGWindowID: CursorMove] = [:]
        for window in candidates {
            let id = window.windowID
            guard let source = sourceScreen[id] else { continue }
            let othersOnScreen = stateCache.knownWindowIDs.contains { other in
                !batch.contains(other) && stateCache.windowOwners[other] == window.ownerPID
                    && !quickLook.contains(other) && stateCache.cachedWindows[other]?.isQuickLookPanel != true
                    && workspaceManager.isWindowVisible(other)
            }
            let decision = Self.cursorPlacement(CursorPlacementFacts(
                standsOnCursorMonitor: source == cursorScreen,
                gate: gate,
                isPinned: isPinned(window),
                isFloating: stateCache.floatingWindowIDs.contains(id),
                isQuickLookPanel: window.isQuickLookPanel,
                cursorMonitorEnabled: cursorEnabled,
                appHasOtherWindowOnScreen: othersOnScreen,
                cursorWorkspace: target,
                cursorWorkspaceHasRoom: room > 0))
            switch decision {
            case .move(let workspace):
                room -= 1
                moves[id] = CursorMove(targetWorkspace: workspace,
                                       sourceWorkspace: workspaceManager.workspaceForScreen(source),
                                       sourceScreenName: source.localizedName,
                                       origin: displayManager.cgRect(for: source)
                                           .union(window.cachedFrame ?? window.frame ?? .null))
                hyprLog(.notice, .orchestration, "open on cursor monitor: '\(window.title ?? "?")' (\(id))"
                        + " opened on \(source.localizedName) → ws\(workspace) on \(cursorScreen.localizedName)")
            case .stay(.alreadyOnCursorMonitor):
                break
            case .stay(let reason):
                hyprLog(.debug, .orchestration, "open on cursor monitor skipped: '\(window.title ?? "?")' (\(id))"
                        + " on \(source.localizedName), cursor on \(cursorScreen.localizedName): \(reason.rawValue)")
            }
        }
        return moves
    }

    private func returnRefusedCursorMoves(_ results: [TilingEngine.AdmissionResult],
                                          windows: [HyprWindow]) -> [TilingEngine.AdmissionResult] {
        let moves = cursorMoves
        cursorMoves = [:]
        var sentBack = false
        for (id, move) in moves.sorted(by: { $0.key < $1.key }) {
            guard let result = results.first(where: {
                $0.workspace == move.targetWorkspace && $0.strandedIDs.contains(id)
            }) else { continue }
            if !result.refusedIDs.contains(id), result.failure?.isTimeout == true { continue }
            cancelAdmissionRecovery(id, "open on cursor monitor refused")
            endDriftExemption(id)
            workspaceManager.assignWindow(id, toWorkspace: move.sourceWorkspace)
            hyprLog(.notice, .orchestration, "open on cursor monitor refused: (\(id)) ws\(move.targetWorkspace)"
                    + " would not take it, back to ws\(move.sourceWorkspace) on \(move.sourceScreenName)")
            sentBack = true
        }
        return sentBack ? retile(windows) : []
    }

    func cursorMoveOrigin(_ windowID: CGWindowID) -> CGRect? {
        cursorMoves[windowID]?.origin
    }

    private func finishDiscoveryPass(pinFollow: PinnedLanding?, newWindowIDs: Set<CGWindowID>,
                                     results: [TilingEngine.AdmissionResult]) {
        adoptFocusedNewcomer(newWindowIDs, results: results, pinFollow: pinFollow)
        ensureFocusInvariant()
        enforceScratchpadFocus()

        if let pinFollow {
            hyprLog(.notice, .orchestration,
                    "window rule: following \(pinFollow.windowID) to ws\(pinFollow.workspace)")
            followPinnedWindow(pinFollow.windowID, pinFollow.workspace)
        }

        if !stateCache.floatingWindowIDs.isEmpty {
            floatingController.raiseBehind()
        }
    }

    func dispatch(_ action: Action) {
        if ActionPolicy.endsMaximize(action) { endMaximize(before: action) }
        switch action {
        case .focusDirection(let dir):
            focusInDirection(dir)
        case .swapDirection(let dir):
            swapInDirection(dir)
        case .switchWorkspace(let num):
            slideSwitch(num, nil) { [weak self] in self?.workspaceOrchestrator.switchWorkspace(num) }
        case .moveToWorkspace(let num):
            workspaceOrchestrator.moveToWorkspace(num)
        case .moveToWorkspaceAndFollow(let num):
            workspaceOrchestrator.moveToWorkspace(num, follow: true)
        case .moveWindowToMonitor(let dir):
            workspaceOrchestrator.moveWindowToMonitor(dir)
        case .toggleFloating:
            toggleFloating()
        case .toggleSplit:
            toggleSplit()
        case .showKeybinds:
            keybindOverlay.toggle(keybinds: config.keybinds)
        case .showWorkspaceOverview:
            break
        case .toggleNotch:
            toggleNotch()
        case .launchApp(let bundleID):
            appLauncher.launchOrFocus(bundleID: bundleID)
        case .focusMenuBar:
            warpToMenuBar()
        case .focusFloating:
            floatingController.cycleFocus()
        case .moveToNextEmptyWorkspace:
            workspaceOrchestrator.moveToNextEmptyWorkspace()
        case .toggleMaximize:
            toggleMaximize()
        case .closeWindow:
            closeWindow()
        case .cycleWorkspace(let delta):
            cycleOccupiedWorkspace(delta: delta)
        case .cycleWindowFocus(let step):
            cycleWindowFocus(step)
        case .toggleScratchpad:
            toggleScratchpad()
        case .moveToScratchpad:
            moveToScratchpad()
        case .toggleCustomScratchpad(let id):
            if let scratchpad = ScratchpadID(workspace: id), scratchpad.ownsWholeApps {
                toggleCustomScratchpad(scratchpad)
            } else {
                hyprLog(.notice, .orchestration, "custom scratchpad key: \(id) is no custom scratchpad")
                NSSound.beep()
            }
        case .resizeDirection(let dir):
            resizeInDirection(dir)
        case .toggleTiling:
            break
        case .runCommand(_, let command):
            commandWillRun()
            commandRunner.run(command: command)
        case .saveLayout:
            saveLayout()
        case .restoreLayout:
            restoreLayout()
        case .retileAll:
            retileAll()
        case .showWindowRules:
            showWindowRules()
        }

        NotificationCenter.default.post(
            name: .osXLandActionDispatched, object: nil,
            userInfo: ["action": Self.discriminator(for: action)])
    }

    static func discriminator(for action: Action) -> String {
        switch action {
        case .focusDirection:      return "focusDirection"
        case .swapDirection:       return "swapDirection"
        case .switchWorkspace:     return "switchWorkspace"
        case .moveToWorkspace:     return "moveToWorkspace"
        case .moveToWorkspaceAndFollow: return "moveToWorkspaceAndFollow"
        case .moveWindowToMonitor: return "moveWindowToMonitor"
        case .toggleFloating:      return "toggleFloating"
        case .toggleSplit:         return "toggleSplit"
        case .showKeybinds:        return "showKeybinds"
        case .showWorkspaceOverview: return "showWorkspaceOverview"
        case .toggleNotch:           return "toggleNotch"
        case .launchApp:           return "launchApp"
        case .focusMenuBar:        return "focusMenuBar"
        case .focusFloating:       return "focusFloating"
        case .moveToNextEmptyWorkspace: return "moveToNextEmptyWorkspace"
        case .toggleMaximize: return "toggleMaximize"
        case .closeWindow:         return "closeWindow"
        case .cycleWorkspace:      return "cycleWorkspace"
        case .cycleWindowFocus:    return "cycleWindowFocus"
        case .toggleScratchpad:    return "toggleScratchpad"
        case .moveToScratchpad:    return "moveToScratchpad"
        case .toggleCustomScratchpad: return "toggleCustomScratchpad"
        case .resizeDirection:     return "resizeDirection"
        case .toggleTiling:        return "toggleTiling"
        case .runCommand:          return "runCommand"
        case .saveLayout:          return "saveLayout"
        case .restoreLayout:       return "restoreLayout"
        case .retileAll:           return "retileAll"
        case .showWindowRules:     return "showWindowRules"
        }
    }

    func home(for window: HyprWindow) -> AppHome? {
        let bundleID = window.bundleID
            ?? NSRunningApplication(processIdentifier: window.ownerPID)?.bundleIdentifier
        return Self.home(bundleID: bundleID, isQuickLookPanel: window.isQuickLookPanel,
                         rules: config.windowRules)
    }

    func pinnedWorkspace(for window: HyprWindow) -> Int? {
        guard case .workspace(let workspace) = home(for: window) else { return nil }
        return workspace
    }

    func homeScratchpad(for window: HyprWindow) -> ScratchpadID? {
        guard case .scratchpad(let scratchpad) = home(for: window) else { return nil }
        return scratchpad
    }

    private func assignNewWindows(_ windows: [HyprWindow], reopenedIDs: Set<CGWindowID> = [],
                                  onScreen chosen: [CGWindowID: NSScreen] = [:],
                                  fullyForgottenIDs: Set<CGWindowID>) -> PinnedLanding? {
        let admittedIDs = Set(Self.newWindowIDsForAdmission(
            windows.map(\.windowID), workspaceFor: workspaceManager.workspaceFor
        ))
        var groups: [(workspace: Int, windows: [HyprWindow])] = []
        var openedOn: [CGWindowID: Int] = [:]
        for window in windows where admittedIDs.contains(window.windowID) {
            guard let screen = chosen[window.windowID] ?? displayManager.screen(for: window) ?? screenUnderCursor(),
                  !workspaceManager.isMonitorDisabled(screen) else { continue }
            let screenWorkspace = workspaceManager.workspaceForScreen(screen)
            var workspace = screenWorkspace
            if let pinned = pinnedWorkspace(for: window) {
                let reopened = reopenedIDs.contains(window.windowID) ? " reopened," : ""
                hyprLog(.notice, .orchestration,
                        "window rule: \(window.bundleID ?? "?") (\(window.windowID))\(reopened) pinned to ws\(pinned)")
                workspace = pinned
                openedOn[window.windowID] = screenWorkspace
            }
            if let index = groups.firstIndex(where: { $0.workspace == workspace }) {
                groups[index].windows.append(window)
            } else {
                groups.append((workspace, [window]))
            }
        }
        var landedOn: [CGWindowID: Int] = [:]
        for group in groups {
            let plan = assignNewWindows(group.windows, preferredWorkspace: group.workspace,
                                        fullyForgottenIDs: fullyForgottenIDs)
            let overflow = Set(plan.overflow)
            for (workspace, ids) in plan.assignments {
                for id in ids where openedOn[id] != nil && !overflow.contains(id) { landedOn[id] = workspace }
            }
            for id in plan.overflow {
                if let opened = openedOn[id] { workspaceManager.assignWindow(id, toWorkspace: opened) }
            }
        }
        var landings: [PinnedLanding] = []
        for window in windows {
            guard let workspace = landedOn[window.windowID],
                  let opened = openedOn[window.windowID] else { continue }
            landings.append(PinnedLanding(windowID: window.windowID, workspace: workspace,
                                          openedOnWorkspace: opened))
            if stateCache.floatingWindowIDs.contains(window.windowID), workspace != opened {
                workspaceOrchestrator.placePinnedFloater(window, onWorkspace: workspace, fromWorkspace: nil)
            }
        }
        guard !landings.isEmpty else { return nil }
        return Self.pinFollowTarget(landings, focusedWindowID: currentFocusedWindow()?.windowID)
    }

    @discardableResult
    private func assignNewWindows(_ windows: [HyprWindow], preferredWorkspace: Int,
                                  fullyForgottenIDs: Set<CGWindowID>) -> RetileAllPlan {
        let byID = Dictionary(windows.map { ($0.windowID, $0) },
                              uniquingKeysWith: { first, _ in first })
        let plan = RetileAllPlanner.admit(
            windowIDs: windows.map(\.windowID),
            preferredWorkspace: preferredWorkspace,
            eligibleWorkspaces: Array(Constants.workspaceRange),
            existingAssignments: Self.existingAssignmentsForAdmission(
                workspaceManager.regularWorkspaceWindowIDs(),
                fullyForgottenIDs: fullyForgottenIDs
            ),
            excludedWindowIDs: Self.admissionExclusions(
                floatingWindowIDs: stateCache.floatingWindowIDs,
                hiddenWindowIDs: stateCache.hiddenWindowIDs,
                reservedHiddenWindowIDs: stateCache.reservedHiddenWindowIDs
            ),
            capacityForWorkspace: { [self] workspace in
                guard let home = workspaceManager.homeScreenForWorkspace(workspace) else { return 0 }
                return RetileAllPlanner.workspaceCapacity(maxDepth: tilingEngine.maxDepth(for: home))
            }
        )
        RetileAllPlanner.applyAdmission(
            plan,
            isWorkspaceVisible: workspaceManager.isWorkspaceVisible,
            assign: { [self] windowID, workspace in
                if let window = byID[windowID] {
                    let physical = displayManager.screen(for: window)
                    let cursor = screenUnderCursor()
                    let frameDesc = window.frame.map { "(\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height)))" } ?? "nil"
                    let physicalName = physical?.localizedName ?? "nil"
                    let homeName = workspaceManager.homeScreenForWorkspace(workspace)?.localizedName ?? "nil"
                    hyprLog(.notice, .orchestration, "assignNewWindow: '\(window.title ?? "?")' (\(window.windowID)) frame=\(frameDesc) physical=\(physicalName) cursor=\(cursor?.localizedName ?? "none") → ws\(workspace) home=\(homeName)")
                    let declared = DeclaredSizeLimits.read(windowID)
                    hyprLog(.notice, .tiling, "declared limits: wid=\(windowID) bundle=\(window.bundleID ?? "none") \(declared?.logText ?? "none")")
                    tilingEngine.watchDeclaredLimits(window, readAtAssign: declared)
                }
                workspaceManager.assignWindow(windowID, toWorkspace: workspace)
            },
            park: { [self] windowID, workspace in
                guard let window = byID[windowID],
                      let home = workspaceManager.homeScreenForWorkspace(workspace) else { return }
                guard !stateCache.floatingWindowIDs.contains(windowID),
                      !plan.overflow.contains(windowID) else { return }
                workspaceManager.hideInCorner(window, on: home)
            }
        )
        return plan
    }

    private func adoptFocusedNewcomer(_ newWindowIDs: Set<CGWindowID>,
                                      results: [TilingEngine.AdmissionResult],
                                      pinFollow: PinnedLanding?) {
        guard !newWindowIDs.isEmpty, pinFollow == nil,
              scratchpadLayer() == nil, !isMenuTracking(),
              let focused = accessibility.getFocusedWindow(),
              newWindowIDs.contains(focused.windowID),
              let window = stateCache.cachedWindows[focused.windowID] else { return }
        let tiled = results.contains(where: { $0.publishedIDs.contains(focused.windowID) })
            && stateCache.tiledPositions[focused.windowID] != nil
        let popUp = window.isPopUpWindow && stateCache.floatingWindowIDs.contains(window.windowID)
        guard tiled || popUp else { return }
        let reason = popUp ? "new-pop-up" : "new-window"
        focusController.recordFocus(window.windowID, reason: reason)
        updateFocusBorder(window)
        workspaceOrchestrator.followNewKeyWindow(
            window, frame: tiled ? stateCache.tiledPositions[window.windowID] : window.onScreenFrame(),
            reason: reason)
    }

    private func followFocusAfterPopUp() {
        guard scratchpadLayer() == nil, !isMenuTracking(),
              let focused = accessibility.getFocusedWindow(),
              let window = stateCache.cachedWindows[focused.windowID],
              stateCache.knownWindowIDs.contains(window.windowID) else { return }
        hyprLog(.notice, .focus, "pop-up closed: following macOS to \(window.windowID)")
        focusController.recordFocus(window.windowID, reason: "pop-up-closed")
        updateFocusBorder(window)
    }

    private func ensureFocusInvariant() {
        guard config.showFocusBorder else { return }
        guard !isMenuTracking() else { return }
        if let tid = focusBorder.trackedWindowID,
           stateCache.cachedWindows[tid] != nil || heldWindowIDs().contains(tid) {
            return
        }
        if let popup = openPopup() {
            hyprLog(.notice, .focus, "focus invariant skipped: popup wid=\(popup.windowID) layer=\(popup.layer)")
            return
        }
        if let layer = scratchpadLayer() {
            if let focused = accessibility.getFocusedWindow(), layer.members.contains(focused.windowID) {
                focusController.recordFocus(focused.windowID, reason: "ensureInvariant-scratchpad")
                updateFocusBorder(focused)
            } else {
                refocusScratchpad()
            }
            return
        }
        guard let screen = screenUnderCursor(), !workspaceManager.isMonitorDisabled(screen) else { return }
        let workspace = workspaceManager.workspaceForScreen(screen)
        let wsWindows = workspaceManager.windowIDs(onWorkspace: workspace)
            .subtracting(stateCache.hiddenWindowIDs)
        guard !wsWindows.isEmpty else { return }

        if let focused = accessibility.getFocusedWindow(),
           wsWindows.contains(focused.windowID) {
            focusController.recordFocus(focused.windowID, reason: "ensureInvariant-ax")
            updateFocusBorder(focused)
            return
        }
        let tiles = stateCache.tiledPositions.filter { wsWindows.contains($0.key) }
        let ordered = tiles.keys.sorted { lhs, rhs in
            if lhs == focusController.lastFocusedID { return true }
            if rhs == focusController.lastFocusedID { return false }
            let a = tiles[lhs]!, b = tiles[rhs]!
            if a.minY != b.minY { return a.minY < b.minY }
            if a.minX != b.minX { return a.minX < b.minX }
            return lhs < rhs
        }
        for wid in ordered {
            if let w = stateCache.cachedWindows[wid] {
                focusController.recordFocus(wid, reason: "ensureInvariant-tiled")
                focusWindow(w, "ensureInvariant")
                updateFocusBorder(w)
                return
            }
        }
        for wid in wsWindows.sorted() {
            if let w = stateCache.cachedWindows[wid] {
                focusController.recordFocus(wid, reason: "ensureInvariant-fallback")
                focusWindow(w, "ensureInvariant")
                updateFocusBorder(w)
                return
            }
        }
    }

    private func focusInDirection(_ direction: Direction) {
        guard let focused = currentFocusedWindow() else { return }
        let layer = scratchpadLayer()
        var known: [CGWindowID: HyprWindow] = [:]
        for screen in displayManager.screens {
            for w in tilingEngine.windows(inTreeForWorkspace: workspaceManager.workspaceForScreen(screen),
                                          screen: screen) {
                known[w.windowID] = w
            }
        }
        if let layer {
            for w in tilingEngine.windows(inTreeForWorkspace: layer.id.workspace, screen: layer.screen) {
                known[w.windowID] = w
            }
        }
        for (id, w) in stateCache.cachedWindows { known[id] = w }
        let listed = WindowStacking.onScreen().map { WindowManager.listedFrames($0) }
        let held = tilingEngine.heldWindowIDsSource()
        let windows = DirectionalGeometry.focusCandidates(Array(known.values), onScreen: listed) { id in
            (layer?.members.contains(id) ?? workspaceManager.isWindowVisible(id))
                && !stateCache.floatingWindowIDs.contains(id)
                && !held.contains(id) && !stateCache.hiddenWindowIDs.contains(id)
        }

        let intended = tilingEngine.intendedTileRects()
        let frameFor: (HyprWindow) -> CGRect? = {
            DirectionalGeometry.frame(for: $0, intended: intended, listed: listed)
        }
        hyprLog(.debug, .orchestration, "focus \(direction): src \(focused.windowID) rect=\(frameFor(focused).map { "\($0)" } ?? "nil") intended=\(intended[focused.windowID] != nil) of \(windows.count)")
        if let target = accessibility.windowInDirection(direction, from: focused, among: windows, frameFor: frameFor) {
            hyprLog(.debug, .orchestration, "focus \(direction): -> \(target.windowID) rect=\(frameFor(target).map { "\($0)" } ?? "nil")")
            landKeyboardFocus(on: target, reason: "focusInDirection")
        }
    }

    private func landKeyboardFocus(on target: HyprWindow, reason: String) {
        let holder = modalHolder(target)
        guard let target = Self.keyboardFocusTarget(target, heldBy: holder,
                                                    focusedID: focusController.lastFocusedID) else {
            hyprLog(.notice, .focus, "\(reason): \(target.windowID) held by modal \(holder?.windowID ?? 0),"
                    + " which has the focus — nothing to do")
            return
        }
        if let holder, target === holder {
            hyprLog(.notice, .focus, "\(reason): held by modal \(holder.windowID) — focusing the modal")
        }
        focusController.recordFocus(target.windowID, reason: reason)
        updateFocusBorder(target)
        focusWindow(target, reason)
        cursorManager.warpToCenter(of: target)
    }

    static func keyboardFocusTarget(_ target: HyprWindow, heldBy holder: HyprWindow?,
                                    focusedID: CGWindowID) -> HyprWindow? {
        guard let holder else { return target }
        return holder.windowID == focusedID ? nil : holder
    }

    private func cycleWindowFocus(_ step: Int) {
        let focused = currentFocusedWindow()
        let context: (workspace: Int, screen: NSScreen)
        if let focused, let own = tilingContext(for: focused) {
            context = own
        } else if let layer = scratchpadLayer() {
            context = (layer.id.workspace, layer.screen)
        } else {
            guard let screen = screenUnderCursor(), !workspaceManager.isMonitorDisabled(screen) else { return }
            context = (workspaceManager.workspaceForScreen(screen), screen)
        }
        let tiles = swapCandidates(workspace: context.workspace, screen: context.screen)
        let intended = tilingEngine.intendedTileRects()
        let order = Self.clockwiseOrder(tiles.map { ($0.windowID, Self.knownFrame($0, intended: intended)) })
        guard let targetID = Self.cycleTarget(in: order, from: focused?.windowID, step: step),
              let target = tiles.first(where: { $0.windowID == targetID }) else { return }
        hyprLog(.debug, .orchestration,
                "focus cycle \(step): \(focused?.windowID ?? 0) -> \(targetID) of \(tiles.count) on ws\(context.workspace)")
        landKeyboardFocus(on: stateCache.cachedWindows[targetID] ?? target, reason: "cycleWindowFocus")
    }

    static func clockwiseOrder(_ tiles: [(id: CGWindowID, rect: CGRect?)]) -> [CGWindowID] {
        let placed = tiles.compactMap { t in t.rect.map { (id: t.id, rect: $0) } }
        let unplaced = tiles.filter { $0.rect == nil }.map(\.id).sorted()
        guard let first = placed.first else { return unplaced }
        let bounds = placed.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        func angle(_ r: CGRect) -> Double { atan2(Double(r.midY - center.y), Double(r.midX - center.x)) }
        let start = placed.min { a, b in
            (a.rect.minY.rounded(), a.rect.minX.rounded(), a.id) < (b.rect.minY.rounded(), b.rect.minX.rounded(), b.id)
        }!
        let startAngle = angle(start.rect)
        func turn(_ r: CGRect) -> Double {
            var a = angle(r) - startAngle
            while a < 0 { a += 2 * .pi }
            while a >= 2 * .pi { a -= 2 * .pi }
            return (a * 1e6).rounded()
        }
        let ordered = placed.sorted { a, b in
            if a.id == start.id || b.id == start.id { return a.id == start.id && b.id != start.id }
            let ta = turn(a.rect), tb = turn(b.rect)
            return ta != tb ? ta < tb : a.id < b.id
        }
        return ordered.map(\.id) + unplaced
    }

    static func cycleTarget(in order: [CGWindowID], from current: CGWindowID?, step: Int) -> CGWindowID? {
        guard !order.isEmpty, step != 0 else { return nil }
        guard let current, let index = order.firstIndex(of: current) else {
            return step > 0 ? order.first : order.last
        }
        guard order.count > 1 else { return nil }
        let n = order.count
        return order[((index + step) % n + n) % n]
    }

    private func swapInDirection(_ direction: Direction) {
        guard let focused = currentFocusedWindow() else { return }
        guard !stateCache.floatingWindowIDs.contains(focused.windowID) else { return }
        guard let (workspace, screen) = tilingContext(for: focused) else { return }
        let layer = scratchpadLayer()
        let windows = swapCandidates(workspace: workspace, screen: screen)

        let intended = tilingEngine.intendedTileRects()
        let frameFor: (HyprWindow) -> CGRect? = { Self.knownFrame($0, intended: intended) }
        guard let target = accessibility.windowInDirection(direction, from: focused, among: windows, frameFor: frameFor) else {
            if layer == nil {
                swapAcrossMonitorEdge(direction, focused: focused, workspace: workspace, screen: screen,
                                      frameFor: frameFor)
            }
            return
        }
        guard tilingEngine.canSwapWindows(focused, target, onWorkspace: workspace, screen: screen) else {
            rejectSwap(focused, reason: "swap would violate min-size constraints")
            return
        }

        guard let outcome = tilingEngine.swapWindowsOutcome(focused, target,
                                                            onWorkspace: workspace, screen: screen) else {
            rejectSwap(focused, reason: "swap would violate min-size constraints")
            return
        }
        if case .accepted = outcome {} else {
            updatePositionCache()
            showRefusal(outcome, focused: focused, action: "swapDirection",
                        message: Self.swapRefusedMessage, beep: true)
            return
        }
        if layer != nil { scratchpadLayoutChanged() }
        cursorManager.warpToCenter(of: focused)
        updatePositionCache()
    }

    private func swapAcrossMonitorEdge(_ direction: Direction, focused: HyprWindow,
                                       workspace: Int, screen: NSScreen,
                                       frameFor: (HyprWindow) -> CGRect?) {
        let enabled = displayManager.screens.filter { !workspaceManager.isMonitorDisabled($0) }
        guard let index = WorkspaceOrchestrator.nearestScreenIndex(
            from: screen.frame, direction: direction, among: enabled.map(\.frame)) else { return }
        let otherScreen = enabled[index]
        let otherWorkspace = workspaceManager.workspaceForScreen(otherScreen)
        let windows = swapCandidates(workspace: otherWorkspace, screen: otherScreen)
        let source = frameFor(focused)
        func distance(_ w: HyprWindow) -> CGFloat {
            guard let s = source, let f = frameFor(w) else { return .greatestFiniteMagnitude }
            return hypot(f.midX - s.midX, f.midY - s.midY)
        }
        guard let target = accessibility.windowInDirection(direction, from: focused, among: windows, frameFor: frameFor)
                ?? windows.min(by: { distance($0) < distance($1) }) else { return }
        hyprLog(.debug, .orchestration, "swap \(direction): across the monitor edge to \(target.windowID) on '\(otherScreen.localizedName)' ws\(otherWorkspace)")
        guard tilingEngine.canSwapWindows(focused, onWorkspace: workspace, screen: screen,
                                          with: target, onWorkspace: otherWorkspace, screen: otherScreen) else {
            rejectSwap(focused, reason: "swap across monitors would violate min-size constraints")
            return
        }
        guard let outcome = tilingEngine.swapWindowsOutcome(focused, onWorkspace: workspace, screen: screen,
                                                            with: target, onWorkspace: otherWorkspace,
                                                            screen: otherScreen) else {
            rejectSwap(focused, reason: "swap across monitors would violate min-size constraints")
            return
        }
        if case .accepted = outcome {} else {
            updatePositionCache()
            showRefusal(outcome, focused: focused, action: "swapDirection",
                        message: Self.swapRefusedMessage, beep: true)
            return
        }
        workspaceManager.moveWindow(focused.windowID, toWorkspace: otherWorkspace)
        workspaceManager.moveWindow(target.windowID, toWorkspace: workspace)
        cursorManager.warpToCenter(of: focused)
        updateFocusBorder(focused)
        updatePositionCache()
    }

    private func tilingContext(for window: HyprWindow) -> (workspace: Int, screen: NSScreen)? {
        if let layer = scratchpadLayer() {
            guard layer.members.contains(window.windowID) else { return nil }
            return (layer.id.workspace, layer.screen)
        }
        for screen in displayManager.screens {
            let workspace = workspaceManager.workspaceForScreen(screen)
            if tilingEngine.windowIDs(inTreeForWorkspace: workspace, screen: screen).contains(window.windowID) {
                return (workspace, screen)
            }
        }
        guard let screen = displayManager.screen(for: window) ?? displayManager.screens.first else { return nil }
        return (workspaceManager.workspaceForScreen(screen), screen)
    }

    private func swapCandidates(workspace: Int, screen: NSScreen) -> [HyprWindow] {
        let held = tilingEngine.heldWindowIDsSource()
        let layer = scratchpadLayer()
        return tilingEngine.windows(inTreeForWorkspace: workspace, screen: screen).filter { w in
            !stateCache.floatingWindowIDs.contains(w.windowID) && !held.contains(w.windowID)
                && (layer?.members.contains(w.windowID) ?? workspaceManager.isWindowVisible(w.windowID))
        }
    }

    static func knownFrame(_ window: HyprWindow, intended: [CGWindowID: CGRect]) -> CGRect? {
        intended[window.windowID] ?? window.cachedFrame ?? window.windowServerFrame
    }

    private static let swapRefusedMessage = "Not enough room to swap here"

    func rejectSwap(_ window: HyprWindow, reason: String) {
        hyprLog(.debug, .orchestration, "\(reason) — rejected swap")
        NSSound.beep()
        if let frame = window.frame {
            shake(window.windowID, frame: frame, message: Self.swapRefusedMessage)
        }
    }

    private func closeWindow() {
        guard let target = currentFocusedWindow() else { return }
        var closeButton: AnyObject?
        let err = AXUIElementCopyAttributeValue(target.element, kAXCloseButtonAttribute as CFString, &closeButton)
        if err == .success, let button = closeButton, CFGetTypeID(button) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        }
    }

    private func toggleMaximize() {
        guard let focused = currentFocusedWindow(),
              let (workspace, screen) = tilingContext(for: focused) else {
            NSSound.beep()
            return
        }
        if tilingEngine.maximizedWindowID(onWorkspace: workspace, screen: screen) == focused.windowID {
            tilingEngine.endMaximize(onWorkspace: workspace, screen: screen)
            cursorManager.warpToCenter(of: focused)
            finishMaximizeToggle(focused)
            return
        }
        if stateCache.floatingWindowIDs.contains(focused.windowID) {
            guard floatingController.isMaximized(focused.windowID) || canFill(focused, on: screen) else {
                rejectMaximize(focused)
                return
            }
            let isOn = floatingController.toggleMaximized(
                focused, fullFrame: tilingEngine.fullFrame(onWorkspace: workspace, screen: screen), on: screen)
            if let isOn { onFloaterMaximizeChanged(screen, isOn) }
            finishMaximizeToggle(focused)
            return
        }
        guard canFill(focused, on: screen) else {
            rejectMaximize(focused)
            return
        }
        switch tilingEngine.maximize(focused, onWorkspace: workspace, screen: screen) {
        case .maximized: finishMaximizeToggle(focused)
        case .alreadyFills: break
        case .refused: rejectMaximize(focused)
        }
    }

    private func canFill(_ window: HyprWindow, on screen: NSScreen) -> Bool {
        window.isResizable != false && !window.isFullscreen
            && !workspaceManager.isMonitorDisabled(screen)
    }

    private func finishMaximizeToggle(_ window: HyprWindow) {
        updatePositionCache()
        updateFocusBorder(window)
    }

    private func rejectMaximize(_ window: HyprWindow) {
        NSSound.beep()
        if let frame = window.frame {
            focusBorder.flashError(around: frame, windowID: window.windowID,
                                   message: "This window can't fill the screen")
        }
    }

    private func endMaximize(before action: Action) {
        if action == .restoreLayout || action == .retileAll {
            tilingEngine.endAllMaximized()
            return
        }
        guard let focused = currentFocusedWindow() else { return }
        endMaximize(involving: focused)
    }

    func endMaximize(involving window: HyprWindow) {
        if floatingController.isMaximized(window.windowID) {
            floatingController.forgetMaximized(window.windowID)
            if let screen = displayManager.screen(for: window) { onFloaterMaximizeChanged(screen, false) }
        }
        if let location = tilingEngine.maximizeLocation(involving: window.windowID) {
            tilingEngine.endMaximize(onWorkspace: location.workspace, screen: location.screen)
            updatePositionCache()
        }
    }

    private func warpToMenuBar() {
        let cgPoint = displayManager.flippedY(NSEvent.mouseLocation)

        guard let screen = displayManager.screen(at: cgPoint) else { return }
        let frame = screen.frame
        let primaryH = displayManager.primaryScreenHeight

        let menuBarY = primaryH - frame.maxY + 12
        let menuBarX = frame.origin.x + 40
        CGWarpMouseCursorPosition(CGPoint(x: menuBarX, y: menuBarY))
        CGAssociateMouseAndMouseCursorPosition(0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    private func cycleOccupiedWorkspace(delta: Int) {
        guard let screen = screenUnderCursor() else { return }
        let current = workspaceManager.workspaceForScreen(screen)
        let screenSID = workspaceManager.screenID(for: screen)

        let occupied = Set(Constants.workspaceRange.filter { ws in
            guard let home = workspaceManager.homeScreenForWorkspace(ws) else { return false }
            return workspaceManager.screenID(for: home) == screenSID &&
                !workspaceManager.windowIDs(onWorkspace: ws).isEmpty
        })

        if let target = Self.cycleTarget(from: current, delta: delta, occupied: occupied,
                                         total: Constants.workspaceCount) {
            slideSwitch(target, delta > 0) { [weak self] in self?.workspaceOrchestrator.switchWorkspace(target) }
        }
    }

    static func cycleTarget(from current: Int, delta: Int, occupied: Set<Int>, total: Int) -> Int? {
        guard !occupied.isEmpty, delta != 0 else { return nil }
        let step = delta > 0 ? 1 : -1
        let steps = 1 + Int((delta.magnitude - 1) % UInt(occupied.count))
        var candidate = current
        for _ in 0..<steps {
            repeat {
                candidate = (candidate - 1 + step + total) % total + 1
            } while !occupied.contains(candidate)
        }
        return candidate
    }

    private func toggleFloating() {
        guard let focused = currentFocusedWindow(),
              let screen = displayManager.screen(for: focused) ?? displayManager.screens.first else { return }
        let workspace = workspaceManager.workspaceForScreen(screen)
        floatingController.toggle(focused, on: screen, in: workspace)
    }

    private func resizeInDirection(_ direction: Direction) {
        guard let focused = currentFocusedWindow(),
              !stateCache.floatingWindowIDs.contains(focused.windowID),
              let (workspace, screen) = tilingContext(for: focused) else { return }

        let outcome = tilingEngine.resizeInDirection(focused, direction: direction,
                                                     onWorkspace: workspace, screen: screen)
        if ScratchpadID.isScratchpad(workspace) { scratchpadLayoutChanged() }
        updatePositionCache()
        showRefusal(outcome, focused: focused, action: "resizeDirection", message: Self.layoutRefusedMessage)
    }

    private func toggleSplit() {
        guard let focused = currentFocusedWindow(),
              let (workspace, screen) = tilingContext(for: focused) else { return }

        hyprLog(.debug, .orchestration, "toggleSplit on '\(focused.title ?? "?")'")

        let outcome = tilingEngine.toggleSplit(focused, onWorkspace: workspace, screen: screen)
        if ScratchpadID.isScratchpad(workspace) { scratchpadLayoutChanged() }
        updatePositionCache()
        showRefusal(outcome, focused: focused, action: "toggleSplit", message: Self.layoutRefusedMessage)
    }

    static func refusalTarget(_ outcome: TilingEngine.LayoutApplicationOutcome?,
                              _ focusedID: CGWindowID) -> CGWindowID? {
        let reason: FrameSizingFailure
        switch outcome {
        case nil, .accepted: return nil
        case let .rejectedRestored(r, _, _): reason = r
        case let .degraded(r, _, _, _, progress):
            if progress.keptWithoutRollback { return nil }
            reason = r
        }
        let named = reason.refusingWindowIDs
        switch named.count {
        case 0: return nil
        case 1: return named[0]
        default: return focusedID
        }
    }

    private static let layoutRefusedMessage = "Won't fit this layout"

    private func showRefusal(_ outcome: TilingEngine.LayoutApplicationOutcome?,
                             focused: HyprWindow, action: String, message: String,
                             beep: Bool = false) {
        guard let outcome, let reason = TilingEngine.failure(of: outcome) else { return }
        guard let id = Self.refusalTarget(outcome, focused.windowID) else {
            hyprLog(.notice, .orchestration, "\(action) refused without a shake: reason=\(reason.trace)"
                    + " — nothing turned the layout down")
            return
        }
        let frame = outcome.actualFrames[id]
            ?? stateCache.cachedWindows[id]?.frame
            ?? (id == focused.windowID ? focused.frame : nil)
        guard let frame else {
            hyprLog(.notice, .orchestration, "\(action) refused: wid=\(id) reason=\(reason.trace) — no frame to shake")
            return
        }
        hyprLog(.notice, .orchestration, "\(action) refused: shaking wid=\(id) reason=\(reason.trace)")
        if beep { NSSound.beep() }
        shake(id, frame: frame, message: message)
    }

    private func shake(_ id: CGWindowID, frame: CGRect, message: String) {
        if let layoutRefused {
            layoutRefused(id, frame, message)
        } else {
            focusBorder.flashError(around: frame, windowID: id, message: message)
        }
    }
}

enum DirectionalGeometry {
    static func frame(for windowID: CGWindowID, intended: [CGWindowID: CGRect],
                      actual: CGRect?) -> CGRect? {
        intended[windowID] ?? actual
    }

    static func frame(for window: HyprWindow, intended: [CGWindowID: CGRect],
                      listed: [CGWindowID: CGRect]?) -> CGRect? {
        if let rect = intended[window.windowID] { return rect }
        if let server = listed?[window.windowID], server.width > 1, server.height > 1 { return server }
        return window.frame
    }

    static func focusCandidates(_ windows: [HyprWindow], onScreen: [CGWindowID: CGRect]?,
                                isEligible: (CGWindowID) -> Bool) -> [HyprWindow] {
        windows.filter { w in
            (onScreen.map { $0[w.windowID] != nil } ?? true) && isEligible(w.windowID)
        }.sorted { $0.windowID < $1.windowID }
    }
}
