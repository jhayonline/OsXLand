import Cocoa

final class TiledDragController {
    private let config: UserConfig
    private let displayManager: DisplayManager
    private let tilingEngine: TilingEngine
    private let workspaceManager: WorkspaceManager
    private let stateCache: WindowStateCache
    private let minimaRevalidation: MinimaRevalidation
    private let scratchpad: ScratchpadController
    private let focusController: FocusStateController
    private let focusBorder: FocusBorder
    private let focusBrackets: FocusBrackets
    private let tiledDragFeedback: TiledDragFeedbackCoordinator

    private var tiledDragHandler: TiledDragHandler!

    private let dropPreviewPanel = TiledDropPreviewPanel()
    private lazy var dropPreview = TiledDragPreviewSession(presenter: .init(
        show: { [weak self] rect in self?.dropPreviewPanel.show(rect) },
        hide: { [weak self] in self?.dropPreviewPanel.hide() }))
    private var dropPreviewTargets: [CGDirectDisplayID: (workspace: Int, target: TiledDragCrossTarget)] = [:]

    var isManagerRunning: () -> Bool = { false }
    var pressPoint: () -> CGPoint? = { nil }
    var releaseRequestsSwap: () -> Bool = { false }
    var visibleFloatingWindows: () -> [HyprWindow] = { [] }
    var pressHit: (CGPoint) -> WindowStacking.Hit? = { _ in nil }
    var acceptTiledDragCapture: ([CGWindowID: CGRect]) -> Void = { _ in }
    var isFullscreenSuppressed: (HyprWindow) -> Bool = { _ in false }
    var refreshDimming: (_ tiledRects: [CGWindowID: CGRect]) -> Void = { _ in }
    var schedulePoll: () -> Void = {}

    private var isRunning: Bool { isManagerRunning() }

    init(config: UserConfig,
         displayManager: DisplayManager,
         tilingEngine: TilingEngine,
         workspaceManager: WorkspaceManager,
         stateCache: WindowStateCache,
         minimaRevalidation: MinimaRevalidation,
         scratchpad: ScratchpadController,
         focusController: FocusStateController,
         focusBorder: FocusBorder,
         focusBrackets: FocusBrackets,
         feedback: TiledDragFeedbackCoordinator) {
        self.config = config
        self.displayManager = displayManager
        self.tilingEngine = tilingEngine
        self.workspaceManager = workspaceManager
        self.stateCache = stateCache
        self.minimaRevalidation = minimaRevalidation
        self.scratchpad = scratchpad
        self.focusController = focusController
        self.focusBorder = focusBorder
        self.focusBrackets = focusBrackets
        self.tiledDragFeedback = feedback
        self.tiledDragHandler = makeTiledDragHandler()
    }

    var isFinishingDrag: Bool { tiledDragHandler.isFinishingDrag }
    var pressedTileID: CGWindowID? { tiledDragHandler.pressSnapshot?.draggedID }

    func handleMouseDown(at point: CGPoint) { tiledDragHandler.handleMouseDown(at: point) }
    func handleMouseUp(_ release: TiledDragRelease) { tiledDragHandler.handleMouseUp(release) }
    func cancel() { tiledDragHandler.cancel() }

    func refreshPreview() { dropPreview.refresh() }

    func endTiledDropPreview() {
        dropPreview.end()
        dropPreviewTargets = [:]
    }

    static func pressOccluders(at point: CGPoint, hit: WindowStacking.Hit?,
                               floaters: [HyprWindow]) -> [HyprWindow]? {
        guard case .window(let front)? = hit else { return floaters }
        if floaters.contains(where: { $0.windowID == front }) { return nil }
        for floater in floaters {
            guard let ax = floater.frame, ax.contains(point) else { continue }
            hyprLog(.notice, .tiling, "tiled drag press: window list has \(front) in front at "
                    + "(\(Int(point.x)),\(Int(point.y))), floater \(floater.windowID)'s AX frame \(ax) "
                    + "also holds it; following the window list")
        }
        return []
    }

