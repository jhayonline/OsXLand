import Cocoa

final class WindowPlacement {
    private let config: UserConfig
    private let accessibility: AccessibilityManager
    private let displayManager: DisplayManager
    private let workspaceManager: WorkspaceManager
    private let tilingEngine: TilingEngine
    private let stateCache: WindowStateCache
    private let floatingController: FloatingWindowController
    private let scratchpad: ScratchpadController
    private let actionDispatcher: ActionDispatcher
    private let workspaceOrchestrator: WorkspaceOrchestrator

    init(config: UserConfig,
         accessibility: AccessibilityManager,
         displayManager: DisplayManager,
         workspaceManager: WorkspaceManager,
         tilingEngine: TilingEngine,
         stateCache: WindowStateCache,
         floatingController: FloatingWindowController,
         scratchpad: ScratchpadController,
         actionDispatcher: ActionDispatcher,
         workspaceOrchestrator: WorkspaceOrchestrator) {
        self.config = config
        self.accessibility = accessibility
        self.displayManager = displayManager
        self.workspaceManager = workspaceManager
        self.tilingEngine = tilingEngine
        self.stateCache = stateCache
        self.floatingController = floatingController
        self.scratchpad = scratchpad
        self.actionDispatcher = actionDispatcher
        self.workspaceOrchestrator = workspaceOrchestrator
    }

    func classifyAndAssign(_ allWindows: [HyprWindow]) {
        tilingEngine.primeMinimumSizes(allWindows)
        for w in allWindows {
            let firstSight = !stateCache.knownWindowIDs.contains(w.windowID)
            if let frame = w.frame, stateCache.originalFrames[w.windowID] == nil {
                let onScreen = displayManager.screens.contains { screen in
                    frame.isSubstantiallyVisible(on: displayManager.cgRect(for: screen))
                }
                if onScreen {
                    stateCache.originalFrames[w.windowID] = frame
                }
            }
            stateCache.cachedWindows[w.windowID] = w
            stateCache.knownWindowIDs.insert(w.windowID)
            stateCache.windowOwners[w.windowID] = w.ownerPID

            if firstSight, !w.isQuickLookPanel, !w.isPopUpWindow, FloatingAdmissionPolicy.floatsAsFilePanel(
                rule: w.floatingVerdict(floatingController.ruleBook), isFilePanel: { w.isFilePanel }) {
                stateCache.filePanelWindowIDs.insert(w.windowID)
            }

            if let reason = floatingController.autoFloatReason(
                w, excludedBundleIDs: Set(config.excludedBundleIDs), floatingRules: config.floatingRules
            ), !stateCache.floatingWindowIDs.contains(w.windowID) {
                stateCache.setFloating(true, window: w)
                hyprLog(.debug, .lifecycle, "auto-float \(reason.rawValue): '\(w.title ?? "?")'")
            }

            if let screen = displayManager.screen(for: w), workspaceManager.isMonitorDisabled(screen) {
                if !stateCache.floatingWindowIDs.contains(w.windowID) {
                    stateCache.setFloating(true, window: w)
                    hyprLog(.debug, .lifecycle, "auto-float on disabled monitor: '\(w.title ?? "?")'")
                }
                continue
            }

            assignToScreenWorkspace(w)
        }
    }

