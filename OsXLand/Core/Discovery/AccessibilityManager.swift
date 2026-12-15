import Cocoa

class AccessibilityManager {
    static func isAccessibilityEnabled() -> Bool {
        AXIsProcessTrusted()
    }

    static func promptForAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
    }

    private struct CGWindowInfo {
        let windowID: CGWindowID
        let bounds: CGRect
        let alpha: CGFloat
        let name: String?
        let layer: Int

        var facts: WindowAdmissionFilter.CGWindowFacts {
            .init(layer: layer, alpha: alpha, size: bounds.size)
        }
    }

    private var cgWindowCacheTime: CFAbsoluteTime = 0
    private var cgWindowCacheData: [pid_t: [CGWindowInfo]] = [:]
    private let cgWindowCacheTTL: CFAbsoluteTime = 0.05

    private var axListFailures: [pid_t: Int] = [:]
    private var axFrameDrops: [pid_t: Int] = [:]

    private var loggedDrops: Set<String> = []
    private var loggedPopUps: Set<CGWindowID> = []
    private var quickLookVerdicts: [CGWindowID: String] = [:]

    private(set) var unreadableWindowIDs: Set<CGWindowID> = []
    private(set) var readWindowIDs: Set<CGWindowID> = []
    private(set) var filteredWindowIDs: Set<CGWindowID> = []
    private(set) var lookedAtWindowIDs: Set<CGWindowID> = []

    static let discoveryMessagingTimeout: Float = 0.25

    var stallBackoff = StallBackoff()
    private var pacing = WalkPacing()
    private(set) var lastWalkDuration: TimeInterval = 0
    var now: () -> Date = { Date() }

    var unboundWindowIDs: Set<CGWindowID> = []

    private var walkLines: [pid_t: Set<String>] = [:]

    var secondsUntilABackoffEnds: TimeInterval? {
        [stallBackoff.secondsUntilNextProbe(now: now()), pacing.secondsUntilRetry].compactMap { $0 }.min()
    }

    var cachedWindowLookup: ((CGWindowID) -> HyprWindow?)?

    private func cgWindowsByPID() -> [pid_t: [CGWindowInfo]] {
        let now = CFAbsoluteTimeGetCurrent()
        if now - cgWindowCacheTime < cgWindowCacheTTL && !cgWindowCacheData.isEmpty {
            return cgWindowCacheData
        }
        var result: [pid_t: [CGWindowInfo]] = [:]
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return result
        }
        for info in windowList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  WindowAdmissionFilter.walkedLayers.contains(layer),
                  let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }

            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1.0
            let name = info[kCGWindowName as String] as? String

            let bounds = CGRect(
                x: boundsDict["X"] ?? 0, y: boundsDict["Y"] ?? 0,
                width: boundsDict["Width"] ?? 0, height: boundsDict["Height"] ?? 0
            )
            result[pid, default: []].append(CGWindowInfo(windowID: wid, bounds: bounds, alpha: alpha,
                                                         name: name, layer: layer))
        }
        cgWindowCacheData = result
        cgWindowCacheTime = now
        return result
    }

    private func axFrame(for element: AXUIElement) -> CGRect? {
        var posValue: AnyObject?
        var sizeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posVal = posValue, let sizeVal = sizeValue else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posVal as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return (value as? NSNumber)?.boolValue
    }

    private static func text(_ frame: CGRect?) -> String {
        guard let f = frame else { return "none" }
        return "(\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height)))"
    }

    private func logDropOnce(_ element: AXUIElement, pid: pid_t, bundle: String,
                             role: String?, subrole: String?, isModal: Bool,
                             reason: WindowAdmissionFilter.DropReason,
                             cgEntries: [CGWindowInfo]) -> CGWindowID? {
        let wid = windowID(for: element)
        let key = wid.map { "\($0)" } ?? "\(pid):\(role ?? "nil"):\(subrole ?? "nil")"
        guard loggedDrops.insert(key).inserted else { return wid }
        let title = stringAttribute(element, kAXTitleAttribute).map { String($0.prefix(80)) } ?? ""
        let roleDescription = stringAttribute(element, kAXRoleDescriptionAttribute) ?? "nil"
        let identifier = stringAttribute(element, kAXIdentifierAttribute) ?? "nil"
        let cg = wid.flatMap { id in cgEntries.first { $0.windowID == id } }
        let cgText = cg.map {
            String(format: "layer%d alpha=%.2f size=%dx%d", $0.layer, Double($0.alpha),
                   Int($0.bounds.width), Int($0.bounds.height))
        } ?? "none"
        let subroleText = reason == .role ? stringAttribute(element, kAXSubroleAttribute) : subrole
        let modal = reason == .role ? (boolAttribute(element, kAXModalAttribute) ?? false) : isModal
        hyprLog(.notice, .discovery, "AX filter dropped: wid=\(wid.map { "\($0)" } ?? "none") pid=\(pid) "
                + "bundle=\(bundle) reason=\(reason.rawValue) role=\(role ?? "nil") "
                + "subrole=\(subroleText ?? "nil") roleDesc=\(roleDescription) ident=\(identifier) "
                + "modal=\(modal) title='\(title)' frame=\(Self.text(axFrame(for: element))) cg=\(cgText)")
        return wid
    }

    private func notePopUpAdmitted(_ windowID: CGWindowID, pid: pid_t, bundle: String,
                                   popUp: HyprWindow.PopUp, frame: CGRect, cg: CGWindowInfo,
                                   isRegularApp: Bool) {
        guard loggedPopUps.insert(windowID).inserted else { return }
        hyprLog(.notice, .discovery, "pop-up admitted: wid=\(windowID) pid=\(pid) bundle=\(bundle)"
                + " subrole=\(popUp.subrole ?? "nil") modal=\(popUp.isModal) layer=\(cg.layer)"
                + (isRegularApp ? "" : " app=notRegular") + " frame=\(Self.text(frame)) — floats")
    }

    private func noteQuickLookVerdict(_ verdict: WindowAdmissionFilter.Verdict,
                                      windowID: CGWindowID, pid: pid_t, bundle: String,
                                      frame: () -> CGRect?, cg: CGWindowInfo?) {
        let key: String
        switch verdict {
        case .quickLookPanel: key = "admitted"
        case .dropped(let reason): key = reason.rawValue
        case .standard, .popUp: return
        }
        guard quickLookVerdicts[windowID] != key else { return }
        quickLookVerdicts[windowID] = key
        let cgText = cg.map { String(format: "layer%d alpha=%.2f", $0.layer, Double($0.alpha)) } ?? "none"
        if key == "admitted" {
            hyprLog(.notice, .discovery, "quick look panel admitted: wid=\(windowID) pid=\(pid) "
                    + "bundle=\(bundle) cg=\(cgText) frame=\(Self.text(frame())) — floats")
        } else {
            hyprLog(.notice, .discovery, "quick look panel not admitted: wid=\(windowID) pid=\(pid) "
                    + "bundle=\(bundle) reason=\(key) cg=\(cgText) frame=\(Self.text(frame()))")
        }
    }

    private func windowID(for element: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        let err = _AXUIElementGetWindow(element, &wid)
        return err == .success && wid != 0 ? wid : nil
    }

    func focusedWindowID(ofPID pid: pid_t) -> CGWindowID? {
        if stallBackoff.isBackingOff(pid, now: now()) { return nil }
        let appRef = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appRef, Self.discoveryMessagingTimeout)
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appRef, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let val = value,
              CFGetTypeID(val) == AXUIElementGetTypeID() else { return nil }
        return windowID(for: val as! AXUIElement)
    }

    func axWindow(forWindowID target: CGWindowID) -> (element: AXUIElement, ownerPID: pid_t)? {
        let owner = cgWindowsByPID().first { _, windows in
            windows.contains { $0.windowID == target }
        }
        guard let pid = owner?.key else { return nil }
        let appRef = AXUIElementCreateApplication(pid)
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &value) == .success,
              let axWindows = value as? [AXUIElement],
              let element = axWindows.first(where: { windowID(for: $0) == target }) else { return nil }
        return (element, pid)
    }

    static let revealRetryMessagingTimeout: Float = 0.05

    func revealRetryWindows(_ ids: Set<CGWindowID>, ofPID pid: pid_t) -> [HyprWindow]? {
        let appRef = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appRef, Self.revealRetryMessagingTimeout)
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &value) == .success,
              let axWindows = value as? [AXUIElement] else { return nil }
        noteWindowListAnswered(pid)
        return axWindows.compactMap { element in
            guard let id = windowID(for: element), ids.contains(id) else { return nil }
            return HyprWindow(element: element, windowID: id, ownerPID: pid)
        }
    }

    enum HiddenWindowState {
        case minimized
        case appHidden
        case present
        case absent
    }

    func noteWindowListAnswered(_ pid: pid_t) {
        stallBackoff.noteSuccess(pid)
    }

    func noteUnknownWindows(_ ids: [CGWindowID], of pid: pid_t) -> [CGWindowID] {
        guard stallBackoff.isStalled(pid) else { return [] }
        return stallBackoff.noteUnknownWindows(ids, of: pid, now: now())
    }

    func isStalled(pid: pid_t) -> Bool {
        stallBackoff.isStalled(pid)
    }

    func isBackingOff(pid: pid_t) -> Bool {
        stallBackoff.isBackingOff(pid, now: now())
    }

    func hiddenWindowState(windowID target: CGWindowID, pid: pid_t) -> HiddenWindowState? {
        if NSRunningApplication(processIdentifier: pid)?.isHidden == true { return .appHidden }
        if stallBackoff.isBackingOff(pid, now: now()) { return nil }
        let appRef = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appRef, Self.discoveryMessagingTimeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &value)
        guard result == .success, let axWindows = value as? [AXUIElement] else { return nil }
        for axWin in axWindows {
            guard windowID(for: axWin) == target else { continue }
            var minimized: AnyObject?
            AXUIElementCopyAttributeValue(axWin, kAXMinimizedAttribute as CFString, &minimized)
            return (minimized as? Bool) == true ? .minimized : .present
        }
        return .absent
    }

    static func isWalked(policy: NSApplication.ActivationPolicy, pid: pid_t, bundleID: String?,
                         excludedBundleIDs: Set<String>, ownPID: pid_t = getpid()) -> Bool {
        policy == .regular && pid != ownPID && !excludedBundleIDs.contains(bundleID ?? "")
    }

    static func isWalkedOtherApp(policy: NSApplication.ActivationPolicy, pid: pid_t, bundleID: String?,
                                 excludedBundleIDs: Set<String>, windows: [WindowAdmissionFilter.CGWindowFacts],
                                 ownPID: pid_t = getpid()) -> Bool {
        guard policy != .regular, pid != ownPID, !excludedBundleIDs.contains(bundleID ?? "") else { return false }
        let side = WindowAdmissionFilter.minimumPopUpSide
        return windows.contains {
            $0.layer == 0 && $0.alpha > 0.01 && $0.size.width >= side && $0.size.height >= side
        }
    }

    static func isUnanswered(_ error: AXError) -> Bool {
        switch AXFault.classify(error, .read) {
        case .none, .unsupported, .stale: return false
        default: return true
        }
    }

    static func isFilterAnswer(_ reason: WindowAdmissionFilter.DropReason, roleError: AXError) -> Bool {
        !(reason == .role && isUnanswered(roleError))
    }

    static func heldForUnansweredElements(_ count: Int, visible: [CGWindowID],
                                          read: Set<CGWindowID>) -> Set<CGWindowID> {
        count > 0 ? Set(visible).subtracting(read) : []
    }

    func getAllWindows() -> [HyprWindow] {
        guard AXIsProcessTrusted() else { return [] }

        let walkStarted = now()
        let cgWindows = cgWindowsByPID()
        var windows: [HyprWindow] = []
        var usedIDs: Set<CGWindowID> = []
        var unreadable: Set<CGWindowID> = []
        var filtered: Set<CGWindowID> = []
        var unbound: Set<CGWindowID> = []
        var lookedAt: Set<CGWindowID> = []
        var skipped: [String] = []
        var overBudget: [pid_t] = []
        var overBudgetBundles: [String] = []

        let excludedBundleIDs: Set<String> = [
            "com.apple.quicklook.QuickLookUIService",
            "com.apple.QuickLookDaemon",
        ]

        let running = NSWorkspace.shared.runningApplications.filter {
            Self.isWalked(policy: $0.activationPolicy, pid: $0.processIdentifier,
                          bundleID: $0.bundleIdentifier, excludedBundleIDs: excludedBundleIDs)
                || Self.isWalkedOtherApp(policy: $0.activationPolicy, pid: $0.processIdentifier,
                                         bundleID: $0.bundleIdentifier, excludedBundleIDs: excludedBundleIDs,
                                         windows: (cgWindows[$0.processIdentifier] ?? []).map(\.facts))
        }
        let byPID = Dictionary(running.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let apps = pacing.order(running.map(\.processIdentifier)).compactMap { byPID[$0] }
        let probes = stallBackoff.probeTargets(among: apps.map(\.processIdentifier), now: walkStarted)

        var quickLookSeen: Set<CGWindowID> = []

        for app in apps {
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? "pid \(pid)"
            let isRegular = app.activationPolicy == .regular
            let cgEntries = cgWindows[pid] ?? []
            let candidates = cgEntries.filter { $0.layer == 0 }
            let visible = candidates.filter { $0.alpha > 0.01 }
            let appStarted = now()
            if stallBackoff.isStalled(pid) && !probes.contains(pid) {
                unreadable.formUnion(visible.map(\.windowID))
                skipped.append(bundle)
                continue
            }
            if pacing.shouldSkip(pid, elapsed: appStarted.timeIntervalSince(walkStarted)) {
                unreadable.formUnion(visible.map(\.windowID))
                skipped.append(bundle)
                overBudget.append(pid)
                overBudgetBundles.append(bundle)
                continue
            }
            if probes.contains(pid) { stallBackoff.noteProbe(pid, now: appStarted) }
            defer { pacing.noteCost(pid, now().timeIntervalSince(appStarted)) }

            let appRef = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appRef, Self.discoveryMessagingTimeout)
            var value: AnyObject?
            let result = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &value)
            guard result == .success, let axWindows = value as? [AXUIElement] else {
                unreadable.formUnion(visible.map(\.windowID))
                let wait = stallBackoff.noteListReadFailure(pid, error: result, now: appStarted)
                let n = (axListFailures[pid] ?? 0) + 1
                axListFailures[pid] = n
                if n == 1 {
                    hyprLog(.notice, .discovery, "AX window-list read FAILED for \(bundle) (err \(result.rawValue)) — \(candidates.count) on-screen window(s) drop from this snapshot"
                            + (wait.map { "; asked again in \(Int(($0 * 1000).rounded()))ms" } ?? ""))
                }
                continue
            }
            stallBackoff.noteSuccess(pid)
            lookedAt.formUnion(cgEntries.map(\.windowID))
            if let n = axListFailures.removeValue(forKey: pid) {
                hyprLog(.notice, .discovery, "AX window-list read recovered for \(bundle) after \(n) failed cycle(s)")
            }

            if cgEntries.isEmpty && app.isHidden {
                noteWalkLines([:], pid: pid)
                continue
            }

            var axEntries: [(element: AXUIElement, frame: CGRect, spiID: CGWindowID?)] = []
            var quickLookEntries: [(element: AXUIElement, windowID: CGWindowID, frame: CGRect)] = []
            var popUpEntries: [(element: AXUIElement, windowID: CGWindowID, frame: CGRect,
                                popUp: HyprWindow.PopUp)] = []
            var quickLookOwnIDs: Set<CGWindowID> = []
            var frameDropCount = 0
            var unansweredElements = 0
            var unansweredErrors: [Int32] = []
            var lines: [String: String] = [:]
            func noteUnbound(_ reason: String, id: CGWindowID?, frame: CGRect?, detail: String = "") {
                let key = "unbound:\(reason):\(id.map { "\($0)" } ?? Self.text(frame))"
                lines[key] = "AX window unbound: bundle=\(bundle) pid=\(pid) wid=\(id.map { "\($0)" } ?? "none")"
                    + " reason=\(reason)\(detail) frame=\(Self.text(frame))"
            }
            for axWin in axWindows {
                AXUIElementSetMessagingTimeout(axWin, Self.discoveryMessagingTimeout)
                var minimized: AnyObject?
                AXUIElementCopyAttributeValue(axWin, kAXMinimizedAttribute as CFString, &minimized)
                if let min = minimized as? Bool, min { continue }

                var roleValue: AnyObject?
                let roleError = AXUIElementCopyAttributeValue(axWin, kAXRoleAttribute as CFString, &roleValue)
                let role = roleError == .success ? roleValue as? String : nil
                let isWindowRole = role == kAXWindowRole as String
                let subrole = isWindowRole ? stringAttribute(axWin, kAXSubroleAttribute) : nil
                let isModal = isWindowRole ? (boolAttribute(axWin, kAXModalAttribute) ?? false) : false
                let isQuickLook = WindowAdmissionFilter.isQuickLookSubrole(subrole)
                let ownID = isQuickLook ? windowID(for: axWin) : nil
                let ownCG = ownID.flatMap { id in cgEntries.first { $0.windowID == id } }
                if let ownID { quickLookOwnIDs.insert(ownID) }
                var popUpID: CGWindowID?
                var popUpCG: CGWindowInfo?

                let verdict = WindowAdmissionFilter.classify(
                    role: role, subrole: subrole, isModal: isModal, isRegularApp: isRegular,
                    isFullScreen: { self.boolAttribute(axWin, "AXFullScreen") == true },
                    cgWindow: {
                        if isQuickLook { return ownCG?.facts }
                        popUpID = self.windowID(for: axWin)
                        popUpCG = popUpID.flatMap { id in cgEntries.first { $0.windowID == id } }
                        return popUpCG?.facts
                    },
                    isResizable: {
                        var settable = DarwinBoolean(false)
                        let sizeSettable: Bool? = AXUIElementIsAttributeSettable(
                            axWin, kAXSizeAttribute as CFString, &settable) == .success ? settable.boolValue : nil
                        return HyprWindow.isResizable(sizeSettable: sizeSettable, declared: {
                            popUpID.flatMap(DeclaredSizeLimits.read)
                        })
                    }
                )

                switch verdict {
                case .standard:
                    let spiID = windowID(for: axWin)
                    guard !cgEntries.isEmpty else {
                        if let spiID { unbound.insert(spiID) }
                        noteUnbound("noOnScreenWindow", id: spiID, frame: nil)
                        continue
                    }
                    guard let frame = axFrame(for: axWin) else {
                        if let spiID { unreadable.insert(spiID) } else { unansweredElements += 1 }
                        frameDropCount += 1
                        noteUnbound("frameUnreadable", id: spiID, frame: nil)
                        continue
                    }
                    axEntries.append((element: axWin, frame: frame, spiID: spiID))
                case .quickLookPanel:
                    guard let id = ownID, let frame = axFrame(for: axWin) else {
                        frameDropCount += 1
                        continue
                    }
                    quickLookSeen.insert(id)
                    noteQuickLookVerdict(verdict, windowID: id, pid: pid, bundle: bundle,
                                         frame: { frame }, cg: ownCG)
                    quickLookEntries.append((element: axWin, windowID: id, frame: frame))
                case .popUp:
                    guard let id = popUpID, let cg = popUpCG, let frame = axFrame(for: axWin) else {
                        frameDropCount += 1
                        continue
                    }
                    let popUp = HyprWindow.PopUp(subrole: subrole, isModal: isModal, layer: cg.layer)
                    notePopUpAdmitted(id, pid: pid, bundle: bundle, popUp: popUp, frame: frame, cg: cg,
                                      isRegularApp: isRegular)
                    popUpEntries.append((element: axWin, windowID: id, frame: frame, popUp: popUp))
                case .dropped(let reason):
                    let answered = Self.isFilterAnswer(reason, roleError: roleError)
                    if !answered {
                        unansweredElements += 1
                        unansweredErrors.append(roleError.rawValue)
                    }
                    if isQuickLook, let id = ownID {
                        quickLookSeen.insert(id)
                        noteQuickLookVerdict(verdict, windowID: id, pid: pid, bundle: bundle,
                                             frame: { self.axFrame(for: axWin) }, cg: ownCG)
                    } else if let id = logDropOnce(axWin, pid: pid, bundle: bundle, role: role,
                                                   subrole: subrole, isModal: isModal, reason: reason,
                                                   cgEntries: cgEntries), answered,
                              reason != .noVisibleWindow {
                        filtered.insert(id)
                    }
                }
            }

            if frameDropCount > 0 {
                let n = (axFrameDrops[pid] ?? 0) + 1
                axFrameDrops[pid] = n
                if n == 1 {
                    hyprLog(.notice, .discovery, "AX frame read FAILED for \(frameDropCount) window(s) of \(bundle) — dropped from this snapshot")
                }
            } else if let n = axFrameDrops.removeValue(forKey: pid) {
                hyprLog(.notice, .discovery, "AX frame reads recovered for \(bundle) after \(n) affected cycle(s)")
            }

            for entry in quickLookEntries where !usedIDs.contains(entry.windowID) {
                let hw = HyprWindow(element: entry.element, windowID: entry.windowID, ownerPID: pid)
                hw.isQuickLookPanel = true
                hw.cachedFrame = entry.frame
                hw.seedMinimumSize(bundleIdentifier: app.bundleIdentifier)
                windows.append(hw)
                usedIDs.insert(entry.windowID)
            }
            usedIDs.formUnion(quickLookOwnIDs)
            for entry in popUpEntries where !usedIDs.contains(entry.windowID) {
                let hw = HyprWindow(element: entry.element, windowID: entry.windowID, ownerPID: pid)
                hw.popUp = entry.popUp
                hw.bundleID = app.bundleIdentifier
                hw.cachedFrame = entry.frame
                hw.seedMinimumSize(bundleIdentifier: app.bundleIdentifier)
                windows.append(hw)
                usedIDs.insert(entry.windowID)
            }

            let match = AXWindowMatcher.match(
                axEntries.map { AXWindowMatcher.Element(frame: $0.frame, spiID: $0.spiID) },
                candidates: visible.map { AXWindowMatcher.Candidate(windowID: $0.windowID, bounds: $0.bounds) },
                used: usedIDs,
                isRealWindow: { id in cgEntries.contains { $0.windowID == id } || self.cgWindowOwner(id) == pid }
            )
            for bound in match.bound {
                let entry = axEntries[bound.index]
                usedIDs.insert(bound.windowID)
                let hw = HyprWindow(element: entry.element, windowID: bound.windowID, ownerPID: pid)
                hw.cachedFrame = entry.frame
                hw.seedMinimumSize(bundleIdentifier: app.bundleIdentifier)
                windows.append(hw)
                if let distance = bound.fallbackDistance {
                    let cg = visible.first { $0.windowID == bound.windowID }
                    lines["fallback:\(bound.windowID)"] = "AX position fallback bound: bundle=\(bundle) pid=\(pid)"
                        + " wid=\(bound.windowID) spi=\(entry.spiID.map { "\($0) (not a window)" } ?? "failed")"
                        + " distance=\(Int(distance.rounded())) frame=\(Self.text(entry.frame))"
                        + " cg=\(Self.text(cg?.bounds))"
                }
            }
            for miss in match.unbound {
                let entry = axEntries[miss.index]
                switch miss.reason {
                case .offScreen(let id):
                    unbound.insert(id)
                    noteUnbound("idOffScreen", id: id, frame: entry.frame)
                case .taken(let id):
                    noteUnbound("idTaken", id: id, frame: entry.frame)
                case .noCandidate:
                    noteUnbound("noFallbackCandidate", id: nil, frame: entry.frame)
                case .tooFar(let nearest, let distance):
                    noteUnbound("fallbackTooFar", id: nil, frame: entry.frame,
                                detail: " nearest=\(nearest) distance=\(Int(distance.rounded()))")
                }
            }
            let heldForElements = Self.heldForUnansweredElements(
                unansweredElements, visible: visible.map(\.windowID), read: usedIDs)
            if unansweredElements > 0 {
                unreadable.formUnion(heldForElements)
                lines["unanswered"] = "AX window list answered but \(unansweredElements) element(s) did not:"
                    + " bundle=\(bundle) pid=\(pid) listed=\(axWindows.count) onScreen=\(visible.count)"
                    + " roleErrors=\(unansweredErrors) — holding \(heldForElements.sorted())"
            }
            noteWalkLines(lines, pid: pid)
        }
        quickLookVerdicts = quickLookVerdicts.filter { quickLookSeen.contains($0.key) }
        let runningPIDs = Set(apps.map(\.processIdentifier))
        stallBackoff.retain(runningPIDs)
        walkLines = walkLines.filter { runningPIDs.contains($0.key) }
        if Set(overBudget) != Set(pacing.skippedLastWalk) {
            if overBudget.isEmpty {
                hyprLog(.notice, .discovery, "AX walk within its budget again")
            } else {
                hyprLog(.notice, .discovery, "AX walk over its \(Int(WalkPacing.budget * 1000))ms budget:"
                        + " skipped \(overBudgetBundles) — their windows are held, and they are asked first next walk")
            }
        }
        pacing.finishWalk(skipped: overBudget, running: runningPIDs)
        unreadableWindowIDs = unreadable
        filteredWindowIDs = filtered
        lookedAtWindowIDs = lookedAt
        readWindowIDs = Set(windows.map(\.windowID))
        unboundWindowIDs = unbound
        lastWalkDuration = now().timeIntervalSince(walkStarted)
        hyprLog(.debug, .discovery, "AX walk: apps=\(apps.count) windows=\(windows.count) unreadable=\(unreadable.count) \(Int((lastWalkDuration * 1000).rounded()))ms"
                + (skipped.isEmpty ? "" : " skipped=\(skipped)"))
        return windows
    }

    private func noteWalkLines(_ lines: [String: String], pid: pid_t) {
        let before = walkLines[pid] ?? []
        for key in lines.keys.sorted() where !before.contains(key) {
            hyprLog(.notice, .discovery, lines[key]!)
        }
        walkLines[pid] = Set(lines.keys)
    }

    private func cgWindowOwner(_ id: CGWindowID) -> pid_t? {
        var values: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id))]
        let array = values.withUnsafeMutableBufferPointer {
            CFArrayCreate(nil, $0.baseAddress, 1, nil)
        }
        guard let array,
              let info = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return nil }
        return info.first?[kCGWindowOwnerPID as String] as? pid_t
    }

    func getFocusedWindow() -> HyprWindow? {
        guard AXIsProcessTrusted() else { return nil }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = frontApp.processIdentifier
        let appRef = AXUIElementCreateApplication(pid)

        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(appRef, kAXFocusedWindowAttribute as CFString, &value)
        guard result == .success,
              let val = value,
              CFGetTypeID(val) == AXUIElementGetTypeID() else { return nil }
        let focusedAX = val as! AXUIElement

        if let wid = windowID(for: focusedAX), let cached = cachedWindowLookup?(wid) {
            return cached
        }

        return getAllWindows().first { CFEqual($0.element, focusedAX) }
    }

    func getActualFocusedStandardWindow() -> HyprWindow? {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular,
              app.processIdentifier != getpid() else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var raw: AnyObject?
        guard AXUIElementCopyAttributeValue(
            appElement, kAXFocusedWindowAttribute as CFString, &raw
        ) == .success,
        let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = raw as! AXUIElement

        func string(_ attribute: String) -> String? {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
                return nil
            }
            return value as? String
        }
        func flag(_ attribute: String) -> Bool? {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                  let number = value as? NSNumber else { return nil }
            return number.boolValue
        }

        guard string(kAXRoleAttribute as String) == kAXWindowRole as String,
              string(kAXSubroleAttribute as String) == kAXStandardWindowSubrole as String,
              flag(kAXModalAttribute as String) == false,
              flag(kAXMinimizedAttribute as String) == false,
              flag("AXFullScreen") == false,
              let id = windowID(for: element), let frame = axFrame(for: element) else { return nil }
        let window = HyprWindow(element: element, windowID: id, ownerPID: app.processIdentifier)
        window.cachedFrame = frame
        window.seedMinimumSize(bundleIdentifier: app.bundleIdentifier)
        return window
    }

    func windowInDirection(
        _ direction: Direction,
        from window: HyprWindow,
        among windows: [HyprWindow],
        frameFor: (HyprWindow) -> CGRect? = { $0.frame }
    ) -> HyprWindow? {
        guard let sourceFrame = frameFor(window) else { return nil }

        struct Scored {
            let window: HyprWindow
            let edgeGap: CGFloat
            let perpOverlap: CGFloat
            let containsRay: Bool
            let perpReadingOrder: CGFloat
        }

        var candidates: [Scored] = []

        for candidate in windows where candidate != window {
            guard let cf = frameFor(candidate) else { continue }

            let edgeGap: CGFloat
            let perpOverlap: CGFloat
            let containsRay: Bool
            let perpReadingOrder: CGFloat

            switch direction {
            case .left:
                guard cf.maxX <= sourceFrame.minX + 1 else { continue }
                edgeGap = sourceFrame.minX - cf.maxX
                perpOverlap = max(0, min(cf.maxY, sourceFrame.maxY) - max(cf.minY, sourceFrame.minY))
                let centerY = sourceFrame.midY
                containsRay = cf.minY <= centerY && centerY <= cf.maxY
                perpReadingOrder = cf.minY
            case .right:
                guard cf.minX >= sourceFrame.maxX - 1 else { continue }
                edgeGap = cf.minX - sourceFrame.maxX
                perpOverlap = max(0, min(cf.maxY, sourceFrame.maxY) - max(cf.minY, sourceFrame.minY))
                let centerY = sourceFrame.midY
                containsRay = cf.minY <= centerY && centerY <= cf.maxY
                perpReadingOrder = cf.minY
            case .up:
                guard cf.maxY <= sourceFrame.minY + 1 else { continue }
                edgeGap = sourceFrame.minY - cf.maxY
                perpOverlap = max(0, min(cf.maxX, sourceFrame.maxX) - max(cf.minX, sourceFrame.minX))
                let centerX = sourceFrame.midX
                containsRay = cf.minX <= centerX && centerX <= cf.maxX
                perpReadingOrder = cf.minX
            case .down:
                guard cf.minY >= sourceFrame.maxY - 1 else { continue }
                edgeGap = cf.minY - sourceFrame.maxY
                perpOverlap = max(0, min(cf.maxX, sourceFrame.maxX) - max(cf.minX, sourceFrame.minX))
                let centerX = sourceFrame.midX
                containsRay = cf.minX <= centerX && centerX <= cf.maxX
                perpReadingOrder = cf.minX
            }

            guard perpOverlap > 0 || containsRay else { continue }

            candidates.append(Scored(
                window: candidate,
                edgeGap: edgeGap,
                perpOverlap: perpOverlap,
                containsRay: containsRay,
                perpReadingOrder: perpReadingOrder
            ))
        }

        guard !candidates.isEmpty else { return nil }

        candidates.sort { a, b in
            if abs(a.edgeGap - b.edgeGap) > 0.5 {
                return a.edgeGap < b.edgeGap
            }
            if a.containsRay != b.containsRay {
                return a.containsRay && !b.containsRay
            }
            if abs(a.perpOverlap - b.perpOverlap) > 0.5 {
                return a.perpOverlap > b.perpOverlap
            }
            return a.perpReadingOrder < b.perpReadingOrder
        }

        return candidates.first?.window
    }
}