    private func makeTiledDragHandler() -> TiledDragHandler {
        TiledDragHandler(
            capture: { [weak self] point, publish in
                guard let self, self.isRunning,
                      let screen = self.exactScreen(containing: point) else {
                    return .ineligible(.noTarget)
                }
                let displayID = Self.tiledDragDisplayID(screen)
                guard let occluding = Self.pressOccluders(at: point, hit: self.pressHit(point),
                                                          floaters: self.visibleFloatingWindows()) else {
                    return .ineligible(.noTarget)
                }
                return self.tilingEngine.captureTiledDrag(
                    pointer: point,
                    occludingWindows: occluding,
                    currentLocation: { [weak self] in
                        guard let self, self.isRunning else { return nil }
                        let matches = self.displayManager.screens.filter {
                            Self.tiledDragDisplayID($0) == displayID
                        }
                        guard matches.count == 1, let screen = matches.first,
                              let workspace = self.tiledDragWorkspace(on: screen) else { return nil }
                        return (workspace, screen, self.stateCache.floatingWindowIDs)
                    },
                    onCapturedFrames: publish)
            },
            drop: { [weak self] snapshot, mode in
                guard let self, self.isRunning else { return .superseded }
                var releaseLocation: () -> (workspace: Int, screen: NSScreen,
                                            floatingIDs: Set<CGWindowID>)? = { nil }
                if case let .crossMonitor(pointer, _) = mode {
                    releaseLocation = self.tiledDragReleaseLocation(pointer, leaving: snapshot)
                }
                let outcome = self.tilingEngine.dropTiledDrag(
                    snapshot,
                    mode: mode,
                    currentLocation: { [weak self] in self?.tiledDragLocation(for: snapshot) },
                    releaseLocation: releaseLocation)
                if case let .acrossTrees(.committed, cross) = outcome {
                    for (id, workspace) in cross.moves.sorted(by: { $0.key < $1.key }) {
                        self.workspaceManager.moveWindow(id, toWorkspace: workspace)
                        self.minimaRevalidation.cancel(id, reason: "tiled drag across monitors")
                    }
                }
                return outcome
            },
            resolveTarget: { [weak self] pointer, snapshot in
                let onSourceTiles = snapshot.context.usableFrame.contains(pointer)
                let target = TiledDropPlanner.sameTreeTarget(
                    pointer: pointer, draggedID: snapshot.draggedID,
                    sourceTiles: snapshot.context.usableFrame, sourceSlots: snapshot.originalFrames)
                self?.noteTiledDragRelease(pointer, snapshot: snapshot,
                                           onSourceTiles: onSourceTiles, target: target)
                return target
            },
            schedule: { delay, work in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            },
            capturedFrames: { [weak self] frames in self?.acceptTiledDragCapture(frames) },
            readCache: { [weak self] in self?.stateCache.tiledPositions ?? [:] },
            writeCache: { [weak self] frames in self?.stateCache.tiledPositions = frames },
            completion: { [weak self] completion in self?.completeTiledDrag(completion) },
            captureFailure: { [weak self] result in self?.reportTiledDragCaptureFailure(result) },
            isCrossMonitor: { [weak self] pointer, snapshot in
                guard let self, let screen = self.exactFullScreen(containing: pointer) else {
                    return false
                }
                return Self.tiledDragDisplayID(screen) != snapshot.context.physicalDisplayID
            })
    }

    func updateTiledDropPreview(_ event: NSEvent) {
        let point = TiledDragEvent.point(event: event, primaryHeight: displayManager.primaryScreenHeight)
        if !dropPreview.isActive {
            guard isRunning, config.enabled, let snapshot = tiledDragHandler.pressSnapshot,
                  TiledDragEvent.isDrag(from: pressPoint(), to: point, sawDragEvent: true) else {
                return
            }
            dropPreviewTargets = [:]
            dropPreviewPanel.primaryScreenHeight = displayManager.primaryScreenHeight
            dropPreviewPanel.accentColor = config.resolvedDropPreviewColor
            dropPreviewPanel.cornerRadius = config.windowCornerRadius
            dropPreview.begin { [weak self] point in
                self?.tiledDropPreviewFrame(at: point, snapshot: snapshot)
            }
        }
        dropPreview.move(to: point)
    }

