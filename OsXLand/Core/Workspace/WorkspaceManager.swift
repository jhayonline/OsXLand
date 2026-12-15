import Cocoa

class WorkspaceManager {
    let displayManager: DisplayManager

    private(set) var monitorWorkspace: [Int: Int] = [:]

    private var windowWorkspaces: [CGWindowID: Int] = [:]

    private var workspaceWindowSets: [Int: Set<CGWindowID>] = [:]

    private var savedFloatingFrames: [CGWindowID: CGRect] = [:]

    private var lastVisibleByDisplayName: [String: Int] = [:]

    private func rememberVisible(_ workspace: Int, on screen: NSScreen) {
        lastVisibleByDisplayName[screen.localizedName] = workspace
        lastVisibleByDisplayName[Self.framedDisplayKey(screen)] = workspace
    }

    private func rememberedVisible(on screen: NSScreen, among screens: [NSScreen]) -> Int? {
        let shared = screens.contains { $0 !== screen && $0.localizedName == screen.localizedName }
        return shared ? lastVisibleByDisplayName[Self.framedDisplayKey(screen)]
                      : lastVisibleByDisplayName[screen.localizedName]
    }

    private static func framedDisplayKey(_ screen: NSScreen) -> String {
        "\(screen.localizedName)@\(NSStringFromRect(screen.frame))"
    }

    private var parkFailures: [CGWindowID: Int] = [:]
    static let parkRepairRequests = 3

    var onParkFailed: (() -> Void)?
    var onRevealDeferred: (() -> Void)?
    private var revealDeferrals: [CGWindowID: Int] = [:]

    var isInNativeFullScreen: (HyprWindow) -> Bool? = { _ in false }
    var revealWrite: ((HyprWindow, CGRect) -> Void)?

    var disabledMonitors: Set<String> = []

    var workspaceMonitors: [String: [Int]] = [:]

    var workspaceMonitorsPerDisplaySet: [DisplaySetWorkspaces] = []

    func mappingInForce() -> [String: [Int]] {
        WorkspaceHomeResolver.mapping(forDisplays: displayManager.screens.map(\.localizedName),
                                      perSet: workspaceMonitorsPerDisplaySet,
                                      fallback: workspaceMonitors)
    }

    private var loggedMappingDuplicates: String?

    let workspaceCount = Constants.workspaceCount

    var visibleScratchpad: ScratchpadID?

    init(displayManager: DisplayManager) {
        self.displayManager = displayManager
    }

    func screenID(for screen: NSScreen) -> Int {
        Int(screen.frame.origin.x * 10000 + screen.frame.origin.y)
    }

    func isMonitorDisabled(_ screen: NSScreen) -> Bool {
        disabledMonitors.contains(screen.localizedName)
    }