struct StallBackoff {
    var initial: TimeInterval = 0.5
    var cap: TimeInterval = 8
    static let dueRetry: TimeInterval = 1.0
    static let newWindowRetry: TimeInterval = 0.1
    static let maxNewWindowProbes = 2
    private var until: [pid_t: Date] = [:]
    private var interval: [pid_t: TimeInterval] = [:]
    private var lastProbe: [pid_t: Date] = [:]
    private var newWindowAsk: [pid_t: Date] = [:]
    private var newWindows: [pid_t: Set<CGWindowID>] = [:]
    private var earlyAsk: [pid_t: Date] = [:]

    var stalledPIDs: Set<pid_t> { Set(until.keys) }

    func isStalled(_ pid: pid_t) -> Bool { until[pid] != nil }

    func isBackingOff(_ pid: pid_t, now: Date) -> Bool {
        guard let until = until[pid] else { return false }
        return now < until
    }

    func isDue(_ pid: pid_t, now: Date) -> Bool {
        guard let until = until[pid] else { return false }
        return now >= until
    }

    func probeTarget(among pids: [pid_t], now: Date) -> pid_t? {
        pids.filter { isDue($0, now: now) }.min { a, b in
            let probedA = lastProbe[a] ?? .distantPast
            let probedB = lastProbe[b] ?? .distantPast
            if probedA != probedB { return probedA < probedB }
            return (until[a] ?? now, a) < (until[b] ?? now, b)
        }
    }