    private func tiledDropPreviewFrame(at point: CGPoint, snapshot: TiledDragSnapshot) -> CGRect? {
        guard isRunning, tiledDragHandler.pressSnapshot?.generation == snapshot.generation,
              tilingEngine.currentLayoutGeneration == snapshot.generation,
              tiledDragGesture(snapshot) == .move else { return nil }
        let swap = releaseRequestsSwap()
        var release = TiledDropRelease.source
        var target: TiledDragCrossTarget?
        if let screen = exactFullScreen(containing: point),
           Self.tiledDragDisplayID(screen) != snapshot.context.physicalDisplayID {
            let found = dropPreviewTarget(on: screen, snapshot: snapshot)
            target = found?.target
            release = .otherMonitor(slots: found?.slots)
        }
        let plan = TiledDropPlanner.plan(pointer: point, draggedID: snapshot.draggedID,
                                         sourceTiles: snapshot.context.usableFrame,
                                         sourceSlots: snapshot.originalFrames, release: release)
        return tilingEngine.tiledDragPreviewFrame(snapshot, plan: plan, swap: swap, target: target)
    }

    private func dropPreviewTarget(on screen: NSScreen, snapshot: TiledDragSnapshot)
        -> (target: TiledDragCrossTarget, slots: [CGWindowID: CGRect])? {
        let displayID = Self.tiledDragDisplayID(screen)
        guard case let .workspace(workspace) = tiledDragReleasePolicy(on: screen) else {
            dropPreviewTargets[displayID] = nil
            return nil
        }
        if let cached = dropPreviewTargets[displayID], cached.workspace == workspace,
           cached.target.currentContext() == cached.target.context {
            return (cached.target, Self.slots(of: cached.target))
        }
        guard let found = tilingEngine.tiledDragPreviewTarget(
            for: snapshot, location: (workspace, screen, stateCache.floatingWindowIDs)) else {
            dropPreviewTargets[displayID] = nil
            return nil
        }
        dropPreviewTargets[displayID] = (workspace, found)
        return (found, Self.slots(of: found))
    }

    private static func slots(of target: TiledDragCrossTarget) -> [CGWindowID: CGRect] {
        TiledDropPlanner.slots(of: target.tree, in: target.context.usableFrame,
                               gap: target.context.gap, padding: target.context.padding)
    }

    private func tiledDragGesture(_ snapshot: TiledDragSnapshot) -> TiledDragGesture? {
        WindowStacking.bounds(of: snapshot.draggedID).map(snapshot.gesture(to:))
    }

    private func exactScreen(containing point: CGPoint) -> NSScreen? {
        let matches = displayManager.screens.filter { displayManager.cgRect(for: $0).contains(point) }
        return matches.count == 1 ? matches[0] : nil
    }

    private func noteTiledDragRelease(_ pointer: CGPoint, snapshot: TiledDragSnapshot,
                                      onSourceTiles: Bool, target: TiledDragTarget?) {
        func describe(_ screen: NSScreen?) -> String {
            guard let screen else { return "none" }
            return "'\(screen.localizedName)' display=\(Self.tiledDragDisplayID(screen)) "
                + "full=\(displayManager.cgFullRect(for: screen))"
        }
        let source = displayManager.screens.first {
            Self.tiledDragDisplayID($0) == snapshot.context.physicalDisplayID
        }
        var slots = snapshot.originalFrames
        slots.removeValue(forKey: snapshot.draggedID)
        let tiles = onSourceTiles
            ? " tiles=[\(TiledDragTargetResolver.trace(pointer: pointer, slots: slots))]" : ""
        hyprLog(.debug, .tiling, "tiled drag release: dragged=\(snapshot.draggedID) "
                + String(format: "point=cg(%g,%g) ", Double(pointer.x), Double(pointer.y))
                + "source=ws\(snapshot.context.workspace) on \(describe(source)) "
                + "sourceTiles=\(snapshot.context.usableFrame) onSourceTiles=\(onSourceTiles) "
                + "release=\(describe(exactFullScreen(containing: pointer))) "
                + "sameTree=\(target.map { "\($0.windowID) \($0.edge)" } ?? "none")" + tiles)
    }