    static func leftToRight(_ screens: [NSScreen]) -> [NSScreen] {
        screens.enumerated().sorted { lhs, rhs in
            lhs.element.frame.origin.x != rhs.element.frame.origin.x
                ? lhs.element.frame.origin.x < rhs.element.frame.origin.x
                : lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func screensLeftToRight() -> [NSScreen] {
        Self.leftToRight(displayManager.screens)
    }

    func enabledScreensLeftToRight() -> [NSScreen] {
        screensLeftToRight().filter { !isMonitorDisabled($0) }
    }

    private func resolvedHomes() -> (enabled: [NSScreen], resolution: WorkspaceHomeResolver.Resolution) {
        let enabled = enabledScreensLeftToRight()
        let resolution = WorkspaceHomeResolver.resolve(
            enabledNames: enabled.map(\.localizedName), mapping: mappingInForce(),
            workspaceCount: workspaceCount)
        return (enabled, resolution)
    }

    func workspacesAnchoredTo(_ screen: NSScreen) -> [Int] {
        let (enabled, resolution) = resolvedHomes()
        let requestedID = screenID(for: screen)
        guard let idx = enabled.firstIndex(where: { screenID(for: $0) == requestedID }) else { return [] }
        return (1...workspaceCount).filter { resolution.homes[$0 - 1] == idx }
    }

    func nextEmptyWorkspace(after source: Int, on screen: NSScreen,
                            ignoring: Set<CGWindowID> = []) -> Int? {
        let anchored = workspacesAnchoredTo(screen)
        guard workspaceForScreen(screen) == source,
              let sourceIndex = anchored.firstIndex(of: source), anchored.count > 1 else { return nil }
        for offset in 1..<anchored.count {
            let candidate = anchored[(sourceIndex + offset) % anchored.count]
            if !isWorkspaceVisible(candidate),
               windowIDs(onWorkspace: candidate).isSubset(of: ignoring) { return candidate }
        }
        return nil
    }

    func emptyWorkspaces(after source: Int, on screen: NSScreen) -> [Int] {
        let anchored = workspacesAnchoredTo(screen)
        guard let sourceIndex = anchored.firstIndex(of: source) else { return [] }
        return (1..<max(anchored.count, 1)).map { anchored[(sourceIndex + $0) % anchored.count] }
            .filter { !isWorkspaceVisible($0) && windowIDs(onWorkspace: $0).isEmpty }
    }

    func initializeMonitors() {
        let allScreens = screensLeftToRight()
        let enabled = allScreens.filter { !isMonitorDisabled($0) }
        if resolvedHomes().resolution.mappingIgnored {
            hyprLog(.notice, .lifecycle, "init: workspace mapping would leave a monitor with no workspace — using the default homes for this layout")
        }
        let duplicates = WorkspaceHomeResolver.owners(mappingInForce(), among: enabled.map(\.localizedName),
                                                      workspaceCount: workspaceCount).duplicates
        let notice = duplicates.isEmpty ? nil : "ws\(duplicates)"
        if notice != loggedMappingDuplicates {
            loggedMappingDuplicates = notice
            if let notice {
                hyprLog(.notice, .lifecycle, "workspace mapping lists \(notice) under more than one connected monitor — the name that sorts first keeps each")
            }
        }

        for screen in allScreens where isMonitorDisabled(screen) {
            let sid = screenID(for: screen)
            if let ws = monitorWorkspace.removeValue(forKey: sid) {
                hyprLog(.debug, .lifecycle, "init: removed ws\(ws) from disabled monitor \(screen.localizedName)")
            }
        }

        for screen in enabled {
            let sid = screenID(for: screen)
            let homeWorkspaces = workspacesAnchoredTo(screen)
            let valid: Set<Int> = Set(homeWorkspaces)
            if let current = monitorWorkspace[sid], valid.contains(current) {
                rememberVisible(current, on: screen)
                continue
            }
            if let remembered = rememberedVisible(on: screen, among: enabled), valid.contains(remembered) {
                monitorWorkspace[sid] = remembered
                hyprLog(.notice, .lifecycle, "init: \(screen.localizedName) back on ws\(remembered), as it left")
                continue
            }
            monitorWorkspace[sid] = homeWorkspaces.first ?? 1
        }

        let currentSIDs = Set(allScreens.map { screenID(for: $0) })
        for sid in monitorWorkspace.keys where !currentSIDs.contains(sid) {
            monitorWorkspace.removeValue(forKey: sid)
        }

        hyprLog(.debug, .lifecycle, "init: monitors=\(monitorWorkspace) enabled=\(enabled.count)")
    }

    func workspaceForScreen(_ screen: NSScreen) -> Int {
        let sid = screenID(for: screen)
        if let ws = monitorWorkspace[sid] {
            return ws
        }
        hyprLog(.debug, .lifecycle, "WARNING: screen \(sid) had no workspace, reinitializing")
        initializeMonitors()
        return monitorWorkspace[sid] ?? 1
    }

    func screenForWorkspace(_ workspace: Int) -> NSScreen? {
        let targetSID = monitorWorkspace.first { $0.value == workspace }?.key
        guard let sid = targetSID else { return nil }
        return displayManager.screens.first { screenID(for: $0) == sid }
    }

    func homeScreenForWorkspace(_ workspace: Int) -> NSScreen? {
        guard Constants.workspaceRange.contains(workspace) else { return nil }
        let (enabled, resolution) = resolvedHomes()
        guard !enabled.isEmpty else { return nil }
        return enabled[resolution.homes[workspace - 1]]
    }

    func isWorkspaceVisible(_ workspace: Int) -> Bool {
        if let id = ScratchpadID(workspace: workspace) { return visibleScratchpad == id }
        return monitorWorkspace.values.contains(workspace)
    }

    func assignWindow(_ windowID: CGWindowID, toWorkspace workspace: Int) {
        let oldDesc: String
        if let old = windowWorkspaces[windowID] {
            workspaceWindowSets[old]?.remove(windowID)
            oldDesc = "ws\(old)"
        } else {
            oldDesc = "none"
        }
        windowWorkspaces[windowID] = workspace
        workspaceWindowSets[workspace, default: []].insert(windowID)
        if oldDesc != "ws\(workspace)" {
            hyprLog(.notice, .lifecycle, "assignWindow: wid=\(windowID) \(oldDesc) → ws\(workspace)")
        }
    }

    func workspaceFor(_ windowID: CGWindowID) -> Int? {
        windowWorkspaces[windowID]
    }

    func isWindowVisible(_ windowID: CGWindowID) -> Bool {
        guard let ws = windowWorkspaces[windowID] else { return true }
        return isWorkspaceVisible(ws)
    }

    func windowIDs(onWorkspace workspace: Int) -> Set<CGWindowID> {
        workspaceWindowSets[workspace] ?? []
    }

    func regularWorkspaceWindowIDs() -> [Int: Set<CGWindowID>] {
        Dictionary(uniqueKeysWithValues: Constants.workspaceRange.map {
            ($0, workspaceWindowSets[$0] ?? [])
        })
    }

    func allWindowWorkspaces() -> [CGWindowID: Int] {
        windowWorkspaces
    }

    func moveWindow(_ windowID: CGWindowID, toWorkspace workspace: Int) {
        let oldDesc: String
        if let old = windowWorkspaces[windowID] {
            workspaceWindowSets[old]?.remove(windowID)
            oldDesc = "ws\(old)"
        } else {
            oldDesc = "none"
        }
        windowWorkspaces[windowID] = workspace
        workspaceWindowSets[workspace, default: []].insert(windowID)
        if oldDesc != "ws\(workspace)" {
            hyprLog(.notice, .lifecycle, "moveWindow: wid=\(windowID) \(oldDesc) → ws\(workspace)")
        }
    }

    func removeWindow(_ windowID: CGWindowID) {
        parkFailures.removeValue(forKey: windowID)
        if let old = windowWorkspaces[windowID] {
            workspaceWindowSets[old]?.remove(windowID)
        }
        windowWorkspaces.removeValue(forKey: windowID)
        savedFloatingFrames.removeValue(forKey: windowID)
    }

    func hidePosition() -> CGPoint {
        guard let rightmost = displayManager.screens.max(by: {
            let a = displayManager.cgFullRect(for: $0), b = displayManager.cgFullRect(for: $1)
            return (a.maxX, a.maxY) < (b.maxX, b.maxY)
        }) else {
            return .zero
        }
        let cg = displayManager.cgRect(for: rightmost)
        return CGPoint(x: cg.maxX - 1, y: cg.maxY - 1)
    }

    func hideInCorner(_ window: HyprWindow, on screen: NSScreen) {
        switch isInNativeFullScreen(window) {
        case true?:
            parkFailures.removeValue(forKey: window.windowID)
            hyprLog(.debug, .lifecycle, "hide: '\(window.title ?? "?")' (\(window.windowID)) in native full screen — not parked")
            return
        case nil:
            parkFailed(window, reason: "full screen unknown, no write")
            return
        case false?:
            break
        }
        let pos = hidePosition()
        let rc = window.setPositionOnly(pos)
        guard AXFault.classify(rc, .write) == .none else {
            parkFailed(window, reason: "park write failed rc=\(rc.rawValue)")
            return
        }
        parkFailures.removeValue(forKey: window.windowID)
        hyprLog(.debug, .lifecycle, "hide: '\(window.title ?? "?")' (\(window.windowID)) parked at (\(Int(pos.x)),\(Int(pos.y)))")
    }

    private func parkFailed(_ window: HyprWindow, reason: String) {
        let failures = (parkFailures[window.windowID] ?? 0) + 1
        parkFailures[window.windowID] = failures
        let asks = failures <= Self.parkRepairRequests
        hyprLog(.notice, .lifecycle, "hide: '\(window.title ?? "?")' (\(window.windowID)) \(reason)"
                + (asks ? " — repair poll requested" : " — \(failures) in a row, the ordinary poll retries"))
        if asks { onParkFailed?() }
    }

    func saveFloatingFrame(_ window: HyprWindow) {
        if isInNativeFullScreen(window) == true {
            savedFloatingFrames.removeValue(forKey: window.windowID)
            return
        }
        guard let frame = window.frame else { return }
        let onScreen = displayManager.screens.contains { screen in
            frame.isSubstantiallyVisible(on: displayManager.cgRect(for: screen))
        }
        guard onScreen else {
            hyprLog(.debug, .lifecycle, "saveFloatingFrame: skipped off-screen frame for \(window.windowID)")
            return
        }
        savedFloatingFrames[window.windowID] = frame
    }

    func restoreFloatingFrame(_ window: HyprWindow) {
        if let frame = savedFloatingFrames[window.windowID] {
            switch isInNativeFullScreen(window) {
            case true?:
                savedFloatingFrames.removeValue(forKey: window.windowID)
                revealDeferrals.removeValue(forKey: window.windowID)
                hyprLog(.debug, .lifecycle, "reveal: \(window.windowID) in native full screen — saved frame dropped, not written")
                return
            case nil:
                let deferrals = (revealDeferrals[window.windowID] ?? 0) + 1
                revealDeferrals[window.windowID] = deferrals
                let asks = deferrals <= Self.parkRepairRequests
                hyprLog(.notice, .lifecycle, "reveal: \(window.windowID) full screen unknown, saved frame kept, no write"
                        + (asks ? " — repair poll requested" : " — \(deferrals) in a row, the ordinary poll retries"))
                if asks { onRevealDeferred?() }
                return
            case false?:
                break
            }
            savedFloatingFrames.removeValue(forKey: window.windowID)
            revealDeferrals.removeValue(forKey: window.windowID)
            if let revealWrite {
                revealWrite(window, frame)
            } else {
                window.placeFloating(frame, reason: "workspace reveal, saved frame",
                                     displayManager: displayManager)
            }
        }
    }

    func pendingRevealFloaters(floating: Set<CGWindowID>) -> [CGWindowID] {
        windowWorkspaces.filter { id, ws in
            floating.contains(id) && isWorkspaceVisible(ws) && savedFloatingFrames[id] != nil
        }.map(\.key).sorted()
    }

    func savedFloatingFrame(for id: CGWindowID) -> CGRect? {
        savedFloatingFrames[id]
    }

    func clearSavedFloatingFrame(for id: CGWindowID) {
        savedFloatingFrames.removeValue(forKey: id)
    }

    func setSavedFloatingFrame(_ frame: CGRect, for id: CGWindowID) {
        savedFloatingFrames[id] = frame
    }

    struct SwitchResult {
        let toHide: Set<CGWindowID>
        let toShow: Set<CGWindowID>
        let screen: NSScreen
        let alreadyVisible: Bool
    }

    func switchWorkspace(_ number: Int, cursorScreen: NSScreen) -> SwitchResult {
        guard Constants.workspaceRange.contains(number) else {
            return SwitchResult(toHide: [], toShow: [], screen: cursorScreen, alreadyVisible: false)
        }
        guard let targetScreen = homeScreenForWorkspace(number) else {
            return SwitchResult(toHide: [], toShow: [], screen: cursorScreen, alreadyVisible: false)
        }

        let targetSID = screenID(for: targetScreen)

        if monitorWorkspace[targetSID] == number {
            hyprLog(.notice, .lifecycle, "switch: ws\(number) already visible on \(targetScreen.localizedName)")
            return SwitchResult(toHide: [], toShow: windowIDs(onWorkspace: number),
                                screen: targetScreen, alreadyVisible: true)
        }

        let oldWorkspace = monitorWorkspace[targetSID] ?? (workspacesAnchoredTo(targetScreen).first ?? 1)
        let toHide = windowIDs(onWorkspace: oldWorkspace)
        let toShow = windowIDs(onWorkspace: number)

        monitorWorkspace[targetSID] = number
        rememberVisible(number, on: targetScreen)

        hyprLog(.notice, .lifecycle, "switch: \(targetScreen.localizedName) ws\(oldWorkspace)→ws\(number) (hide \(toHide.count), show \(toShow.count))")
        return SwitchResult(toHide: toHide, toShow: toShow, screen: targetScreen, alreadyVisible: false)
    }
}