    func probeTargets(among pids: [pid_t], now: Date) -> Set<pid_t> {
        let withNew = pids.filter {
            newWindowAsk[$0] != nil || (isDue($0, now: now) && !(newWindows[$0]?.isEmpty ?? true))
        }.sorted { a, b in
            let sinceA = newWindowAsk[a] ?? until[a] ?? now
            let sinceB = newWindowAsk[b] ?? until[b] ?? now
            return (sinceA, a) < (sinceB, b)
        }
        if !withNew.isEmpty { return Set(withNew.prefix(Self.maxNewWindowProbes)) }
        return probeTarget(among: pids, now: now).map { [$0] } ?? []
    }

    mutating func noteUnknownWindows(_ ids: [CGWindowID], of pid: pid_t, now: Date) -> [CGWindowID] {
        guard until[pid] != nil else { return [] }
        let fresh = Set(ids).subtracting(newWindows[pid] ?? [])
        guard !fresh.isEmpty else { return [] }
        newWindows[pid, default: []].formUnion(fresh)
        if newWindowAsk[pid] == nil { newWindowAsk[pid] = now }
        return fresh.sorted()
    }

    mutating func noteProbe(_ pid: pid_t, now: Date) {
        lastProbe[pid] = now
        if newWindowAsk.removeValue(forKey: pid) != nil, let until = until[pid], until > now {
            earlyAsk[pid] = until
        }
    }

