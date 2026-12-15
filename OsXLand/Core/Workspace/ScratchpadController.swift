import Cocoa

final class ScratchpadController {
    enum EntryMode: Equatable { case preserve, tiled, floating }

    static func entryMode(isExistingMember: Bool, tileByDefault: Bool) -> EntryMode {
        if isExistingMember { return .preserve }
        return tileByDefault ? .tiled : .floating
    }

    static let scrimIntensity: CGFloat = 0.45
    var tiledRegionInset: CGFloat = UserConfigDefaults.scratchpadRegionInset
    var tileNewMembers: Bool = UserConfigDefaults.scratchpadTileByDefault
    private let showGraceSec: TimeInterval = 0.75

    enum DismissReason: String {
        case toggle, clickOutside, activationChange, workspaceAction, displayChange
    }

    private let workspaceManager: WorkspaceManager
    private let stateCache: WindowStateCache
    private let accessibility: AccessibilityManager
    private let displayManager: DisplayManager
    private let tilingEngine: TilingEngine
    private let focusController: FocusStateController
    private let focusBorder: FocusBorder
    private let suppressions: SuppressionRegistry

    var screenUnderCursor: () -> NSScreen? = { NSScreen.main }
    var currentFocusedWindow: () -> HyprWindow? = { nil }
    var updatePositionCache: () -> Void = {}
    var updateFocusBorder: (HyprWindow) -> Void = { _ in }
    var refocusUnderCursor: () -> Void = {}
    var isNeverTile: (HyprWindow) -> Bool = { _ in false }
    var noteManualChoice: (CGWindowID, Bool) -> Void = { _, _ in }
    var raiseScrim: () -> Void = {}
    var lowerScrimBelow: (CGWindowID) -> Void = { _ in }
    var retile: ((() -> Void)?, (() -> Void)?) -> Void = { prepare, completion in
        prepare?(); completion?()
    }
    var homeScratchpad: (CGWindowID) -> ScratchpadID? = { _ in nil }
    var scratchpadApps: (ScratchpadID) -> [String] = { _ in [] }
    var scratchpadExists: (ScratchpadID) -> Bool = { $0.isMain }
    var scratchpadName: (ScratchpadID) -> String = { $0.isMain ? "scratchpad" : "Scratchpad" }
    var appName: (String) -> String = { $0 }
    var appState: (String) -> ScratchpadAppState = { _ in .notRunning }
    var reviveApp: (String, ScratchpadAppState) -> Void = { _, _ in }
    var showHUD: (String, String, String?, Bool) -> Void = { _, _, _, _ in }
    var endMaximize: (HyprWindow) -> Void = { _ in }
    static let pendingSummonSec: TimeInterval = 5

    private var mruOrder: [ScratchpadID: [CGWindowID]] = [:]
    private var summonedIDs: Set<CGWindowID> = []
    private var lastShownFrames: [CGWindowID: CGRect] = [:]
    private var focusBeforeShow: CGWindowID = 0
    private var shownAt: TimeInterval = 0
    private var shownScreen: NSScreen?
    private(set) var pendingSummon: (id: ScratchpadID, until: Date)?

    var activeID: ScratchpadID? { workspaceManager.visibleScratchpad }
    var isVisible: Bool { activeID != nil }

    struct Layer {
        let id: ScratchpadID
        let screen: NSScreen
        let members: Set<CGWindowID>
    }

    var visibleLayer: Layer? {
        guard let id = activeID, let screen = layerScreen() else { return nil }
        return Layer(id: id, screen: screen, members: summonedIDs)
    }

    private var activeMRU: [CGWindowID] { activeID.flatMap { mruOrder[$0] } ?? [] }

    var focusTarget: HyprWindow? {
        guard isVisible else { return nil }
        let recent = activeMRU.first { summonedIDs.contains($0) && stateCache.cachedWindows[$0] != nil }
        let id = recent ?? summonedIDs.sorted().first { stateCache.cachedWindows[$0] != nil }
        return id.flatMap { stateCache.cachedWindows[$0] }
    }

    func refocusMember(reason: String) {
        guard let w = focusTarget else { return }
        hyprLog(.notice, .focus, "scratchpad: focus → member '\(w.title ?? "?")' (\(w.windowID)) reason=\(reason)")
        w.focus()
        focusController.recordFocus(w.windowID, reason: reason)
        updateFocusBorder(w)
        restackLayer()
    }