    private func exactFullScreen(containing point: CGPoint) -> NSScreen? {
        let matches = displayManager.screens.filter { displayManager.cgFullRect(for: $0).contains(point) }
        return matches.count == 1 ? matches[0] : nil
    }

    private func tiledDragReleaseLocation(_ pointer: CGPoint, leaving snapshot: TiledDragSnapshot)
        -> () -> (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)? {
        guard let screen = exactFullScreen(containing: pointer) else {
            hyprLog(.notice, .tiling, "tiled drag across monitors refused: release point on no screen")
            return { nil }
        }
        let displayID = Self.tiledDragDisplayID(screen)
        guard displayID != snapshot.context.physicalDisplayID else { return { nil } }
        let policy = tiledDragReleasePolicy(on: screen)
        guard case let .workspace(workspace) = policy else {
            if case let .refused(reason) = policy {
                hyprLog(.notice, .tiling, "tiled drag across monitors refused on "
                        + "\(screen.localizedName): \(reason)")
            }
            return { nil }
        }
        return { [weak self] in
            guard let self, self.isRunning else { return nil }
            let matches = self.displayManager.screens.filter { Self.tiledDragDisplayID($0) == displayID }
            guard matches.count == 1, let current = matches.first,
                  self.tiledDragReleasePolicy(on: current) == .workspace(workspace) else { return nil }
            return (workspace, current, self.stateCache.floatingWindowIDs)
        }
    }

    private func tiledDragReleasePolicy(on screen: NSScreen) -> TiledDragReleasePolicy {
        TiledDragReleasePolicy.resolve(
            monitorDisabled: workspaceManager.isMonitorDisabled(screen),
            scratchpadVisible: scratchpad.isVisible,
            visibleWorkspace: { workspaceManager.workspaceForScreen(screen) })
    }

    private func tiledDragLocation(for snapshot: TiledDragSnapshot)
        -> (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)? {
        guard isRunning else { return nil }
        let screens = displayManager.screens.filter {
            Self.tiledDragDisplayID($0) == snapshot.context.physicalDisplayID
        }
        guard screens.count == 1, let screen = screens.first,
              tiledDragWorkspace(on: screen) == snapshot.context.workspace,
              snapshot.context.memberIDs.allSatisfy({
                  workspaceManager.workspaceFor($0) == snapshot.context.workspace
              }) else { return nil }
        return (snapshot.context.workspace, screen, stateCache.floatingWindowIDs)
    }

    private func tiledDragWorkspace(on screen: NSScreen) -> Int? {
        if let layer = scratchpad.visibleLayer {
            guard Self.tiledDragDisplayID(layer.screen) == Self.tiledDragDisplayID(screen) else { return nil }
            return layer.id.workspace
        }
        return workspaceManager.workspaceForScreen(screen)
    }

    static func tiledDragDisplayID(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value ?? 0
    }