    func distributeWindowsAcrossWorkspaces(_ allWindows: [HyprWindow]) {
        hyprLog(.notice, .lifecycle, "distributeWindowsAcrossWorkspaces ENTER — full redistribute about to run (this rewrites workspace assignments)")
        let screens = workspaceManager.enabledScreensLeftToRight()
        guard !screens.isEmpty else { return }

        let allWids = Set(allWindows.map { $0.windowID })

        placeScratchpadPins(allWindows)

        let excluded = Set(config.excludedBundleIDs)
        let rules = config.floatingRules
        let keepFloating = Set(allWindows.filter {
            RetileAllPlanner.shouldRemainFloating(
                isAutoFloat: floatingController.shouldAutoFloat($0, excludedBundleIDs: excluded,
                                                                floatingRules: rules),
                isOnDisabledMonitor: displayManager.screen(for: $0).map(workspaceManager.isMonitorDisabled) == true
            )
        }.map { $0.windowID })
        for wid in stateCache.floatingWindowIDs where !keepFloating.contains(wid) && allWids.contains(wid) {
            if scratchpad.contains(wid) { continue }
            stateCache.floatingWindowIDs.remove(wid)
            if let w = allWindows.first(where: { $0.windowID == wid }) {
                w.isFloating = false
            }
        }

        let excludedWids = stateCache.floatingWindowIDs
            .union(stateCache.hiddenWindowIDs)
            .union(scratchpad.allMembers)
        let tilingWids = RetileAllPlanner.eligibleWindowIDs(
            workspaceAssignments: workspaceManager.regularWorkspaceWindowIDs(),
            discoveredWindowIDs: allWids,
            excludedWindowIDs: excludedWids
        )

        placePinnedFloaters(allWindows)

        guard !tilingWids.isEmpty else { return }

        let plan = startupPlacement(windowIDs: tilingWids, windows: allWindows, screens: screens)
        for workspace in plan.assignments.keys.sorted() {
            for windowID in plan.assignments[workspace] ?? [] {
                workspaceManager.assignWindow(windowID, toWorkspace: workspace)
            }
        }

        for wid in plan.overflow {
            stateCache.floatingWindowIDs.insert(wid)
            if let w = allWindows.first(where: { $0.windowID == wid }) {
                w.isFloating = true
                if let original = stateCache.originalFrames[wid] {
                    w.placeFloating(original, reason: "all workspaces full, original frame",
                                    displayManager: displayManager)
                }
                hyprLog(.debug, .lifecycle, "all workspaces full — auto-floating '\(w.title ?? "?")'")
            }
        }

        for wid in tilingWids where !stateCache.floatingWindowIDs.contains(wid) {
            guard let assignedWs = workspaceManager.workspaceFor(wid),
                  !workspaceManager.isWorkspaceVisible(assignedWs) else { continue }
            if let w = allWindows.first(where: { $0.windowID == wid }) {
                let screen = workspaceManager.homeScreenForWorkspace(assignedWs) ?? screens[0]
                workspaceManager.hideInCorner(w, on: screen)
            }
        }

        hyprLog(.debug, .lifecycle, "distributed \(tilingWids.count) windows across \(plan.assignments.count) slot(s), \(screens.count) monitor(s)")
    }

    private func placeScratchpadPins(_ allWindows: [HyprWindow]) {
        guard !config.windowRules.isEmpty else { return }
        for window in allWindows {
            guard let target = actionDispatcher.homeScratchpad(for: window),
                  !stateCache.hiddenWindowIDs.contains(window.windowID),
                  displayManager.screen(for: window).map(workspaceManager.isMonitorDisabled) != true else { continue }
            scratchpad.adoptPinned(window, into: target, summon: false)
        }
    }

