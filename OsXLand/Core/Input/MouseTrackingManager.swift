import Cocoa

struct StalePressCheck {
    static let confirmAfter: CFTimeInterval = 0.25
    private var upSince: CFAbsoluteTime?

    mutating func reset() { upSince = nil }

    mutating func isStale(pressHeld: Bool, physicalDown: Bool, now: CFAbsoluteTime) -> Bool {
        guard pressHeld, !physicalDown else {
            upSince = nil
            return false
        }
        guard let since = upSince else {
            upSince = now
            return false
        }
        guard now - since >= Self.confirmAfter else { return false }
        upSince = nil
        return true
    }
}

struct CursorScreenWatch {
    static let delay: TimeInterval = 0.25
    private(set) var checkScheduled = false
    private var lastScreen: Int?

    mutating func noteMove() -> Bool {
        guard !checkScheduled else { return false }
        checkScheduled = true
        return true
    }

    mutating func check(screen: Int) -> Bool {
        checkScheduled = false
        guard screen != lastScreen else { return false }
        lastScreen = screen
        return true
    }
}

class MouseTrackingManager {
    private enum Tuning {
        static let throttleInterval: CFAbsoluteTime = 0.008
        static let menuBarDeadZonePx: CGFloat = 25
    }

    static let windowListMaxAge: CFAbsoluteTime = 0.08
    static let popupPauseLimit: CFAbsoluteTime = 30
    static let blockedNoticeAfter: CFAbsoluteTime = 5

    var menuTracking = false
    var dockIsActive = false

    private var lastHandleTime: CFAbsoluteTime = 0
    private var menuTrackingStart: CFAbsoluteTime = 0
    private static let menuTrackingMaxAge: CFAbsoluteTime = 5.0

    var isFocusFollowsMouseEnabled: () -> Bool = { false }
    var isMouseButtonDown: () -> Bool = { false }
    var isPhysicalButtonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var onStalePress: () -> Void = {}
    var primaryScreenHeight: () -> CGFloat = { 0 }
    var mouseLocationNS: () -> CGPoint = { NSEvent.mouseLocation }
    var now: () -> CFAbsoluteTime = { CFAbsoluteTimeGetCurrent() }
    var resolveTopmostWindowID: ((CGPoint) -> CGWindowID?)?
    var readWindowList: () -> [StackedWindow]? = { WindowStacking.onScreen() }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var ownPID: pid_t = getpid()
    var screenAt: (CGPoint) -> NSScreen? = { _ in nil }
    var mouseTargetAt: ((CGPoint) -> CGWindowID)?
    var floatingWindowIDs: () -> Set<CGWindowID> = { [] }
    var isPopupWindow: (CGWindowID) -> Bool = { _ in false }
    var modalHolder: (HyprWindow) -> HyprWindow? = { _ in nil }
    var isWindowVisible: (CGWindowID) -> Bool = { _ in false }
    var cachedWindow: (CGWindowID) -> HyprWindow? = { _ in nil }
    var tiledPositions: () -> [CGWindowID: CGRect] = { [:] }
    var onFocusForFFM: (HyprWindow) -> Void = { _ in }
    var onUnmanagedTopmost: (StackedWindow) -> Void = { _ in }
    var standInFloaterAt: (CGPoint) -> CGWindowID? = { _ in nil }
    var onUpdateFocusBorder: (HyprWindow) -> Void = { _ in }
    var isMouseFocusSuppressed: () -> Bool = { false }
    var isOwnUIOpen: () -> Bool = { false }
    var hoverThrottleInterval: () -> CFAbsoluteTime = { Tuning.throttleInterval }
    var lastFocusedID: () -> CGWindowID = { 0 }
    var recordFocus: (CGWindowID, String) -> Void = { _, _ in }

    private struct FocusTarget {
        let windowID: CGWindowID
        let window: HyprWindow
        let reason: String
    }

    private var pausedByPopupID: CGWindowID = 0
    private var popupFirstSeen: [CGWindowID: CFAbsoluteTime] = [:]
    private var ignoredStalePopupIDs: Set<CGWindowID> = []
    private var blocked: (reason: String, since: CFAbsoluteTime, logged: Bool)?
    private var blockedThisMove = false
    var blockedReason: String? { blocked?.reason }

    struct CacheDisagreement: Equatable {
        let stackID: CGWindowID
        let cachedIDs: [CGWindowID]
    }
    private(set) var cacheDisagreement: CacheDisagreement?