    func secondsUntilNextProbe(now: Date) -> TimeInterval? {
        guard !until.isEmpty else { return nil }
        let ahead = until.values.filter { $0 > now }.map { $0.timeIntervalSince(now) }.min()
        let due = until.values.contains { $0 <= now } ? Self.dueRetry : nil
        let owed = newWindowAsk.isEmpty ? nil : Self.newWindowRetry
        return [ahead, due, owed].compactMap { $0 }.min().map { max(0.05, $0) }
    }

    @discardableResult
    mutating func noteFailure(_ pid: pid_t, now: Date) -> TimeInterval {
        if let cut = earlyAsk.removeValue(forKey: pid), cut > now {
            until[pid] = cut
            return cut.timeIntervalSince(now)
        }
        let next = min((interval[pid] ?? initial / 2) * 2, cap)
        interval[pid] = next
        until[pid] = now.addingTimeInterval(next)
        return next
    }

    mutating func noteListReadFailure(_ pid: pid_t, error: AXError, now: Date) -> TimeInterval? {
        guard AXFault.classify(error, .read) == .busy else {
            earlyAsk.removeValue(forKey: pid)
            return nil
        }
        return noteFailure(pid, now: now)
    }

    mutating func noteSuccess(_ pid: pid_t) {
        until.removeValue(forKey: pid)
        interval.removeValue(forKey: pid)
        lastProbe.removeValue(forKey: pid)
        newWindowAsk.removeValue(forKey: pid)
        newWindows.removeValue(forKey: pid)
        earlyAsk.removeValue(forKey: pid)
    }