    func focusMember(ofBundleID bundleID: String) -> Bool {
        guard isVisible else { return false }
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .map(\.processIdentifier))
        let owners = stateCache.windowOwners
        let owned = { (id: CGWindowID) in owners[id].map(pids.contains) ?? false }
        let id = activeMRU.first { summonedIDs.contains($0) && owned($0) }
            ?? summonedIDs.sorted().first(where: owned)
        guard let id, let w = stateCache.cachedWindows[id] else { return false }
        w.focus()
        noteFocus(id)
        focusController.recordFocus(id, reason: "scratchpad-launch-focus")
        updateFocusBorder(w)
        restackLayer()
        return true
    }

    func admitNewWindow(_ window: HyprWindow) -> Bool {
        guard isVisible, !window.isQuickLookPanel, memberPIDs.contains(window.ownerPID),
              !contains(window.windowID) else { return false }
        joinVisibleLayer(window)
        return true
    }

    func adoptPinned(_ window: HyprWindow, into target: ScratchpadID, summon: Bool,
                     reason: String = "window rule") {
        let id = window.windowID
        guard !window.isQuickLookPanel, scratchpad(of: id) != target else { return }
        if activeID == target {
            leaveTree(window)
            hyprLog(.notice, .lifecycle, "\(reason): \(window.bundleID ?? "?") (\(id)) pinned to the scratchpad\(target.isMain ? "" : " \(target.workspace)")")
            forgetMRU(id)
            joinVisibleLayer(window)
            return
        }
        let leftActiveLayer = enroll(window, into: target, reason: reason)
        if summon {
            show(target, focusing: id)
            return
        }
        if let screen = displayManager.screens.first {
            workspaceManager.hideInCorner(window, on: screen)
        }
        if leftActiveLayer { closeGapInActiveLayer(reason: "member went home") }
    }

    @discardableResult
    private func enroll(_ window: HyprWindow, into target: ScratchpadID, reason: String) -> Bool {
        let id = window.windowID
        endMaximize(window)
        let visible = workspaceManager.isWindowVisible(id) || summonedIDs.contains(id)
        let frame = visible ? window.frame : (stateCache.tiledPositions[id] ?? window.frame)
        let keepsSavedFrame = isTiled(id) && workspaceManager.savedFloatingFrame(for: id) != nil
        leaveTree(window)
        hyprLog(.notice, .lifecycle, "\(reason): \(window.bundleID ?? "?") (\(id)) pinned to the scratchpad\(target.isMain ? "" : " \(target.workspace)")")
        forgetMRU(id)
        let leftActiveLayer = summonedIDs.remove(id) != nil
        if leftActiveLayer { lastShownFrames.removeValue(forKey: id) }
        workspaceManager.assignWindow(id, toWorkspace: target.workspace)
        let tiled = tileNewMembers && !isNeverTile(window) && !stateCache.floatingWindowIDs.contains(id)
        if !keepsSavedFrame { saveFreeFormFrame(window, fallback: frame) }
        stateCache.setFloating(!tiled, window: window)
        noteFocus(id)
        return leftActiveLayer
    }

    private func leaveTree(_ window: HyprWindow) {
        if let workspace = workspaceManager.workspaceFor(window.windowID),
           !stateCache.floatingWindowIDs.contains(window.windowID) {
            tilingEngine.removeWindow(window, fromWorkspace: workspace)
        }
    }

    private func closeGapInActiveLayer(reason: String) {
        guard isVisible else { return }
        if summonedIDs.isEmpty {
            workspaceManager.visibleScratchpad = nil
            lastShownFrames = [:]
            shownScreen = nil
            updatePositionCache()
            refocusUnderCursor()
            hyprLog(.notice, .lifecycle, "scratchpad: \(reason), nothing left — layer dropped")
            return
        }
        retileLayer()
        updatePositionCache()
    }

    private func joinVisibleLayer(_ window: HyprWindow) {
        guard let active = activeID else { return }
        let id = window.windowID
        workspaceManager.assignWindow(id, toWorkspace: active.workspace)
        summonedIDs.insert(id)
        let autoFloated = stateCache.floatingWindowIDs.contains(id)
        if tileNewMembers && !autoFloated {
            saveFreeFormFrame(window, fallback: window.frame)
            window.isFloating = false
            if !tileIntoVisibleLayer(window) {
                stateCache.setFloating(true, window: window)
                hyprLog(.notice, .lifecycle, "scratchpad: no slot for new '\(window.title ?? "?")' (\(id)) — floating")
            }
        } else {
            stateCache.setFloating(true, window: window)
        }
        if !isTiled(id), let frame = window.frame {
            lastShownFrames[id] = frame
        }
        window.raise()
        noteFocus(id)
        focusController.recordFocus(id, reason: "scratchpad-new-window")
        updateFocusBorder(window)
        restackLayer()
        hyprLog(.notice, .lifecycle, "scratchpad: new window '\(window.title ?? "?")' (\(id)) joined the layer")
    }

    func noteDiscovery(goneIDs: Set<CGWindowID>, returned: [HyprWindow]) {
        summonPending(returned)
        let returning = returned.filter { contains($0.windowID) }
        let rejoining = returning.filter { activeID != nil && scratchpad(of: $0.windowID) == activeID }
        let parking = returning.filter { activeID == nil || scratchpad(of: $0.windowID) != activeID }
        if !parking.isEmpty, let parkScreen = displayManager.screens.first {
            for w in parking { workspaceManager.hideInCorner(w, on: parkScreen) }
        }
        if !isVisible { return }
        let goneMembers = summonedIDs.intersection(goneIDs)
        let back = rejoining.filter { !summonedIDs.contains($0.windowID) }
        guard !goneMembers.isEmpty || !back.isEmpty else { return }

        let focusedGone = goneMembers.contains(focusController.lastFocusedID)
            || goneMembers.contains(focusBorder.trackedWindowID ?? 0)
        summonedIDs.subtract(goneMembers)
        for id in goneMembers { lastShownFrames.removeValue(forKey: id) }

        let screen = layerScreen()
        for w in back {
            summonedIDs.insert(w.windowID)
            if !isTiled(w.windowID), let screen {
                let base = workspaceManager.savedFloatingFrame(for: w.windowID) ?? w.frame ?? .zero
                if base != .zero {
                    lastShownFrames[w.windowID] = w.placeFloating(
                        carriedRect(base, to: displayManager.cgRect(for: screen)),
                        reason: "scratchpad return", on: screen, displayManager: displayManager)
                }
            }
            w.raise()
        }

        if summonedIDs.isEmpty {
            workspaceManager.visibleScratchpad = nil
            lastShownFrames = [:]
            shownScreen = nil
            updatePositionCache()
            refocusUnderCursor()
            hyprLog(.notice, .lifecycle, "scratchpad: last member closed — layer dropped")
            return
        }
        retileLayer()
        if focusedGone { refocusMember(reason: "scratchpad-member-closed") } else { restackLayer() }
        updatePositionCache()
        hyprLog(.notice, .lifecycle, "scratchpad: members gone=\(goneMembers.sorted()) back=\(back.map(\.windowID).sorted()) — layer re-laid")
    }

    private func summonPending(_ returned: [HyprWindow]) {
        guard let pending = pendingSummon else { return }
        guard pending.until > Date() else {
            pendingSummon = nil
            return
        }
        let arriving = returned.filter {
            !$0.isQuickLookPanel && !stateCache.hiddenWindowIDs.contains($0.windowID)
                && (scratchpad(of: $0.windowID) == pending.id || homeScratchpad($0.windowID) == pending.id)
        }
        guard let first = arriving.first else { return }
        if activeID == pending.id {
            for w in arriving where scratchpad(of: w.windowID) != pending.id {
                adoptPinned(w, into: pending.id, summon: true, reason: "scratchpad key")
            }
            return
        }
        for w in arriving where scratchpad(of: w.windowID) != pending.id {
            enroll(w, into: pending.id, reason: "scratchpad key")
        }
        hyprLog(.notice, .lifecycle, "scratchpad key: \(arriving.map(\.windowID).sorted()) came back — showing \(pending.id)")
        show(pending.id, focusing: first.windowID)
    }

    func members(of scratchpad: ScratchpadID) -> Set<CGWindowID> {
        workspaceManager.windowIDs(onWorkspace: scratchpad.workspace)
    }
    var allMembers: Set<CGWindowID> {
        Set(workspaceManager.allWindowWorkspaces().filter { ScratchpadID.isScratchpad($0.value) }.keys)
    }
    func scratchpad(of id: CGWindowID) -> ScratchpadID? {
        workspaceManager.workspaceFor(id).flatMap { ScratchpadID(workspace: $0) }
    }
    func contains(_ id: CGWindowID) -> Bool {
        scratchpad(of: id) != nil
    }
    func isSummoned(_ id: CGWindowID) -> Bool { summonedIDs.contains(id) }

    func noteTabSwitch(from hiddenID: CGWindowID, to shownID: CGWindowID) {
        if summonedIDs.remove(hiddenID) != nil { summonedIDs.insert(shownID) }
        if let frame = lastShownFrames.removeValue(forKey: hiddenID) { lastShownFrames[shownID] = frame }
        for (scratchpad, order) in mruOrder where order.contains(hiddenID) {
            mruOrder[scratchpad] = order.filter { $0 != shownID }.map { $0 == hiddenID ? shownID : $0 }
        }
    }
    func ownsPID(_ pid: pid_t) -> Bool {
        guard let active = activeID else { return false }
        return stateCache.windowOwners.contains { $0.value == pid && scratchpad(of: $0.key) == active }
    }
    private func isTiled(_ id: CGWindowID) -> Bool {
        contains(id) && !stateCache.floatingWindowIDs.contains(id)
    }

    init(workspaceManager: WorkspaceManager,
         stateCache: WindowStateCache,
         accessibility: AccessibilityManager,
         displayManager: DisplayManager,
         tilingEngine: TilingEngine,
         focusController: FocusStateController,
         focusBorder: FocusBorder,
         suppressions: SuppressionRegistry) {
        self.workspaceManager = workspaceManager
        self.stateCache = stateCache
        self.accessibility = accessibility
        self.displayManager = displayManager
        self.tilingEngine = tilingEngine
        self.focusController = focusController
        self.focusBorder = focusBorder
        self.suppressions = suppressions
    }

    func toggle(_ id: ScratchpadID) {
        if activeID == id { hide(reason: .toggle) } else { show(id) }
    }

    func pressKey(_ id: ScratchpadID) {
        guard id.ownsWholeApps, scratchpadExists(id) else {
            NSSound.beep()
            hyprLog(.notice, .lifecycle, "scratchpad key: \(id) does not exist")
            return
        }
        if activeID == id {
            pendingSummon = nil
            hide(reason: .toggle)
            return
        }
        let name = scratchpadName(id)
        var states: [String: ScratchpadAppState] = [:]
        let apps = scratchpadApps(id).map { bundleID -> (bundleID: String, state: ScratchpadAppState) in
            let state = appState(bundleID)
            states[bundleID] = state
            return (bundleID, state)
        }
        let plan = ScratchpadKeyPlan.plan(isUp: false, apps: apps)
        hyprLog(.notice, .lifecycle, "scratchpad key: \(id) apps=\(apps.map { "\($0.bundleID):\($0.state)" }) → \(plan)")
        switch plan {
        case .putAway:
            hide(reason: .toggle)
        case .noApps:
            NSSound.beep()
            showHUD(name.uppercased(), "No apps", "Add one in Settings → Workspaces", true)
        case .summonNow(let revive):
            summonWithStrays(id)
            guard !revive.isEmpty else { return }
            pendingSummon = (id, Date().addingTimeInterval(Self.pendingSummonSec))
            for bundleID in revive { reviveApp(bundleID, states[bundleID] ?? .notRunning) }
        case .reviveAndWait(let revive):
            let opening = revive.first.map(appName) ?? name
            if let pending = pendingSummon, pending.id == id, pending.until > Date() {
                showHUD(name.uppercased(), "Opening \(opening)…", nil, false)
                return
            }
            if isVisible { hide(reason: .toggle) }
            pendingSummon = (id, Date().addingTimeInterval(Self.pendingSummonSec))
            showHUD(name.uppercased(), "Opening \(opening)…", nil, false)
            for bundleID in revive { reviveApp(bundleID, states[bundleID] ?? .notRunning) }
        }
    }

    private func summonWithStrays(_ id: ScratchpadID) {
        let windows = accessibility.getAllWindows()
        let strays = self.strays(of: id, in: windows)
        guard !strays.isEmpty else {
            show(id, windows: windows)
            return
        }
        hyprLog(.notice, .lifecycle, "scratchpad key: strays \(strays.map(\.windowID)) back to \(id)")
        retile({ [weak self] in
            guard let self else { return }
            for w in strays { enroll(w, into: id, reason: "scratchpad key") }
        }, { [weak self] in
            self?.show(id, windows: windows)
        })
    }

    func strays(of id: ScratchpadID, in windows: [HyprWindow]) -> [HyprWindow] {
        guard id.ownsWholeApps else { return [] }
        return windows.filter { w in
            let wid = w.windowID
            return !w.isQuickLookPanel
                && stateCache.knownWindowIDs.contains(wid)
                && !stateCache.hiddenWindowIDs.contains(wid)
                && !stateCache.popupWindowIDs.contains(wid)
                && scratchpad(of: wid) != id
                && homeScratchpad(wid) == id
        }.sorted { $0.windowID < $1.windowID }
    }

    func show(_ id: ScratchpadID, focusing preferredID: CGWindowID? = nil, windows: [HyprWindow]? = nil) {
        if let active = activeID, active == id {
            if let preferredID, let w = stateCache.cachedWindows[preferredID] {
                w.focus()
                noteFocus(preferredID)
                focusController.recordFocus(preferredID, reason: "scratchpad-refocus")
            }
            return
        }
        let ids = members(of: id)
        let allWindows = ids.isEmpty ? [] : (windows ?? accessibility.getAllWindows())
        var windowsByID: [CGWindowID: HyprWindow] = [:]
        for w in allWindows where ids.contains(w.windowID) {
            windowsByID[w.windowID] = w
        }
        guard !windowsByID.isEmpty else {
            NSSound.beep()
            hyprLog(.notice, .lifecycle, "scratchpad toggle: \(id) has \(ids.count) members, none on screen — nothing to show")
            return
        }
        if pendingSummon?.id != id { pendingSummon = nil }
        let swappedFrom = activeID
        var parkAfterSwap: [HyprWindow] = []
        if let swappedFrom {
            parkAfterSwap = savePlacements(of: swappedFrom, windows: allWindows)
            hyprLog(.notice, .lifecycle, "scratchpad swap: \(swappedFrom) → \(id)")
        }
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.transition)
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        if swappedFrom == nil { focusBeforeShow = focusController.lastFocusedID }
        shownAt = ProcessInfo.processInfo.systemUptime
        workspaceManager.visibleScratchpad = id

        if swappedFrom == nil { raiseScrim() }

        summonedIDs = Set(windowsByID.keys)
        var order = (mruOrder[id] ?? []).filter { windowsByID[$0] != nil }
        for member in windowsByID.keys.sorted() where !order.contains(member) { order.append(member) }
        mruOrder[id] = order
        if let preferredID, order.contains(preferredID) { noteFocus(preferredID) }

        let targetScreen = screenUnderCursor() ?? displayManager.screens.first
        shownScreen = targetScreen
        let targetRect = targetScreen.map { displayManager.cgRect(for: $0) }

        let tiledRegionRect = targetScreen.map { tiledRegion(on: $0) }
        if let targetScreen, let tiledRegionRect {
            let tiledMembers = summonedIDs.filter { isTiled($0) }.compactMap { windowsByID[$0] }
            if !tiledMembers.isEmpty {
                let rejects = tilingEngine.tileScratchpad(tiledMembers, id: id, screen: targetScreen,
                                                          in: tiledRegionRect)
                for w in rejects {
                    stateCache.setFloating(true, window: w)
                    hyprLog(.notice, .lifecycle, "scratchpad show: no slot for '\(w.title ?? "?")' (\(w.windowID)) — falls back to floating")
                }
            }
        }

        for member in activeMRU.reversed() {
            guard let w = windowsByID[member] else { continue }
            if !isTiled(member) {
                let base = workspaceManager.savedFloatingFrame(for: member) ?? w.frame ?? .zero
                workspaceManager.clearSavedFloatingFrame(for: member)
                if base != .zero {
                    let carried = targetRect.map { carriedRect(base, to: $0) } ?? base
                    lastShownFrames[member] = w.placeFloating(carried, reason: "scratchpad show",
                                                          on: targetScreen,
                                                          displayManager: displayManager)
                }
            }
            w.raise()
        }

        let headPID = activeMRU.first.flatMap { windowsByID[$0]?.ownerPID }
        var activatedPIDs = Set<pid_t>()
        for member in activeMRU.reversed() {
            guard let w = windowsByID[member] else { continue }
            let pid = w.ownerPID
            guard pid != headPID, !activatedPIDs.contains(pid) else { continue }
            activatedPIDs.insert(pid)
            w.makeMain()
            suppressions.expectActivation(of: pid)
            NSRunningApplication(processIdentifier: pid)?
                .activate(options: [.activateIgnoringOtherApps])
        }

        if let targetScreen, let tiledRegionRect {
            let intended = tilingEngine.scratchpadTileRects(id: id, screen: targetScreen, in: tiledRegionRect)
            for member in summonedIDs where isTiled(member) {
                if let r = intended[member] { lastShownFrames[member] = r }
            }
        }

        if let headID = activeMRU.first, let head = windowsByID[headID] {
            head.focus()
            focusController.recordFocus(headID, reason: "scratchpad-show")
            updateFocusBorder(head)
        }
        if swappedFrom != nil {
            settleScrimBelowMembers()
            if let parkScreen = displayManager.screens.first {
                for w in parkAfterSwap { workspaceManager.hideInCorner(w, on: parkScreen) }
            }
        }
        updatePositionCache()
        hyprLog(.notice, .lifecycle, "scratchpad shown (\(summonedIDs.count) windows)\(id.isMain ? "" : " id=\(id.workspace)")")

        for delay in [0.07, 0.15, 0.45, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.settleScrimBelowMembers()
            }
        }
    }

    func hide(reason: DismissReason) {
        pendingSummon = nil
        guard let active = activeID else { return }
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.transition)
        parkActiveLayer(active, windows: accessibility.getAllWindows())
        workspaceManager.visibleScratchpad = nil
        updatePositionCache()
        if reason == .toggle, focusBeforeShow != 0 {
            if contains(focusBeforeShow) {
                hyprLog(.notice, .focus, "scratchpad dismiss: pre-show window \(focusBeforeShow) is parked — focus under the cursor")
                refocusUnderCursor()
            } else if let prev = stateCache.cachedWindows[focusBeforeShow] {
                prev.focusWithoutRaise()
                focusController.recordFocus(focusBeforeShow, reason: "scratchpad-dismiss")
                updateFocusBorder(prev)
            }
        }
        focusBeforeShow = 0
        hyprLog(.notice, .lifecycle, "scratchpad hidden (\(reason.rawValue))\(active.isMain ? "" : " id=\(active.workspace)")")
    }

    private func parkActiveLayer(_ active: ScratchpadID, windows: [HyprWindow]) {
        let parkScreen = displayManager.screens.first
        for w in savePlacements(of: active, windows: windows) {
            if let parkScreen { workspaceManager.hideInCorner(w, on: parkScreen) }
        }
    }

    private func savePlacements(of active: ScratchpadID, windows: [HyprWindow]) -> [HyprWindow] {
        let ids = members(of: active)
        let parking = windows.filter { ids.contains($0.windowID) }
        for w in parking { savePlacement(w) }
        summonedIDs = []
        lastShownFrames = [:]
        shownScreen = nil
        return parking
    }

    func reconcileHomes() {
        let leaving = allMembers.filter { id in
            guard let current = scratchpad(of: id), current.ownsWholeApps else { return false }
            return homeScratchpad(id) != current
        }
        guard !leaving.isEmpty else { return }
        if let active = activeID, leaving.contains(where: { scratchpad(of: $0) == active }) {
            hide(reason: .workspaceAction)
        }
        let walked = Dictionary(accessibility.getAllWindows().map { ($0.windowID, $0) },
                                uniquingKeysWith: { first, _ in first })
        let windowFor = { (id: CGWindowID) in walked[id] ?? self.stateCache.cachedWindows[id] }
        var strays: [CGWindowID] = []
        for id in leaving.sorted() {
            guard let target = homeScratchpad(id) else {
                strays.append(id)
                continue
            }
            moveHome(id, window: windowFor(id), to: target)
        }
        guard !strays.isEmpty else { return }
        guard let screen = releaseScreen() else {
            hyprLog(.notice, .lifecycle, "scratchpad homes: no enabled screen — \(strays.sorted()) stay")
            return
        }
        let workspace = workspaceManager.workspaceForScreen(screen)
        let screenRect = displayManager.cgRect(for: screen)
        var placed: [(HyprWindow, CGRect)] = []
        retile({ [weak self] in
            guard let self else { return }
            for id in strays.sorted() {
                tilingEngine.removeWindowID(id)
                forgetMRU(id)
                let window = windowFor(id)
                let hidden = stateCache.hiddenWindowIDs.contains(id)
                let floats = window.map(isNeverTile) ?? stateCache.floatingWindowIDs.contains(id)
                let saved = workspaceManager.savedFloatingFrame(for: id)
                workspaceManager.assignWindow(id, toWorkspace: workspace)
                guard !hidden, let window else { continue }
                if floats {
                    stateCache.setFloating(true, window: window)
                    if let base = saved ?? window.frame {
                        placed.append((window, carriedRect(base, to: screenRect)))
                    }
                } else {
                    stateCache.setFloating(false, window: window)
                }
                workspaceManager.clearSavedFloatingFrame(for: id)
            }
        }, { [weak self] in
            guard let self else { return }
            for (window, frame) in placed {
                window.placeFloating(frame, reason: "scratchpad release", on: screen, displayManager: displayManager)
            }
            updatePositionCache()
        })
        hyprLog(.notice, .lifecycle, "scratchpad homes: released \(strays.sorted()) → ws\(workspace)")
    }

    private func moveHome(_ id: CGWindowID, window: HyprWindow?, to target: ScratchpadID) {
        guard let window, !stateCache.hiddenWindowIDs.contains(id) else {
            tilingEngine.removeWindowID(id)
            forgetMRU(id)
            workspaceManager.assignWindow(id, toWorkspace: target.workspace)
            hyprLog(.notice, .lifecycle, "scratchpad homes: hidden \(id) → \(target)")
            return
        }
        adoptPinned(window, into: target, summon: activeID == target, reason: "scratchpad homes")
    }

    private func releaseScreen() -> NSScreen? {
        if let screen = screenUnderCursor(), !workspaceManager.isMonitorDisabled(screen) { return screen }
        return displayManager.screens.first { !workspaceManager.isMonitorDisabled($0) }
    }

    private func savePlacement(_ w: HyprWindow) {
        let id = w.windowID
        if !isTiled(id) {
            workspaceManager.saveFloatingFrame(w)
            if workspaceManager.savedFloatingFrame(for: id) == nil,
               let intended = lastShownFrames[id] {
                workspaceManager.setSavedFloatingFrame(intended, for: id)
            }
        }
    }

    func sendFocusedWindow() {
        guard let focused = currentFocusedWindow() else {
            NSSound.beep()
            return
        }
        let id = focused.windowID
        guard !focused.isQuickLookPanel else {
            NSSound.beep()
            return
        }
        let location: ScratchpadSend.Location = scratchpad(of: id).map { .scratchpad($0) } ?? .workspace
        let plan = ScratchpadSend.plan(location: location, isSummoned: isSummoned(id),
                                       home: homeScratchpad(id).map(AppHome.scratchpad))
        let target: ScratchpadID
        switch plan {
        case .eject:
            _ = ejectFocusedWindow()
            return
        case .refuse:
            NSSound.beep()
            return
        case .goHome(let home):
            sendHome(focused, to: home)
            return
        case .enter(let scratchpad):
            target = scratchpad
        }
        let entryMode = Self.entryMode(isExistingMember: false,
                                       tileByDefault: tileNewMembers && !isNeverTile(focused))
        let frameBeforeSend = focused.frame
        let wasFloating = stateCache.floatingWindowIDs.contains(id)
        let sourceScreen = displayManager.screen(for: focused) ?? screenUnderCursor()
        let sourceWs = sourceScreen.flatMap { screen -> Int? in
            workspaceManager.isMonitorDisabled(screen) ? nil : workspaceManager.workspaceForScreen(screen)
        }
        retile({ [weak self] in
            guard let self else { return }
            if !wasFloating, let ws = sourceWs {
                tilingEngine.removeWindow(focused, fromWorkspace: ws)
            }
            workspaceManager.assignWindow(id, toWorkspace: target.workspace)
            if entryMode == .tiled {
                saveFreeFormFrame(focused, fallback: frameBeforeSend)
                stateCache.setFloating(false, window: focused)
                if activeID == target {
                    summonedIDs.insert(id)
                    if !tileIntoVisibleLayer(focused) {
                        stateCache.setFloating(true, window: focused)
                        if let f = frameBeforeSend { lastShownFrames[id] = f }
                        hyprLog(.notice, .lifecycle, "scratchpad send: no slot for '\(focused.title ?? "?")' (\(id)) — floating instead")
                    }
                } else if let screen = displayManager.screens.first {
                    workspaceManager.hideInCorner(focused, on: screen)
                }
            } else {
                stateCache.setFloating(true, window: focused)
                if activeID == target {
                    summonedIDs.insert(id)
                    if let f = frameBeforeSend { lastShownFrames[id] = f }
                } else {
                    saveFreeFormFrame(focused, fallback: frameBeforeSend)
                    if let screen = displayManager.screens.first {
                        workspaceManager.hideInCorner(focused, on: screen)
                    }
                }
            }
            noteFocus(id)
        }, { [weak self] in
            guard let self else { return }
            if activeID == target {
                focused.raise()
                focusController.recordFocus(id, reason: "scratchpad-send")
            } else {
                if let frameBeforeSend {
                    focusBorder.flashInfo(message: sendBanner(target), around: frameBeforeSend,
                                          windowID: id)
                }
                refocusUnderCursor()
            }
            updatePositionCache()
        })
        hyprLog(.notice, .lifecycle, "sent '\(focused.title ?? "?")' (\(id)) to \(target)")
    }

    func sendBanner(_ target: ScratchpadID) -> String {
        "→ \(scratchpadName(target))"
    }

    private func sendHome(_ window: HyprWindow, to target: ScratchpadID) {
        let id = window.windowID
        let frame = lastShownFrames[id] ?? window.frame
        adoptPinned(window, into: target, summon: false, reason: "send home")
        if let frame {
            focusBorder.flashInfo(message: sendBanner(target), around: frame, windowID: id)
        }
        if isVisible { refocusMember(reason: "scratchpad-send-home") }
        updatePositionCache()
        hyprLog(.notice, .lifecycle, "sent '\(window.title ?? "?")' (\(id)) home to \(target)")
    }

    func ejectFocusedWindow() -> Bool {
        guard let active = activeID,
              let focused = currentFocusedWindow(),
              isSummoned(focused.windowID) else { return false }
        let id = focused.windowID
        let rect = lastShownFrames[id] ?? focused.frame
        let screen = rect.flatMap { displayManager.screen(at: CGPoint(x: $0.midX, y: $0.midY)) }
            ?? screenUnderCursor()
        guard let screen, !workspaceManager.isMonitorDisabled(screen) else { return false }
        let targetWs = workspaceManager.workspaceForScreen(screen)

        if isTiled(id) {
            tilingEngine.removeWindow(focused, fromWorkspace: active.workspace)
        }

        let staysFloating = isNeverTile(focused)

        summonedIDs.remove(id)
        forgetMRU(id)
        lastShownFrames.removeValue(forKey: id)
        workspaceManager.clearSavedFloatingFrame(for: id)
        workspaceManager.assignWindow(id, toWorkspace: targetWs)
        hide(reason: .workspaceAction)

        retile({ [weak self] in
            guard let self, !staysFloating else { return }
            stateCache.setFloating(false, window: focused)
        }, { [weak self] in
            guard let self else { return }
            focused.focusWithoutRaise()
            focusController.recordFocus(id, reason: "scratchpad-eject")
            updateFocusBorder(focused)
            updatePositionCache()
        })
        hyprLog(.notice, .lifecycle, "scratchpad: ejected '\(focused.title ?? "?")' (\(id)) → ws\(targetWs)")
        return true
    }

    func toggleTilingOfFocusedMember() -> Bool {
        guard let active = activeID,
              let focused = currentFocusedWindow(),
              isSummoned(focused.windowID) else { return false }
        let id = focused.windowID
        guard let screen = layerScreen() else { return false }

        if isTiled(id) {
            tilingEngine.removeWindow(focused, fromWorkspace: active.workspace)
            stateCache.setFloating(true, window: focused)
            let full = displayManager.cgRect(for: screen)
            let base = workspaceManager.savedFloatingFrame(for: id) ?? focused.frame ?? .zero
            if base != .zero {
                lastShownFrames[id] = focused.placeFloating(carriedRect(base, to: full),
                                                            reason: "scratchpad untile",
                                                            on: screen,
                                                            displayManager: displayManager)
            }
            retileLayer()
            focused.raise()
            focused.focus()
            focusController.recordFocus(id, reason: "scratchpad-untile")
            updateFocusBorder(focused)
            noteFocus(id)
            updatePositionCache()
            hyprLog(.notice, .lifecycle, "scratchpad: untiled '\(focused.title ?? "?")' (\(id)) → floating")
            noteManualChoice(id, true)
            return true
        }

        saveFreeFormFrame(focused, fallback: focused.frame)
        stateCache.setFloating(false, window: focused)

        if !tileIntoVisibleLayer(focused) {
            stateCache.setFloating(true, window: focused)
            if let f = focused.frame {
                focusBorder.flashError(around: f, windowID: id)
            } else {
                NSSound.beep()
            }
            hyprLog(.notice, .lifecycle, "scratchpad: tile rejected (layer full) for '\(focused.title ?? "?")' (\(id)) — stays floating")
            return true
        }
        focused.focus()
        focusController.recordFocus(id, reason: "scratchpad-tile")
        updateFocusBorder(focused)
        noteFocus(id)
        updatePositionCache()
        hyprLog(.notice, .lifecycle, "scratchpad: tiled '\(focused.title ?? "?")' (\(id)) into layer")
        noteManualChoice(id, false)
        return true
    }

    func cycleSummoned() {
        guard isVisible else { return }
        let order = summonedIDs.sorted().filter { stateCache.cachedWindows[$0] != nil }
        guard !order.isEmpty else { return }
        let idx = order.firstIndex(of: focusController.lastFocusedID)
            .map { ($0 + 1) % order.count } ?? 0
        guard let w = stateCache.cachedWindows[order[idx]] else { return }
        w.focus()
        focusController.recordFocus(order[idx], reason: "scratchpad-cycle")
        updateFocusBorder(w)
    }

    func handleMouseDown(atCG point: CGPoint, synthetic: Bool, pressedAt: TimeInterval) {
        guard isVisible else { return }
        guard !synthetic else { return }
        if ScratchpadPress.predatesShow(pressedAt: pressedAt, shownAt: shownAt) {
            hyprLog(.notice, .lifecycle, String(format: "scratchpad: press %.3f s before the show — not a click outside",
                                                shownAt - pressedAt))
            return
        }
        for id in summonedIDs {
            if let f = stateCache.cachedWindows[id]?.frame, f.contains(point) {
                noteFocus(id)
                return
            }
            if let f = lastShownFrames[id], f.contains(point) {
                noteFocus(id)
                return
            }
        }
        hide(reason: .clickOutside)
    }

    func noteAppActivation(pid: pid_t, bundleID: String?) {
        guard let active = activeID else { return }
        guard pid != ProcessInfo.processInfo.processIdentifier else { return }
        guard bundleID != "com.apple.dock" else { return }
        let activeApps = active.ownsWholeApps ? Set(scratchpadApps(active)) : []
        guard !ScratchpadActivation.keepsLayer(ownsMember: ownsPID(pid), bundleID: bundleID,
                                              active: active, activeApps: activeApps) else {
            restackLayer()
            return
        }
        guard ProcessInfo.processInfo.systemUptime - shownAt > showGraceSec else { return }
        hide(reason: .activationChange)
    }

    func forget(_ id: CGWindowID) {
        let wasSummoned = summonedIDs.contains(id)
        forgetMRU(id)
        summonedIDs.remove(id)
        lastShownFrames.removeValue(forKey: id)
        tilingEngine.removeWindowID(id)
        if isVisible && summonedIDs.isEmpty {
            workspaceManager.visibleScratchpad = nil
            lastShownFrames = [:]
            shownScreen = nil
            updatePositionCache()
            refocusUnderCursor()
            hyprLog(.notice, .lifecycle, "scratchpad: last summoned member gone — layer dropped")
        } else if isVisible && wasSummoned {
            retileLayer()
            if focusController.lastFocusedID == id || focusBorder.trackedWindowID == id {
                refocusMember(reason: "scratchpad-member-gone")
            }
            updatePositionCache()
        }
    }

    func noteFocus(_ id: CGWindowID) {
        guard let scratchpad = scratchpad(of: id) else { return }
        var order = mruOrder[scratchpad] ?? []
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        mruOrder[scratchpad] = order
    }

    private func forgetMRU(_ id: CGWindowID) {
        for (scratchpad, order) in mruOrder where order.contains(id) {
            mruOrder[scratchpad] = order.filter { $0 != id }
        }
    }

    private func settleScrimBelowMembers() {
        guard isVisible, !summonedIDs.isEmpty else { return }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var backmost: CGWindowID?
        var above: [(id: CGWindowID, bounds: CGRect)] = []
        var covered: [CGWindowID: [CGWindowID]] = [:]
        for w in info {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init),
                  pid != ownPID else { continue }
            let bounds = (w[kCGWindowBounds as String] as? NSDictionary)
                .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .zero
            if summonedIDs.contains(id) {
                backmost = id
                let over = above.filter { $0.bounds.intersects(bounds) }.map(\.id)
                if !over.isEmpty { covered[id] = over }
            } else if let ws = workspaceManager.workspaceFor(id), !ScratchpadID.isScratchpad(ws) {
                above.append((id, bounds))
            }
        }
        if !covered.isEmpty {
            let desc = covered.keys.sorted().map { "\($0) under \(covered[$0] ?? [])" }.joined(separator: ", ")
            hyprLog(.notice, .lifecycle, "scratchpad: \(desc) — raising members")
            raiseMembers()
            enforceFocus()
        }
        if let backmost { lowerScrimBelow(backmost) }
    }

    private func raiseMembers() {
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           !memberPIDs.contains(front) {
            focusTarget?.focus()
        }
        let ordered = activeMRU.reversed().filter { summonedIDs.contains($0) }
        for id in ordered.filter({ isTiled($0) }) + ordered.filter({ !isTiled($0) }) {
            stateCache.cachedWindows[id]?.raise()
        }
    }

    func enforceFocus() {
        guard isVisible, ProcessInfo.processInfo.systemUptime - shownAt > showGraceSec,
              let focused = accessibility.getFocusedWindow(),
              !summonedIDs.contains(focused.windowID),
              let ws = workspaceManager.workspaceFor(focused.windowID), !ScratchpadID.isScratchpad(ws) else { return }
        hyprLog(.notice, .focus, "scratchpad: focus escaped to '\(focused.title ?? "?")' (\(focused.windowID)) on ws\(ws)")
        refocusMember(reason: "scratchpad-focus-escaped")
    }

    private var memberPIDs: Set<pid_t> {
        Set(summonedIDs.compactMap { stateCache.windowOwners[$0] })
    }

    func restackLayer() {
        for delay in [0.05, 0.3, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.settleScrimBelowMembers()
            }
        }
    }

    private func layerScreen() -> NSScreen? {
        shownScreen ?? screenUnderCursor() ?? displayManager.screens.first
    }

    private func tiledRegion(on screen: NSScreen) -> CGRect {
        let full = displayManager.cgRect(for: screen)
        let inset = min(max(tiledRegionInset, 0), 0.4)
        return full.insetBy(dx: full.width * inset,
                            dy: full.height * inset)
    }

    private func saveFreeFormFrame(_ w: HyprWindow, fallback: CGRect?) {
        workspaceManager.saveFloatingFrame(w)
        if workspaceManager.savedFloatingFrame(for: w.windowID) == nil, let f = fallback {
            workspaceManager.setSavedFloatingFrame(f, for: w.windowID)
        }
    }

    private func tileIntoVisibleLayer(_ window: HyprWindow) -> Bool {
        guard let active = activeID, let screen = layerScreen() else { return false }
        let region = tiledRegion(on: screen)
        var tiledMembers = summonedIDs.filter { isTiled($0) }.compactMap { stateCache.cachedWindows[$0] }
        if !tiledMembers.contains(where: { $0.windowID == window.windowID }) {
            tiledMembers.append(window)
        }
        let rejects = tilingEngine.tileScratchpad(tiledMembers, id: active, screen: screen, in: region)
        if rejects.contains(where: { $0.windowID == window.windowID }) { return false }
        let intended = tilingEngine.scratchpadTileRects(id: active, screen: screen, in: region)
        for m in summonedIDs where isTiled(m) {
            if let r = intended[m] { lastShownFrames[m] = r }
        }
        return true
    }

    func relayoutVisibleLayer() {
        guard isVisible else { return }
        retileLayer()
        updatePositionCache()
    }

    private func retileLayer() {
        guard let active = activeID, let screen = layerScreen() else { return }
        let region = tiledRegion(on: screen)
        let tiledMembers: [HyprWindow] = summonedIDs
            .filter { isTiled($0) }
            .compactMap { stateCache.cachedWindows[$0] }
        tilingEngine.tileScratchpad(tiledMembers, id: active, screen: screen, in: region)
        syncTiledFrames()
    }

    func syncTiledFrames() {
        guard let active = activeID, let screen = layerScreen() else { return }
        let rects = tilingEngine.scratchpadTileRects(id: active, screen: screen, in: tiledRegion(on: screen))
        for id in summonedIDs where isTiled(id) {
            if let r = rects[id] { lastShownFrames[id] = r }
        }
    }

    private func carriedRect(_ base: CGRect, to target: CGRect) -> CGRect {
        if base.isSubstantiallyVisible(on: target, threshold: 0.5) { return base }
        let width = min(base.width, target.width)
        let height = min(base.height, target.height)
        let x = max(target.minX, min(base.origin.x, target.maxX - width))
        let y = max(target.minY, min(base.origin.y, target.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
