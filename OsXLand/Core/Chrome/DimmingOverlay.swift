import Cocoa

class DimmingOverlay {
    private final class PanelEntry {
        let panel: NSPanel
        let container: NSView
        var windowLayers: [CGWindowID: CAShapeLayer] = [:]
        var lastTargets: [CGWindowID: Float] = [:]

        init(panel: NSPanel, container: NSView) {
            self.panel = panel
            self.container = container
        }
    }

    private var panels: [CGDirectDisplayID: PanelEntry] = [:]
    private var visible = false

    private var lastFocusedID: CGWindowID = 0
    private var lastTiledRects: [CGWindowID: CGRect] = [:]
    private var lastFloatingRects: [CGWindowID: CGRect] = [:]
    private var lastFloatingOccluders: [CGWindowID: [CGRect]] = [:]
    private var lastScreens: [NSScreen] = []
    private var dragOverride: (id: CGWindowID, rect: CGRect)?
    private var switchIncoming: Set<CGWindowID> = []
    private var switchOutgoing: Set<CGWindowID> = []
    private var hideEpoch: UInt64 = 0

    var intensity: CGFloat = 0.2
    var enabled: Bool = false
    var primaryScreenHeight: CGFloat = 0

    var fillOverride: NSColor?

    var panelLevel: NSWindow.Level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)

    var fadeDurationSec: TimeInterval = 0.22

    deinit {
        for (_, entry) in panels { entry.panel.orderOut(nil) }
    }

    func update(
        focusedID: CGWindowID,
        tiledRects: [CGWindowID: CGRect],
        floatingRects: [CGWindowID: CGRect],
        floatingOccluders: [CGWindowID: [CGRect]] = [:],
        screens: [NSScreen]
    ) {
        mainThreadOnly()
        guard enabled, focusedID != 0 else { hideAll(); return }
        visible = true

        lastFocusedID = focusedID
        lastTiledRects = tiledRects
        lastFloatingRects = floatingRects
        lastFloatingOccluders = floatingOccluders
        lastScreens = screens

        var floatingRects = floatingRects
        if let ov = dragOverride { floatingRects[ov.id] = ov.rect }
        let occluders = liveOccluders(floatingOccluders)

        let fillColor = currentFillColor()

        let currentDisplayIDs = Set(screens.compactMap { $0.displayID })
        let stale = panels.keys.filter { !currentDisplayIDs.contains($0) }
        for id in stale {
            panels[id]?.panel.orderOut(nil)
            panels.removeValue(forKey: id)
        }

        for screen in screens {
            let entry = ensurePanel(for: screen)
            if entry.panel.level != panelLevel {
                entry.panel.isFloatingPanel = (panelLevel != .normal)
                entry.panel.level = panelLevel
            }
            let screenNS = screen.frame
            if entry.panel.frame != screenNS {
                entry.panel.setFrame(screenNS, display: false)
            }

            var onScreen: [(CGWindowID, NSRect)] = []
            for (wid, cgRect) in tiledRects {
                guard let local = localRect(cgRect: cgRect, screenNS: screenNS) else { continue }
                onScreen.append((wid, local))
            }
            let onScreenIDs = Set(onScreen.map { $0.0 })

            let floaters = floaterHoles(floatingRects, occluders: occluders, screenNS: screenNS)

            let focusedLocal: NSRect? = tiledRects[focusedID].flatMap {
                localRect(cgRect: $0, screenNS: screenNS)
            }

            for (wid, local) in onScreen {
                if switchIncoming.contains(wid), !switchIncoming.contains(focusedID),
                   entry.windowLayers[wid] == nil { continue }
                let isFocused = (wid == focusedID)
                let target: Float = isFocused ? 0 : 1

                let path = buildPath(
                    for: wid,
                    local: local,
                    focusedToExclude: isFocused ? nil : focusedLocal,
                    floaters: floaters
                )

                let layer: CAShapeLayer
                let isNew: Bool
                if let existing = entry.windowLayers[wid] {
                    layer = existing
                    isNew = false
                } else {
                    layer = createWindowLayer(in: entry.container)
                    entry.windowLayers[wid] = layer
                    isNew = true
                }

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.fillColor = fillColor
                layer.path = path
                CATransaction.commit()

                if isNew { entry.lastTargets[wid] = 0 }
                let lastTarget = entry.lastTargets[wid] ?? 0
                if lastTarget != target {
                    animateOpacity(layer, to: target)
                    entry.lastTargets[wid] = target
                }
            }

            for (wid, layer) in entry.windowLayers where !onScreenIDs.contains(wid) {
                if switchOutgoing.contains(wid) {
                    removeNow(wid: wid, layer: layer, from: entry)
                } else {
                    fadeOutAndRemove(wid: wid, layer: layer, from: entry)
                }
            }

            if !entry.panel.isVisible {
                entry.panel.alphaValue = 1
                entry.panel.orderFrontRegardless()
            }
        }
    }

    func hideAll() {
        mainThreadOnly()
        guard visible else { return }
        visible = false
        hideEpoch &+= 1
        let epoch = hideEpoch

        for (_, entry) in panels {
            for (wid, layer) in entry.windowLayers {
                let lastTarget = entry.lastTargets[wid] ?? 1
                if lastTarget != 0 {
                    animateOpacity(layer, to: 0)
                    entry.lastTargets[wid] = 0
                }
            }
            let p = entry.panel
            DispatchQueue.main.asyncAfter(deadline: .now() + self.fadeDurationSec + 0.05) { [weak self] in
                guard let self, self.hideEpoch == epoch, !self.visible else { return }
                p.orderOut(nil)
            }
        }
    }

    var visiblePanels: [NSPanel] { panels.values.map(\.panel).filter(\.isVisible) }

    func hideImmediately() {
        mainThreadOnly()
        visible = false
        hideEpoch &+= 1
        for (_, entry) in panels {
            for (wid, layer) in entry.windowLayers {
                setOpacityNow(layer, to: 0)
                entry.lastTargets[wid] = 0
            }
            entry.panel.orderOut(nil)
        }
    }

    func beginInstantSwitch(incoming: Set<CGWindowID>, outgoing: Set<CGWindowID>) {
        mainThreadOnly()
        switchIncoming = incoming
        switchOutgoing = outgoing
    }

    func endInstantSwitch() {
        mainThreadOnly()
        switchIncoming = []
        switchOutgoing = []
    }

    func orderFrontAll() {
        mainThreadOnly()
        for (_, entry) in panels { entry.panel.orderFrontRegardless() }
    }

    func orderBelow(windowNumber: Int) {
        mainThreadOnly()
        for (_, entry) in panels where entry.panel.isVisible {
            entry.panel.order(.below, relativeTo: windowNumber)
        }
    }

    func setIntensity(_ value: CGFloat) {
        mainThreadOnly()
        intensity = max(0, min(1, value))
        let fill = currentFillColor()
        for (_, entry) in panels {
            for (_, layer) in entry.windowLayers {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.fillColor = fill
                CATransaction.commit()
            }
        }
    }

    func setDragOverride(id: CGWindowID, rect: CGRect) {
        mainThreadOnly()
        let prev = dragOverride?.rect
        dragOverride = (id, rect)
        guard visible, enabled, lastFocusedID != 0 else { return }
        restampPaths(dirty: prev == nil ? [rect] : [prev!, rect])
    }

    func clearDragOverride() {
        mainThreadOnly()
        dragOverride = nil
    }

    private func restampPaths(dirty: [CGRect]) {
        let fillColor = currentFillColor()
        var floatingRects = lastFloatingRects
        if let ov = dragOverride { floatingRects[ov.id] = ov.rect }
        let occluders = liveOccluders(lastFloatingOccluders)

        for screen in lastScreens {
            guard let entry = panels[screen.displayID] else { continue }
            let screenNS = screen.frame

            let dirtyLocals = dirty.compactMap { localRect(cgRect: $0, screenNS: screenNS) }
            let floaters = floaterHoles(floatingRects, occluders: occluders, screenNS: screenNS)
            let focusedLocal: NSRect? = lastTiledRects[lastFocusedID].flatMap {
                localRect(cgRect: $0, screenNS: screenNS)
            }

            for (wid, cgRect) in lastTiledRects {
                guard wid != lastFocusedID else { continue }
                guard let layer = entry.windowLayers[wid],
                      let local = localRect(cgRect: cgRect, screenNS: screenNS) else { continue }
                guard dirtyLocals.contains(where: { $0.intersects(local) }) else { continue }

                let path = buildPath(for: wid, local: local, focusedToExclude: focusedLocal, floaters: floaters)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.fillColor = fillColor
                layer.path = path
                CATransaction.commit()
            }
        }
    }

    struct WindowDimState: Equatable {
        let target: Float
        let model: Float
        let present: Float
    }

    func animationKeys(for wid: CGWindowID) -> [String]? {
        panels.values.lazy.compactMap { $0.windowLayers[wid].map { $0.animationKeys() ?? [] } }.first
    }

    func attachedLayerCount() -> Int {
        panels.values.reduce(0) { $0 + ($1.container.layer?.sublayers?.count ?? 0) }
    }

    func currentStates() -> [CGWindowID: WindowDimState] {
        var out: [CGWindowID: WindowDimState] = [:]
        for (_, entry) in panels {
            for (wid, layer) in entry.windowLayers {
                let target = entry.lastTargets[wid] ?? layer.opacity
                let present = layer.presentation()?.opacity ?? layer.opacity
                out[wid] = WindowDimState(target: target, model: layer.opacity, present: present)
            }
        }
        return out
    }

    func currentPanelLevels() -> [CGDirectDisplayID: NSWindow.Level] {
        var out: [CGDirectDisplayID: NSWindow.Level] = [:]
        for (id, entry) in panels { out[id] = entry.panel.level }
        return out
    }

    func currentDragOverride() -> (id: CGWindowID, rect: CGRect)? { dragOverride }

    func currentPathBounds() -> [CGWindowID: CGRect] {
        var out: [CGWindowID: CGRect] = [:]
        for (_, entry) in panels {
            for (wid, layer) in entry.windowLayers {
                if let path = layer.path { out[wid] = path.boundingBoxOfPath }
            }
        }
        return out
    }

    func currentPath(for wid: CGWindowID) -> CGPath? {
        for (_, entry) in panels {
            if let layer = entry.windowLayers[wid], let path = layer.path { return path }
        }
        return nil
    }

    private func currentFillColor() -> CGColor {
        if let ov = fillOverride { return ov.cgColor }
        return NSColor.black.withAlphaComponent(intensity).cgColor
    }

    private func animateOpacity(_ layer: CALayer, to target: Float) {
        layer.removeAnimation(forKey: "fade")
        let from = layer.presentation()?.opacity ?? layer.opacity
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = from
        anim.toValue = target
        anim.duration = self.fadeDurationSec
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.fillMode = .both
        anim.isRemovedOnCompletion = true
        layer.opacity = target
        layer.add(anim, forKey: "fade")
    }

    private func fadeOutAndRemove(wid: CGWindowID, layer: CAShapeLayer, from entry: PanelEntry) {
        entry.windowLayers.removeValue(forKey: wid)
        entry.lastTargets.removeValue(forKey: wid)
        animateOpacity(layer, to: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + self.fadeDurationSec + 0.05) {
            layer.removeFromSuperlayer()
        }
    }

    private func removeNow(wid: CGWindowID, layer: CAShapeLayer, from entry: PanelEntry) {
        entry.windowLayers.removeValue(forKey: wid)
        entry.lastTargets.removeValue(forKey: wid)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.removeFromSuperlayer()
        CATransaction.commit()
    }

    private func setOpacityNow(_ layer: CALayer, to target: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.opacity = target
        CATransaction.commit()
    }

    private func buildPath(
        for wid: CGWindowID,
        local: NSRect,
        focusedToExclude: NSRect?,
        floaters: [FloaterHole]
    ) -> CGPath {
        Self.dimPath(local, radius: WindowCornerRadius.resolve(for: wid),
                     focused: focusedToExclude, floaters: floaters,
                     holeRadius: WindowCornerRadius.global)
    }

    struct FloaterHole: Equatable {
        let rect: NSRect
        var occluders: [NSRect] = []

        func path(radius: CGFloat) -> CGPath? {
            let hiding = occluders.filter { !$0.intersection(rect).isEmpty }
            if hiding.contains(where: { $0.contains(rect) }) { return nil }
            var path = DimmingOverlay.roundedPath(rect, radius: radius)
            for cover in hiding {
                path = path.subtracting(CGPath(rect: cover, transform: nil))
            }
            return path.isEmpty ? nil : path
        }
    }

    static func dimPath(_ local: NSRect, radius: CGFloat, focused: NSRect?,
                        floaters: [FloaterHole], holeRadius: CGFloat) -> CGPath {
        var path = roundedPath(local, radius: radius)
        for floater in floaters where floater.rect.intersects(local) {
            guard let hole = floater.path(radius: holeRadius) else { continue }
            path = path.subtracting(hole)
        }
        if let focused, focused.intersects(local) {
            path = path.subtracting(roundedPath(focused, radius: holeRadius))
        }
        return path
    }

    private func floaterHoles(_ rects: [CGWindowID: CGRect], occluders: [CGWindowID: [CGRect]],
                              screenNS: NSRect) -> [FloaterHole] {
        rects.compactMap { id, rect in
            guard let local = localRect(cgRect: rect, screenNS: screenNS) else { return nil }
            let above = (occluders[id] ?? []).compactMap { localRect(cgRect: $0, screenNS: screenNS) }
            return FloaterHole(rect: local, occluders: above)
        }
    }

    private func liveOccluders(_ occluders: [CGWindowID: [CGRect]]) -> [CGWindowID: [CGRect]] {
        guard let id = dragOverride?.id else { return occluders }
        var live = occluders
        live[id] = nil
        return live
    }

    private static func roundedPath(_ rect: NSRect, radius: CGFloat) -> CGPath {
        let r = min(radius, rect.width / 2, rect.height / 2)
        guard r > 0 else { return CGPath(rect: rect, transform: nil) }
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private func createWindowLayer(in container: NSView) -> CAShapeLayer {
        let layer = CAShapeLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.fillRule = .nonZero
        layer.opacity = 0
        container.layer?.addSublayer(layer)
        CATransaction.commit()
        return layer
    }

    private func ensurePanel(for screen: NSScreen) -> PanelEntry {
        let key = screen.displayID
        if let existing = panels[key] { return existing }

        let p = ClickThroughPanel(contentRect: screen.frame,
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        p.isFloatingPanel = (panelLevel != .normal)
        p.level = panelLevel
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary]
        p.animationBehavior = .none

        let container = NSView(frame: p.contentView!.bounds)
        container.autoresizingMask = [.width, .height]
        let hosted = CALayer()
        container.layer = hosted
        container.wantsLayer = true
        p.contentView?.addSubview(container)

        let entry = PanelEntry(panel: p, container: container)
        panels[key] = entry
        return entry
    }

    private func localRect(cgRect: CGRect, screenNS: NSRect) -> NSRect? {
        let nsRect = CoordinateSpace.nsRect(fromCG: cgRect, primaryHeight: primaryScreenHeight)
        let clipped = nsRect.intersection(screenNS)
        guard !clipped.isEmpty else { return nil }
        return NSRect(x: clipped.origin.x - screenNS.origin.x,
                      y: clipped.origin.y - screenNS.origin.y,
                      width: clipped.width,
                      height: clipped.height)
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