    mutating func retain(_ running: Set<pid_t>) {
        until = until.filter { running.contains($0.key) }
        interval = interval.filter { running.contains($0.key) }
        lastProbe = lastProbe.filter { running.contains($0.key) }
        newWindowAsk = newWindowAsk.filter { running.contains($0.key) }
        newWindows = newWindows.filter { running.contains($0.key) }
        earlyAsk = earlyAsk.filter { running.contains($0.key) }
    }
}

struct WalkPacing {
    static let budget: TimeInterval = 0.5
    static let slowApp: TimeInterval = 0.1
    static let skippedRetry: TimeInterval = 1.0

    private(set) var cost: [pid_t: TimeInterval] = [:]
    private(set) var skippedLastWalk: [pid_t] = []

    func order(_ pids: [pid_t]) -> [pid_t] {
        let present = Set(pids)
        let first = skippedLastWalk.filter { present.contains($0) }
        let firstSet = Set(first)
        return first + pids.filter { !firstSet.contains($0) }
    }

    func shouldSkip(_ pid: pid_t, elapsed: TimeInterval) -> Bool {
        guard elapsed >= Self.budget else { return false }
        guard let cost = cost[pid] else { return true }
        return cost >= Self.slowApp
    }

    mutating func noteCost(_ pid: pid_t, _ seconds: TimeInterval) {
        cost[pid] = seconds
    }

