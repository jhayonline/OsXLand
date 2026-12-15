import Cocoa

class FocusBrackets {
    private(set) var trackedWindowID: CGWindowID?
    private(set) var isVisible = false

    private var panel: NSPanel?
    private var hostView: NSView?
    private var cornerLayers: [CAShapeLayer] = []
    private var outlineLayers: [CAShapeLayer] = []
    private var trackedFrame: CGRect?
    private var glideTarget: CGRect?
    private(set) var style: FocusBracketStyle = .rounded
    private(set) var markRadius: CGFloat = UserConfigDefaults.focusBracketRadius
    private(set) var markThickness: CGFloat = UserConfigDefaults.focusBracketThickness
    private(set) var markLength: CGFloat = UserConfigDefaults.focusBracketLength

    var accentCGColor: CGColor = UserConfigDefaults.focusBracketColor.cgColor

    var primaryScreenHeight: CGFloat = 0

    var windowLayers: ([CGWindowID]) -> [CGWindowID: Int] = WindowStacking.layers(of:)

    var currentPanelLevel: NSWindow.Level? { panel?.level }

    private enum Tuning {
        static let inset: CGFloat = CornerMarkGeometry.focusMarkInset
        static let initialOffset: CGFloat = 6
        static let scaleInDurationSec: TimeInterval = 0.10
        static let fadeOutDurationSec: TimeInterval = 0.12
    }

    deinit {
        panel?.orderOut(nil)
    }

    var frame: CGRect? { isVisible ? trackedFrame : nil }

    func show(around rect: CGRect, windowID: CGWindowID, glide: TimeInterval? = nil) {
        mainThreadOnly()
        guard style != .off else { hide(); return }
        if isGliding(to: rect, windowID: windowID) { return }
        cancelGlide()

        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            p = makePanel(frame: panelRect(for: rect))
            panel = p
        }
        let level = ChromeLevel.forWindow(layer: windowLayers([windowID])[windowID])
        if p.level != level { p.level = level }

        let isFirstAppear = !isVisible
        let isWindowSwitch = trackedWindowID != nil && trackedWindowID != windowID
        let glideFrom = glide != nil && !isFirstAppear && isWindowSwitch ? trackedFrame : nil

        trackedWindowID = windowID
        if let glideFrom, let glide, self.glide(from: glideFrom, to: rect, duration: glide) {
            applyStrokeColors()
            return
        }
        trackedFrame = rect
        p.setFrame(panelRect(for: rect), display: false)
        layoutHostView(in: p)
        stampCornerPaths()

        applyStrokeColors()