    func handleMouseMove() {
        mainThreadOnly()
        guard isFFMEligible() else { return }

        let currentTime = now()
        if currentTime - lastHandleTime < hoverThrottleInterval() { return }
        lastHandleTime = currentTime

        let mouseNS = mouseLocationNS()
        let cgY = primaryScreenHeight() - mouseNS.y
        let cgPoint = CGPoint(x: mouseNS.x, y: cgY)

        if isInMenuBarDeadZone(cgPoint) { return }

        blockedThisMove = false
        let target = determineFocusTarget(at: cgPoint)
        if !blockedThisMove { clearBlocked() }
        guard let target, !isHeldByModal(target.window) else { return }
        recordFocus(target.windowID, target.reason)
        onFocusForFFM(target.window)
    }

    private func isHeldByModal(_ window: HyprWindow) -> Bool {
        guard let holder = modalHolder(window) else { return false }
        hyprLog(.debug, .mouse, "ffm-bail: \(window.windowID) held by modal \(holder.windowID)")
        return true
    }

    private func isFFMEligible() -> Bool {
        guard isFocusFollowsMouseEnabled() else { return false }
        if isMouseButtonDown() {
            if isPhysicalButtonDown() {
                noteBlocked("mouse button down")
                hyprLog(.debug, .mouse, "ffm-bail: mouseButtonDown")
                return false
            }
            hyprLog(.notice, .mouse, "press state stuck with no button held — clearing")
            onStalePress()
        }
        if menuTracking {
            let age = now() - menuTrackingStart
            if age > Self.menuTrackingMaxAge {
                hyprLog(.notice, .mouse, "menuTracking stuck for \(String(format: "%.1f", age))s — force-clearing")
                menuTracking = false
            } else {
                noteBlocked("menu tracking")
                hyprLog(.debug, .mouse, "ffm-bail: menuTracking (age=\(String(format: "%.1f", age))s)")
                return false
            }
        }
        if dockIsActive {
            noteBlocked("dock active")
            hyprLog(.debug, .mouse, "ffm-bail: dockIsActive")
            return false
        }
        if isOwnUIOpen() {
            noteBlocked("OsXLand panel open")
            hyprLog(.debug, .mouse, "ffm-bail: OsXLand panel open")
            return false
        }
        if isMouseFocusSuppressed() {
            noteBlocked("mouse focus suppressed")
            hyprLog(.debug, .mouse, "ffm-bail: mouse-focus suppressed")
            return false
        }
        return true
    }

    private func noteBlocked(_ reason: String) {
        blockedThisMove = true
        let time = now()
        if blocked?.reason != reason { clearBlocked(); blocked = (reason, time, false) }
        guard let current = blocked, !current.logged,
              time - current.since >= Self.blockedNoticeAfter else { return }
        blocked?.logged = true
        hyprLog(.notice, .mouse, "ffm blocked \(Int(time - current.since))s: \(reason)")
    }

    private func clearBlocked() {
        if let current = blocked, current.logged {
            hyprLog(.notice, .mouse, "ffm unblocked after \(Int(now() - current.since))s: \(current.reason)")
        }
        blocked = nil
    }

    private func isInMenuBarDeadZone(_ cgPoint: CGPoint) -> Bool {
        guard let screen = screenAt(cgPoint) else {
            return cgPoint.y < Tuning.menuBarDeadZonePx
        }
        let screenTopCG = primaryScreenHeight() - (screen.frame.origin.y + screen.frame.height)
        return cgPoint.y - screenTopCG < Tuning.menuBarDeadZonePx
    }