    mutating func finishWalk(skipped: [pid_t], running: Set<pid_t>) {
        skippedLastWalk = skipped
        cost = cost.filter { running.contains($0.key) }
    }

    var secondsUntilRetry: TimeInterval? {
        skippedLastWalk.isEmpty ? nil : Self.skippedRetry
    }
}

enum AXWindowMatcher {
    static let maxFallbackDistance: CGFloat = 64

    struct Element: Equatable {
        let frame: CGRect
        let spiID: CGWindowID?
    }

    struct Candidate: Equatable {
        let windowID: CGWindowID
        let bounds: CGRect
    }

    enum Unbound: Equatable {
        case offScreen(CGWindowID)
        case taken(CGWindowID)
        case noCandidate
        case tooFar(nearest: CGWindowID, distance: CGFloat)
    }

    struct Bound: Equatable {
        let index: Int
        let windowID: CGWindowID
        let fallbackDistance: CGFloat?
    }

    struct Result: Equatable {
        var bound: [Bound] = []
        var unbound: [(index: Int, reason: Unbound)] = []

        static func == (a: Result, b: Result) -> Bool {
            a.bound == b.bound && a.unbound.map(\.index) == b.unbound.map(\.index)
                && a.unbound.map(\.reason) == b.unbound.map(\.reason)
        }
    }