        p.alphaValue = 1.0
        p.orderFront(nil)
        isVisible = true
        if isFirstAppear || isWindowSwitch {
            animateScaleIn()
        }
    }

    private func applyStrokeColors() {
        let outline = Self.contrastOutlineColor(for: accentCGColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in cornerLayers { layer.strokeColor = accentCGColor }
        for layer in outlineLayers { layer.strokeColor = outline }
        CATransaction.commit()
    }

    func recolor(_ color: CGColor) {
        mainThreadOnly()
        guard color != accentCGColor else { return }
        accentCGColor = color
        applyStrokeColors()
    }

    func updatePosition(_ rect: CGRect) {
        mainThreadOnly()
        guard let p = panel, isVisible else { return }
        if isGliding(to: rect, windowID: trackedWindowID) { return }
        cancelGlide()
        p.setFrame(panelRect(for: rect), display: false)
        layoutHostView(in: p)
        stampCornerPaths()
        trackedFrame = rect
    }

    func refreshCornerRadius() {
        mainThreadOnly()
        guard isVisible else { return }
        stampCornerPaths()
    }

    func applyAppearance(
        style: FocusBracketStyle,
        color: CGColor,
        radius: CGFloat,
        thickness: CGFloat,
        length: CGFloat = UserConfigDefaults.focusBracketLength
    ) {
        mainThreadOnly()
        self.style = style
        accentCGColor = color
        markRadius = max(0, min(32, radius))
        markThickness = max(1, min(6, thickness))
        markLength = max(4, min(40, length))
        guard style != .off else { hide(); return }
        guard isVisible else { return }
        stampCornerPaths()
        let outline = Self.contrastOutlineColor(for: color)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in cornerLayers { layer.strokeColor = color }
        for layer in outlineLayers { layer.strokeColor = outline }
        CATransaction.commit()
    }

    func currentAppearance() -> (style: FocusBracketStyle, color: CGColor?, radius: CGFloat, thickness: CGFloat, length: CGFloat) {
        (style, cornerLayers.first?.strokeColor, markRadius, markThickness, markLength)
    }

    func currentPathCount() -> Int {
        cornerLayers.compactMap(\.path).count
    }

    func currentStrokeWidths() -> (mark: CGFloat?, outline: CGFloat?) {
        (cornerLayers.first?.lineWidth, outlineLayers.first?.lineWidth)
    }

    func currentPathBounds() -> CGRect? {
        cornerLayers.first?.path?.boundingBox
    }

    func hide(fade: Bool = true) {
        mainThreadOnly()
        guard isVisible, let p = panel else { return }
        isVisible = false
        trackedWindowID = nil
        trackedFrame = nil
        glideTarget = nil
        guard fade else {
            p.orderOut(nil)
            return
        }

        let captured = p
        let duration = Tuning.fadeOutDurationSec

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            captured.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard self?.isVisible == false else { return }
            captured.orderOut(nil)
            captured.alphaValue = 1.0
        })
    }

    private func stampCornerPaths(in target: CGRect? = nil) {
        guard let host = hostView, trackedWindowID != nil else { return }
        let bounds = host.bounds
        let paths = CornerMarkGeometry.paths(
            in: target ?? bounds, inset: Tuning.inset,
            radius: markRadius, legLength: markLength)

        ensureCornerLayers(host: host)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<4 {
            outlineLayers[i].frame = bounds
            outlineLayers[i].path = paths[i]
            outlineLayers[i].lineWidth = CornerMarkGeometry.outlineWidth(markThickness)
            cornerLayers[i].frame = bounds
            cornerLayers[i].path = paths[i]
            cornerLayers[i].lineWidth = markThickness
        }
        CATransaction.commit()
    }

    private func ensureCornerLayers(host: NSView) {
        guard cornerLayers.isEmpty, let hostLayer = host.layer else { return }
        let outlineColor = Self.contrastOutlineColor(for: accentCGColor)
        for _ in 0..<4 {
            let outline = CAShapeLayer()
            outline.fillColor = nil
            outline.strokeColor = outlineColor
            outline.lineWidth = CornerMarkGeometry.outlineWidth(markThickness)
            outline.lineCap = .round
            outline.lineJoin = .round
            hostLayer.addSublayer(outline)
            outlineLayers.append(outline)

            let layer = CAShapeLayer()
            layer.fillColor = nil
            layer.strokeColor = accentCGColor
            layer.lineWidth = markThickness
            layer.lineCap = .round
            layer.lineJoin = .round
            hostLayer.addSublayer(layer)
            cornerLayers.append(layer)
        }
    }

    static func contrastOutlineColor(for accent: CGColor) -> CGColor {
        guard let ns = NSColor(cgColor: accent)?
                .usingColorSpace(.deviceRGB) else {
            return NSColor.black.cgColor
        }
        let lum = 0.299 * ns.redComponent
                + 0.587 * ns.greenComponent
                + 0.114 * ns.blueComponent
        return (lum < 0.5 ? NSColor.white : NSColor.black).cgColor
    }

    @discardableResult
    func glide(from old: CGRect, to new: CGRect, duration: TimeInterval) -> Bool {
        mainThreadOnly()
        guard let p = panel, isVisible, cornerLayers.count == 4 else { return false }
        let union = old.union(new)
        p.setFrame(panelRect(for: union), display: false)
        layoutHostView(in: p)
        let target = CGRect(x: new.minX - union.minX, y: union.maxY - new.maxY,
                            width: new.width, height: new.height)
        stampCornerPaths(in: target)
        trackedFrame = new
        glideTarget = new

        let top = -(old.minY - new.minY), bottom = -(old.maxY - new.maxY)
        let left = old.minX - new.minX, right = old.maxX - new.maxX
        let offsets = [CGSize(width: left, height: top), CGSize(width: right, height: top),
                       CGSize(width: left, height: bottom), CGSize(width: right, height: bottom)]

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finishGlide(at: new) }
        for i in 0..<4 {
            for layer in [outlineLayers[i], cornerLayers[i]] {
                layer.removeAnimation(forKey: "scaleIn")
                layer.removeAnimation(forKey: "fadeIn")
                let move = CABasicAnimation(keyPath: "transform")
                move.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(offsets[i].width, offsets[i].height, 0))
                move.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                move.duration = duration
                move.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                layer.transform = CATransform3DIdentity
                layer.opacity = 1
                layer.add(move, forKey: "glide")
            }
        }
        CATransaction.commit()
        return true
    }

    @discardableResult
    func arrive(at new: CGRect) -> Bool {
        mainThreadOnly()
        guard panel != nil, isVisible, cornerLayers.count == 4 else { return false }
        updatePosition(new)
        glideTarget = new
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finishGlide(at: new) }
        animateScaleIn()
        CATransaction.commit()
        return true
    }

    private func isGliding(to rect: CGRect, windowID: CGWindowID?) -> Bool {
        guard let glideTarget, isVisible, windowID == trackedWindowID else { return false }
        return TeleportPlanner.travel(glideTarget, rect) < TeleportPlanner.minimumTravel
    }

    private func cancelGlide() {
        guard glideTarget != nil else { return }
        glideTarget = nil
        for layer in outlineLayers + cornerLayers { layer.removeAnimation(forKey: "glide") }
    }

    private func finishGlide(at rect: CGRect) {
        guard let glideTarget, glideTarget.equalTo(rect), isVisible, let p = panel else { return }
        self.glideTarget = nil
        p.setFrame(panelRect(for: rect), display: false)
        layoutHostView(in: p)
        stampCornerPaths()
    }

    private func animateScaleIn() {
        guard cornerLayers.count == 4 else { return }
        let off = Tuning.initialOffset
        let offsets: [CGSize] = [
            CGSize(width: -off, height: off),
            CGSize(width: off, height: off),
            CGSize(width: -off, height: -off),
            CGSize(width: off, height: -off),
        ]
        for i in 0..<4 {
            for layer in [outlineLayers[i], cornerLayers[i]] {
                let dx = offsets[i].width
                let dy = offsets[i].height
                let from = CATransform3DMakeTranslation(dx, dy, 0)
                let to = CATransform3DIdentity

                let trans = CABasicAnimation(keyPath: "transform")
                trans.fromValue = NSValue(caTransform3D: from)
                trans.toValue = NSValue(caTransform3D: to)
                trans.duration = Tuning.scaleInDurationSec
                trans.timingFunction = CAMediaTimingFunction(name: .easeOut)
                trans.fillMode = .both
                trans.isRemovedOnCompletion = true

                let opacity = CABasicAnimation(keyPath: "opacity")
                opacity.fromValue = 0
                opacity.toValue = 1
                opacity.duration = Tuning.scaleInDurationSec
                opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)
                opacity.fillMode = .both
                opacity.isRemovedOnCompletion = true

                layer.transform = to
                layer.opacity = 1
                layer.add(trans, forKey: "scaleIn")
                layer.add(opacity, forKey: "fadeIn")
            }
        }
    }

    private func makePanel(frame: NSRect) -> NSPanel {
        let p = ClickThroughPanel(contentRect: frame,
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = ChromeLevel.normal
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary]
        p.animationBehavior = .none

        let host = NSView()
        let hosted = CALayer()
        hosted.masksToBounds = false
        host.layer = hosted
        host.wantsLayer = true
        p.contentView?.addSubview(host)
        hostView = host
        layoutHostView(in: p)
        return p
    }

    private func layoutHostView(in panel: NSPanel) {
        guard let host = hostView, let content = panel.contentView else { return }
        host.frame = content.bounds
    }

    private func panelRect(for cgRect: CGRect) -> NSRect {
        let primaryH = primaryScreenHeight
        let nsY = primaryH - cgRect.origin.y - cgRect.height
        return NSRect(x: cgRect.origin.x, y: nsY,
                      width: cgRect.width, height: cgRect.height)
    }
}