    private func placePinnedFloaters(_ allWindows: [HyprWindow]) {
        guard !config.windowRules.isEmpty else { return }
        let byID = Dictionary(allWindows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = stateCache.floatingWindowIDs.filter { id in
            guard let window = byID[id], !stateCache.hiddenWindowIDs.contains(id),
                  !scratchpad.contains(id) else { return false }
            return displayManager.screen(for: window).map(workspaceManager.isMonitorDisabled) != true
        }
        let moves = RetileAllPlanner.pinnedFloaterMoves(
            floatingWindowIDs: Array(candidates),
            workspaceFor: workspaceManager.workspaceFor,
            pinnedWorkspaceFor: { [self] id in byID[id].flatMap(actionDispatcher.pinnedWorkspace(for:)) }
        )
        for move in moves {
            guard let window = byID[move.windowID] else { continue }
            workspaceManager.moveWindow(move.windowID, toWorkspace: move.to)
            workspaceOrchestrator.placePinnedFloater(window, onWorkspace: move.to, fromWorkspace: move.from)
        }
    }

    private func assignToScreenWorkspace(_ window: HyprWindow) {
        guard workspaceManager.workspaceFor(window.windowID) == nil else { return }
        if let screen = displayManager.screen(for: window) ?? displayManager.screens.first {
            let ws = workspaceManager.workspaceForScreen(screen)
            workspaceManager.assignWindow(window.windowID, toWorkspace: ws)
        }
    }

    func prepareResume(_ allWindows: [HyprWindow]) {
        for w in allWindows where stateCache.floatingWindowIDs.contains(w.windowID) {
            guard let ws = workspaceManager.workspaceFor(w.windowID),
                  !workspaceManager.isWorkspaceVisible(ws) else { continue }
            workspaceManager.saveFloatingFrame(w)
        }
        reparkHiddenWorkspaceWindows(allWindows)
    }

    func reparkHiddenWorkspaceWindows(_ allWindows: [HyprWindow]) {
        for w in allWindows {
            guard let ws = workspaceManager.workspaceFor(w.windowID),
                  !workspaceManager.isWorkspaceVisible(ws),
                  let screen = workspaceManager.homeScreenForWorkspace(ws) ?? displayManager.screens.first
            else { continue }
            workspaceManager.hideInCorner(w, on: screen)
        }
    }

    func repairParkedWindows(_ allWindows: [HyprWindow]) {
        for w in allWindows {
            guard let ws = workspaceManager.workspaceFor(w.windowID),
                  !workspaceManager.isWorkspaceVisible(ws),
                  let frame = w.frame
            else { continue }
            let substantiallyVisible = displayManager.screens.contains { screen in
                frame.isSubstantiallyVisible(on: displayManager.cgRect(for: screen))
            }
            guard substantiallyVisible, workspaceManager.isInNativeFullScreen(w) != true,
                  let screen = workspaceManager.homeScreenForWorkspace(ws) ?? displayManager.screens.first
            else { continue }
            hyprLog(.notice, .lifecycle, "park repair: '\(w.title ?? "?")' (\(w.windowID)) on hidden ws\(ws) reads visible — re-parking")
            if stateCache.floatingWindowIDs.contains(w.windowID),
               workspaceManager.savedFloatingFrame(for: w.windowID) == nil {
                workspaceManager.setSavedFloatingFrame(frame, for: w.windowID)
                hyprLog(.notice, .lifecycle, "park repair: \(w.windowID) had no saved frame — saved \(frame) for the reveal")
            }
            workspaceManager.hideInCorner(w, on: screen)
        }
        workspaceOrchestrator.repairUnrevealedFloaters(allWindows)
    }

    private func startupPlacement(windowIDs: [CGWindowID], windows: [HyprWindow], screens: [NSScreen]) -> RetileAllPlan {
        let byID = Dictionary(windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let frames = Dictionary(uniqueKeysWithValues: windows.compactMap { window in
            window.frame.map { (window.windowID, $0) }
        })
        let focusedID = accessibility.getFocusedWindow()?.windowID
        let order = { (ids: [CGWindowID]) in
            RetileAllPlanner.startupWindowOrder(windowIDs: ids, framesByID: frames, focusedWindowID: focusedID)
        }
        let pinned = RetileAllPlanner.pinnedStartupBatches(
            windowIDs: windowIDs,
            pinnedWorkspaceFor: { [self] id in
                (byID[id] ?? stateCache.cachedWindows[id]).flatMap(actionDispatcher.pinnedWorkspace(for:))
            },
            order: order
        )
        let screenBatches = screens.map { screen in
            let localIDs = pinned.unpinned.filter { id in
                let assignedHome = workspaceManager.workspaceFor(id).flatMap(workspaceManager.homeScreenForWorkspace)
                let home = assignedHome ?? byID[id].flatMap(displayManager.screen(for:)) ?? screens[0]
                return home == screen
            }
            return RetileAllBatch(
                preferredWorkspace: workspaceManager.workspaceForScreen(screen),
                windowIDs: order(localIDs)
            )
        }
        let batches = pinned.batches + screenBatches
        let reserved = Dictionary(uniqueKeysWithValues: Constants.workspaceRange.map { workspace in
            (workspace, workspaceManager.windowIDs(onWorkspace: workspace)
                .intersection(stateCache.reservedHiddenWindowIDs)
                .subtracting(stateCache.floatingWindowIDs))
        })
        return RetileAllPlanner.admitStartupBatches(
            batches,
            workspaceCount: workspaceManager.workspaceCount,
            reservedAssignments: reserved
        ) { [self] workspace in
            guard let home = workspaceManager.homeScreenForWorkspace(workspace),
                  screens.contains(home) else { return 0 }
            return RetileAllPlanner.workspaceCapacity(maxDepth: tilingEngine.maxDepth(for: home))
        }
    }
}