    private func completeTiledDrag(_ completion: TiledDragCompletion) {
        let affected = completion.snapshot.context.memberIDs
        var outcome = completion.outcome
        var crossTree: TiledDragCrossTree?
        if case let .acrossTrees(result, cross) = completion.outcome {
            outcome = result
            crossTree = cross
        }
        tiledDragFeedback.noteDropFinished(outcome, completion: completion,
                                           crossTree: crossTree, affected: affected)
        let scope = crossTree == nil ? "" : " across monitors"
        hyprLog(.debug, .tiling, "tiled drag result: dragged=\(completion.snapshot.draggedID) "
                + "members=\(affected.union(crossTree?.target.memberIDs ?? []).sorted()) "
                + "outcome=\(Self.outcomeName(completion.outcome))")
        switch outcome {
        case let .rejectedRestored(reason, frames):
            hyprLog(.notice, .tiling, "tiled drag\(scope) rejected and restored: reason=\(reason.trace) actual=\(frames)")
        case let .degraded(candidateReason, restorationReason, frames, progress):
            let candidate = candidateReason?.trace ?? "nil"
            let restoration = restorationReason?.trace ?? "nil"
            let written = (progress?.possiblyWritten ?? []).sorted()
            hyprLog(.notice, .tiling, "tiled drag\(scope) degraded: candidate=\(candidate) restoration=\(restoration) "
                    + "written=\(written) actual=\(frames)")
        case .committed, .superseded, .ignored, .acrossTrees: break
        }
        switch outcome {
        case .superseded, .ignored: return
        case .committed, .rejectedRestored, .degraded, .acrossTrees: break
        }
        var committedAcross: [CGWindowID: CGRect]?
        if crossTree != nil, case let .committed(_, frames, _) = outcome {
            focusController.recordFocus(completion.snapshot.draggedID,
                                        reason: "tiled drag across monitors")
            committedAcross = frames
        }
        if ScratchpadID.isScratchpad(completion.snapshot.context.workspace) {
            scratchpad.syncTiledFrames()
        }
        let actions = TiledDragCachePolicy.actions(for: completion.outcome,
                                                   draggedID: completion.snapshot.draggedID,
                                                   affectedIDs: affected)
        for (id, action) in actions {
            switch action {
            case let .refresh(frame): stateCache.cachedWindows[id]?.cachedFrame = frame
            case .invalidate: stateCache.cachedWindows[id]?.cachedFrame = nil
            case .preserve: break
            }
        }
        if let id = focusBorder.trackedWindowID, let action = actions[id] {
            switch action {
            case let .refresh(frame): focusBorder.updatePosition(frame)
            case .invalidate: focusBorder.hide()
            case .preserve: break
            }
        }
        if let id = focusBrackets.trackedWindowID, let action = actions[id] {
            switch action {
            case let .refresh(frame): if focusBrackets.isVisible { focusBrackets.updatePosition(frame) }
            case .invalidate: focusBrackets.hide()
            case .preserve: break
            }
        }
        let draggedID = completion.snapshot.draggedID
        if let frame = committedAcross?[draggedID], config.showFocusBorder,
           let window = stateCache.cachedWindows[draggedID],
           !isFullscreenSuppressed(window) {
            focusBorder.accentCGColor = config.resolvedFocusBorderColor.cgColor
            focusBorder.show(around: frame, windowID: draggedID)
        }
        if committedAcross != nil {
            NotificationCenter.default.post(name: .osXLandWorkspaceChanged, object: nil)
        }
        refreshDimming(stateCache.tiledPositions)
        switch TiledDragFeedbackPolicy.feedback(for: completion.outcome) {
        case .rejected:
            NSSound.beep()
            let frame = completion.snapshot.originalFrames[completion.snapshot.draggedID]
                ?? completion.snapshot.context.usableFrame
            focusBorder.flashError(around: frame, windowID: completion.snapshot.draggedID,
                                   message: "Arrangement rejected; previous positions restored")
        case .degraded:
            tiledDragFeedback.deferDegraded(completion, crossTree: crossTree, affected: affected)
            hyprLog(.notice, .tiling, "tiled drag degraded feedback deferred until reconciliation")
            schedulePoll()
        case nil:
            break
        }
    }

    private static func outcomeName(_ outcome: TiledDragDropOutcome) -> String {
        switch outcome {
        case .ignored: return "ignored"
        case .committed: return "committed"
        case .rejectedRestored: return "rejectedRestored"
        case .degraded: return "degraded"
        case .superseded: return "superseded"
        case let .acrossTrees(result, cross):
            return "acrossTrees(\(outcomeName(result)) ws\(cross.target.workspace))"
        }
    }

    private func reportTiledDragCaptureFailure(_ result: TiledDragCaptureResult) {
        guard case let .unknown(reason) = result, let point = pressPoint() else { return }
        hyprLog(.notice, .tiling, "tiled drag capture failed: reason=\(reason)")
        NSSound.beep()
        focusBorder.flashError(around: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2),
                               windowID: 0, message: "Could not verify window positions")
    }
}