enum CornerMarkGeometry {
    static let focusMarkInset: CGFloat = 14

    static func outlineWidth(_ thickness: CGFloat) -> CGFloat { thickness + 2 }

    static let smallestMarkedSide: CGFloat =
        2 * (focusMarkInset + UserConfigDefaults.focusBracketRadius + UserConfigDefaults.focusBracketLength)
        + outlineWidth(UserConfigDefaults.focusBracketThickness)

    static func paths(in frame: CGRect, inset: CGFloat, radius r: CGFloat,
                      legLength leg: CGFloat) -> [CGPath] {
        let x0 = frame.minX, y0 = frame.minY
        let W = frame.maxX
        let H = frame.maxY

        let centers = [
            CGPoint(x: x0 + inset + r, y: H - inset - r),
            CGPoint(x: W - inset - r, y: H - inset - r),
            CGPoint(x: x0 + inset + r, y: y0 + inset + r),
            CGPoint(x: W - inset - r, y: y0 + inset + r),
        ]
        let arcs: [(CGFloat, CGFloat)] = [
            (.pi / 2, .pi),
            (0, .pi / 2),
            (.pi, 3 * .pi / 2),
            (3 * .pi / 2, 2 * .pi),
        ]
        return (0..<4).map {
            cornerPath(center: centers[$0], arcRadius: r,
                       startAngle: arcs[$0].0, endAngle: arcs[$0].1, legLength: leg)
        }
    }

    private static func cornerPath(center: CGPoint,
                                   arcRadius: CGFloat,
                                   startAngle: CGFloat,
                                   endAngle: CGFloat,
                                   legLength: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let start = CGPoint(x: center.x + arcRadius * cos(startAngle),
                            y: center.y + arcRadius * sin(startAngle))
        let end = CGPoint(x: center.x + arcRadius * cos(endAngle),
                          y: center.y + arcRadius * sin(endAngle))
        let startTangent = CGPoint(x: sin(startAngle), y: -cos(startAngle))
        let endTangent = CGPoint(x: -sin(endAngle), y: cos(endAngle))

        let leg1 = CGPoint(x: start.x + startTangent.x * legLength,
                           y: start.y + startTangent.y * legLength)
        let leg2 = CGPoint(x: end.x + endTangent.x * legLength,
                           y: end.y + endTangent.y * legLength)

        path.move(to: leg1)
        path.addLine(to: start)
        if arcRadius > 0 {
            path.addArc(center: center, radius: arcRadius,
                        startAngle: startAngle, endAngle: endAngle,
                        clockwise: false)
        }
        path.addLine(to: leg2)
        return path
    }
}

enum FocusMarkColor {
    static func resolve(focusedIsFloating: Bool, markColor: CGColor,
                        floatingColor: CGColor) -> CGColor {
        focusedIsFloating ? floatingColor : markColor
    }
}