    private func determineFocusTarget(at cgPoint: CGPoint) -> FocusTarget? {
        let floating = floatingWindowIDs()
        let managed = tiledPositions()

        if let stoodIn = standInFloaterAt(cgPoint) {
            guard stoodIn != lastFocusedID(), let target = cachedWindow(stoodIn) else { return nil }
            return FocusTarget(windowID: stoodIn, window: target, reason: "ffm-stand-in")
        }

        let hit = hover(at: cgPoint)
        switch hit {
        case .blocked(let raised):
            noteBlocked("raised window \(raised.windowID) pid=\(raised.ownerPID) layer=\(raised.layer)")
            hyprLog(.debug, .mouse, "ffm-bail: over raised window \(raised.windowID) layer=\(raised.layer)")
            return nil
        case .window(let topmostID):
            if floating.contains(topmostID), isPopupWindow(topmostID) {
                noteBlocked("pop-up \(topmostID) on top")
                hyprLog(.debug, .mouse, "ffm-bail: topmost \(topmostID) is a pop-up")
                return nil
            }
            if floating.contains(topmostID), isWindowVisible(topmostID) {
                guard topmostID != lastFocusedID(), let target = cachedWindow(topmostID) else { return nil }
                return FocusTarget(windowID: topmostID, window: target, reason: "ffm-topmost-floating")
            }

            if managed[topmostID] != nil {
                guard topmostID != lastFocusedID() else { return nil }
                guard let target = cachedWindow(topmostID) else {
                    hyprLog(.debug, .mouse, "ffm-bail: topmost \(topmostID) in managed but cachedWindow nil")
                    return nil
                }
                return FocusTarget(windowID: topmostID, window: target, reason: "ffm-topmost")
            }

            noteBlocked("unmanaged window \(topmostID) on top")
            if !floating.contains(topmostID),
               let window = stackedWindows()?.first(where: { $0.windowID == topmostID }), window.layer == 0 {
                onUnmanagedTopmost(window)
            }
            hyprLog(.debug, .mouse, "ffm-bail: topmost \(topmostID) not in managed (managed.count=\(managed.count), cached=\(cachedWindow(topmostID) != nil), floating=\(floating.contains(topmostID)))")
            return nil
        case .none:
            break
        }

        let lastID = lastFocusedID()
        if lastID != 0,
           let lastRect = managed[lastID],
           lastRect.contains(cgPoint) {
            return nil
        }

        for wid in floating {
            guard isWindowVisible(wid),
                  let w = cachedWindow(wid), let frame = w.frame else { continue }
            if frame.contains(cgPoint) { return nil }
        }

        for (wid, rect) in managed {
            if rect.contains(cgPoint) {
                guard wid != lastFocusedID() else { return nil }
                guard let target = cachedWindow(wid) else { return nil }
                return FocusTarget(windowID: wid, window: target, reason: "ffm-managed")
            }
        }
        return nil
    }

    func refocusUnderCursor(afterMouseUp: Bool = false, evenIfRecorded: Bool = false) {
        mainThreadOnly()
        if let popup = openPopup(maxAge: 0) {
            hyprLog(.notice, .mouse, "refocus under cursor skipped: popup wid=\(popup.windowID) "
                    + "pid=\(popup.ownerPID) layer=\(popup.layer)")
            return
        }
        guard !menuTracking, !dockIsActive, !isOwnUIOpen() else { return }
        if afterMouseUp, isMouseFocusSuppressed() { return }
        let mouseNS = mouseLocationNS()
        let cgY = primaryScreenHeight() - mouseNS.y
        let cgPoint = CGPoint(x: mouseNS.x, y: cgY)
        let lastID = lastFocusedID()
        if standInFloaterAt(cgPoint) != nil { return }

        switch stackHit(at: cgPoint) {
        case .blocked:
            return
        case .window(let topmostID):
            if floatingWindowIDs().contains(topmostID), isWindowVisible(topmostID) { return }
            let cached = tiledPositions()
            if let rect = cached[topmostID] {
                noteCacheAgreement(stackID: topmostID, rect: rect, cached: cached, at: cgPoint)
                guard topmostID != lastID || evenIfRecorded, let target = cachedWindow(topmostID) else { return }
                refocus(target)
                return
            }
        case .none:
            break
        }

        if !evenIfRecorded, lastID != 0, let lastRect = tiledPositions()[lastID], lastRect.contains(cgPoint) {
            return
        }

        for wid in floatingWindowIDs() where isWindowVisible(wid) {
            if let f = cachedWindow(wid)?.frame, f.contains(cgPoint) { return }
        }

        for (wid, rect) in tiledPositions() {
            if rect.contains(cgPoint), let target = cachedWindow(wid) {
                refocus(target)
                return
            }
        }
    }

    private func refocus(_ target: HyprWindow) {
        if isHeldByModal(target) { return }
        recordFocus(target.windowID, "refocus-under-cursor")
        if isFocusFollowsMouseEnabled() {
            onFocusForFFM(target)
        } else {
            onUpdateFocusBorder(target)
        }
    }

    private func noteCacheAgreement(stackID: CGWindowID, rect: CGRect,
                                    cached: [CGWindowID: CGRect], at point: CGPoint) {
        guard !rect.contains(point) else {
            cacheDisagreement = nil
            return
        }
        let found = CacheDisagreement(
            stackID: stackID,
            cachedIDs: cached.filter { $0.value.contains(point) }.keys.sorted())
        guard found != cacheDisagreement else { return }
        cacheDisagreement = found
        hyprLog(.notice, .mouse, "refocus under cursor: window list has tile \(stackID) at "
                + "(\(Int(point.x)),\(Int(point.y))), cached rect \(rect) does not hold the point, "
                + "cache names \(found.cachedIDs) — stale layout cache, following the window list")
    }