    static func distance(_ frame: CGRect, _ bounds: CGRect) -> CGFloat {
        abs(frame.origin.x - bounds.origin.x) + abs(frame.origin.y - bounds.origin.y)
            + abs(frame.width - bounds.width) + abs(frame.height - bounds.height)
    }

    static func match(_ elements: [Element], candidates: [Candidate], used: Set<CGWindowID>,
                      isRealWindow: (CGWindowID) -> Bool) -> Result {
        var result = Result()
        var used = used
        let onScreen = Set(candidates.map(\.windowID))
        var fallback: [Int] = []
        for (index, element) in elements.enumerated() {
            guard let id = element.spiID else {
                fallback.append(index)
                continue
            }
            if onScreen.contains(id) {
                if used.insert(id).inserted {
                    result.bound.append(Bound(index: index, windowID: id, fallbackDistance: nil))
                } else {
                    result.unbound.append((index, .taken(id)))
                }
            } else if isRealWindow(id) {
                result.unbound.append((index, .offScreen(id)))
            } else {
                fallback.append(index)
            }
        }

        var pairs: [(index: Int, windowID: CGWindowID, distance: CGFloat)] = []
        for index in fallback {
            for candidate in candidates where !used.contains(candidate.windowID) {
                pairs.append((index, candidate.windowID, distance(elements[index].frame, candidate.bounds)))
            }
        }
        pairs.sort { ($0.distance, $0.index, $0.windowID) < ($1.distance, $1.index, $1.windowID) }
        var placed: Set<Int> = []
        for pair in pairs {
            guard pair.distance <= maxFallbackDistance,
                  !placed.contains(pair.index), !used.contains(pair.windowID) else { continue }
            placed.insert(pair.index)
            used.insert(pair.windowID)
            result.bound.append(Bound(index: pair.index, windowID: pair.windowID, fallbackDistance: pair.distance))
        }
        for index in fallback where !placed.contains(index) {
            if let near = pairs.first(where: { $0.index == index && !used.contains($0.windowID) }) {
                result.unbound.append((index, .tooFar(nearest: near.windowID, distance: near.distance)))
            } else {
                result.unbound.append((index, .noCandidate))
            }
        }
        result.bound.sort { $0.index < $1.index }
        result.unbound.sort { $0.index < $1.index }
        return result
    }
}