    private var windowListCache: (windows: [StackedWindow], time: CFAbsoluteTime)?

    func invalidateWindowListCache() {
        windowListCache = nil
    }

    func stackedWindows(maxAge: CFAbsoluteTime = MouseTrackingManager.windowListMaxAge) -> [StackedWindow]? {
        let now = now()
        if let cache = windowListCache, now - cache.time < maxAge {
            return cache.windows
        }
        guard let windows = readWindowList() else { return nil }
        windowListCache = (windows, now)
        return windows
    }

    func openPopup(maxAge: CFAbsoluteTime = MouseTrackingManager.windowListMaxAge) -> StackedWindow? {
        guard let windows = stackedWindows(maxAge: maxAge) else { return nil }
        return livePopup(in: windows, frontmostPID: frontmostPID())
    }

    func livePopup(in windows: [StackedWindow], frontmostPID front: pid_t?) -> StackedWindow? {
        let popups = WindowStacking.openPopups(in: windows, frontmostPID: front, ownPID: ownPID)
        let time = now()
        let ids = Set(popups.map(\.windowID))
        popupFirstSeen = popupFirstSeen.filter { ids.contains($0.key) }
        ignoredStalePopupIDs.formIntersection(ids)
        for popup in popups {
            let firstSeen = popupFirstSeen[popup.windowID] ?? time
            popupFirstSeen[popup.windowID] = firstSeen
            if time - firstSeen < Self.popupPauseLimit { return popup }
            if ignoredStalePopupIDs.insert(popup.windowID).inserted {
                hyprLog(.notice, .mouse, "ignoring popup \(popup.windowID) pid=\(popup.ownerPID) "
                        + "layer=\(popup.layer): open \(Int(Self.popupPauseLimit))s, treated as part of the app")
            }
        }
        return nil
    }

    func hitTest(at point: CGPoint, maxAge: CFAbsoluteTime = MouseTrackingManager.windowListMaxAge) -> WindowStacking.Hit {
        guard let windows = stackedWindows(maxAge: maxAge) else { return .none }
        if let own = ownWindowHit(at: point, in: windows) { return .blocked(own) }
        return WindowStacking.hitTest(point, in: windows, frontmostPID: frontmostPID(), ownPID: ownPID,
                                      managedFloaters: floatingWindowIDs(), mouseTarget: mouseTargetAt)
    }

    private func ownWindowHit(at point: CGPoint, in windows: [StackedWindow]) -> StackedWindow? {
        guard standInFloaterAt(point) == nil else { return nil }
        return WindowStacking.ownWindow(at: point, in: windows, ownPID: ownPID, mouseTarget: mouseTargetAt)
    }

    private func stackHit(at point: CGPoint) -> WindowStacking.Hit {
        if let resolve = resolveTopmostWindowID {
            return resolve(point).map { .window($0) } ?? .none
        }
        return hitTest(at: point)
    }

    private func hover(at point: CGPoint) -> WindowStacking.Hit {
        if let resolve = resolveTopmostWindowID {
            return resolve(point).map { .window($0) } ?? .none
        }
        guard let windows = stackedWindows() else { return .none }
        let front = frontmostPID()
        if let popup = livePopup(in: windows, frontmostPID: front) {
            if popup.windowID != pausedByPopupID {
                pausedByPopupID = popup.windowID
                hyprLog(.notice, .mouse, "ffm paused: popup wid=\(popup.windowID) pid=\(popup.ownerPID) "
                        + "layer=\(popup.layer) bounds=\(popup.bounds.map { "\($0)" } ?? "nil")")
            }
            return .blocked(popup)
        }
        if pausedByPopupID != 0 {
            hyprLog(.notice, .mouse, "ffm resumed: popup \(pausedByPopupID) gone")
            pausedByPopupID = 0
        }
        if let own = ownWindowHit(at: point, in: windows) { return .blocked(own) }
        return WindowStacking.hitTest(point, in: windows, frontmostPID: front, ownPID: ownPID,
                                      managedFloaters: floatingWindowIDs(), mouseTarget: mouseTargetAt)
    }

    func menuTrackingBegan() {
        mainThreadOnly()
        menuTracking = true
        menuTrackingStart = now()
    }

    func menuTrackingEnded() {
        mainThreadOnly()
        menuTracking = false
        if let w = cachedWindow(lastFocusedID()) {
            onUpdateFocusBorder(w)
        }
    }
}
