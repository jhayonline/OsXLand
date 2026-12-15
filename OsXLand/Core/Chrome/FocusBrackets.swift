import Cocoa

class FocusBrackets {
    private(set) var trackedWindowID: CGWindowID?
    private(set) var isVisible = false

    fileprivate var panel: NSPanel?
    fileprivate var hostView: NSView?
    private var cornerLayers: [CAShapeLayer] = []
    private var outlineLayers: [CAShapeLayer] = []
    fileprivate var lens: LensLayers?
    fileprivate var trackedFrame: CGRect?
    fileprivate var glideTarget: CGRect?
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
        if let lens { colorLens(lens) }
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
        if let lens { colorLens(lens) }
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

    func currentPanelFrame() -> NSRect? { panel?.frame }

    func currentLens() -> (inner: CGRect, outer: CGRect, innerColor: CGColor?, outerColor: CGColor?, shown: Bool)? {
        guard let lens, let inner = lens.inner.path, let outer = lens.outer.path else { return nil }
        return (inner.boundingBox, outer.boundingBox, lens.inner.strokeColor, lens.outer.strokeColor,
                !lens.root.isHidden && cornerLayers.allSatisfy(\.isHidden))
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
        if style == .lens, let lens {
            animateLensLeave(lens, panel: captured)
            return
        }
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
        if style == .lens {
            for layer in cornerLayers + outlineLayers { layer.isHidden = true }
            stampLens(window: target ?? bounds.insetBy(dx: LensTuning.margin, dy: LensTuning.margin), host: host)
            return
        }
        lens?.root.isHidden = true
        for layer in cornerLayers + outlineLayers { layer.isHidden = false }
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
        if style == .lens { return glideLens(from: old, to: new, duration: duration) }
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
        guard panel != nil, isVisible, style == .lens ? lens != nil : cornerLayers.count == 4 else { return false }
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
        lens?.all.forEach { $0.removeAnimation(forKey: "glide") }
    }

    fileprivate func finishGlide(at rect: CGRect) {
        guard let glideTarget, glideTarget.equalTo(rect), isVisible, let p = panel else { return }
        self.glideTarget = nil
        p.setFrame(panelRect(for: rect), display: false)
        layoutHostView(in: p)
        stampCornerPaths()
    }

    private func animateScaleIn() {
        if style == .lens {
            if let lens { animateLensAppear(lens) }
            return
        }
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

    fileprivate func layoutHostView(in panel: NSPanel) {
        guard let host = hostView, let content = panel.contentView else { return }
        host.frame = content.bounds
    }

    fileprivate func panelRect(for cgRect: CGRect) -> NSRect {
        let primaryH = primaryScreenHeight
        let nsY = primaryH - cgRect.origin.y - cgRect.height
        let rect = NSRect(x: cgRect.origin.x, y: nsY,
                          width: cgRect.width, height: cgRect.height)
        return style == .lens ? rect.insetBy(dx: -LensTuning.margin, dy: -LensTuning.margin) : rect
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

struct LensLayers {
    let root: CALayer
    let halo: CALayer
    let haloNear: CALayer
    let haloFar: CALayer
    let haloMask: CAShapeLayer
    let outer: CAShapeLayer
    let inner: CAShapeLayer
    let spark: CAShapeLayer

    var all: [CALayer] { [halo, haloNear, haloFar, haloMask, outer, inner, spark] }
}

enum LensTuning {
    static let margin: CGFloat = 72
    static let innerOutset: CGFloat = 1
    static let innerWidth: CGFloat = 2
    static let outerOutset: CGFloat = 4
    static let outerWidth: CGFloat = 1
    static let outerAlpha: CGFloat = 0.9
    static let appearSpread: CGFloat = 12
    static let leaveInset: CGFloat = 3
    static let appearDuration: TimeInterval = 0.35
    static let haloDuration: TimeInterval = 0.3
    static let leaveDuration: TimeInterval = 0.28
    static let sparkDuration: TimeInterval = 0.7
    static let sparkLength: CGFloat = 0.1
    static let sparkWidth: CGFloat = 3
    static let haloNearRadius: CGFloat = 22
    static let haloNearOpacity: Float = 0.5
    static let haloFarRadius: CGFloat = 56
    static let haloFarOpacity: Float = 0.26
    static let haloStartScale: CGFloat = 1.035

    static let pull = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    static let glide = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)

    static func ring(_ window: CGRect, outset: CGFloat, radius: CGFloat) -> CGPath {
        let rect = window.insetBy(dx: -outset, dy: -outset)
        guard rect.width > 0, rect.height > 0 else { return CGPath(rect: .zero, transform: nil) }
        let r = max(0, min(radius + outset, rect.width / 2, rect.height / 2))
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    static func outside(_ window: CGRect, radius: CGFloat, in bounds: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addPath(ring(window, outset: 0, radius: radius))
        return path
    }
}

extension FocusBrackets {
    private var lensRadius: CGFloat {
        trackedWindowID.map { WindowCornerRadius.resolve(for: $0) } ?? WindowCornerRadius.global
    }

    fileprivate func stampLens(window: CGRect, host: NSView) {
        guard let hostLayer = host.layer else { return }
        let lens = self.lens ?? makeLens(in: hostLayer)
        let bounds = host.bounds
        let r = lensRadius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lens.root.isHidden = false
        lens.all.forEach { $0.removeAnimation(forKey: "leave") }
        for layer in [lens.root, lens.halo, lens.haloNear, lens.haloFar, lens.haloMask, lens.outer, lens.inner, lens.spark] {
            layer.frame = bounds
        }
        let body = LensTuning.ring(window, outset: 0, radius: r)
        lens.haloNear.shadowPath = body
        lens.haloFar.shadowPath = body
        lens.haloMask.path = LensTuning.outside(window, radius: r, in: bounds)
        lens.inner.path = LensTuning.ring(window, outset: LensTuning.innerOutset, radius: r)
        lens.outer.path = LensTuning.ring(window, outset: LensTuning.outerOutset, radius: r)
        lens.spark.path = lens.inner.path
        colorLens(lens)
        CATransaction.commit()
    }

    private func makeLens(in hostLayer: CALayer) -> LensLayers {
        let root = CALayer()
        let halo = CALayer()
        let haloNear = CALayer()
        let haloFar = CALayer()
        for (layer, radius, opacity) in [(haloNear, LensTuning.haloNearRadius, LensTuning.haloNearOpacity),
                                         (haloFar, LensTuning.haloFarRadius, LensTuning.haloFarOpacity)] {
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowRadius = radius
            layer.shadowOpacity = opacity
            layer.shadowOffset = .zero
            halo.addSublayer(layer)
        }
        let haloMask = CAShapeLayer()
        haloMask.fillRule = .evenOdd
        haloMask.fillColor = NSColor.black.cgColor
        halo.mask = haloMask
        root.addSublayer(halo)

        func line(_ width: CGFloat) -> CAShapeLayer {
            let layer = CAShapeLayer()
            layer.fillColor = nil
            layer.lineWidth = width
            layer.lineJoin = .round
            root.addSublayer(layer)
            return layer
        }
        let outer = line(LensTuning.outerWidth)
        let inner = line(LensTuning.innerWidth)
        let spark = line(LensTuning.sparkWidth)
        spark.lineCap = .round
        spark.strokeStart = 0
        spark.strokeEnd = 0
        spark.opacity = 0
        spark.shadowOffset = .zero
        spark.shadowRadius = 2.5
        spark.shadowOpacity = 0.9

        hostLayer.addSublayer(root)
        let lens = LensLayers(root: root, halo: halo, haloNear: haloNear, haloFar: haloFar,
                              haloMask: haloMask, outer: outer, inner: inner, spark: spark)
        self.lens = lens
        return lens
    }

    fileprivate func colorLens(_ lens: LensLayers) {
        let contrast = Self.contrastOutlineColor(for: accentCGColor)
        lens.inner.strokeColor = accentCGColor
        lens.outer.strokeColor = contrast.copy(alpha: LensTuning.outerAlpha) ?? contrast
        lens.spark.strokeColor = contrast
        lens.spark.shadowColor = accentCGColor
    }

    fileprivate func animateLensAppear(_ lens: LensLayers) {
        guard let window = lensWindowRect() else { return }
        let r = lensRadius
        let spread = LensTuning.appearSpread
        for (layer, outset) in [(lens.inner, LensTuning.innerOutset), (lens.outer, LensTuning.outerOutset)] {
            let path = CABasicAnimation(keyPath: "path")
            path.fromValue = LensTuning.ring(window, outset: outset + spread, radius: r)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            let group = CAAnimationGroup()
            group.animations = [path, fade]
            group.duration = LensTuning.appearDuration
            group.timingFunction = LensTuning.pull
            layer.opacity = 1
            layer.add(group, forKey: "appear")
        }
        let bloom = CABasicAnimation(keyPath: "transform.scale")
        bloom.fromValue = LensTuning.haloStartScale
        let glow = CABasicAnimation(keyPath: "opacity")
        glow.fromValue = 0
        let halo = CAAnimationGroup()
        halo.animations = [bloom, glow]
        halo.duration = LensTuning.haloDuration
        halo.timingFunction = CAMediaTimingFunction(name: .easeOut)
        lens.root.opacity = 1
        lens.halo.opacity = 1
        lens.halo.add(halo, forKey: "appear")
        runSpark(lens, delay: 0.05)
    }

    private func runSpark(_ lens: LensLayers, delay: TimeInterval) {
        let start = CABasicAnimation(keyPath: "strokeStart")
        start.fromValue = 0
        start.toValue = 1 - LensTuning.sparkLength
        let end = CABasicAnimation(keyPath: "strokeEnd")
        end.fromValue = LensTuning.sparkLength
        end.toValue = 1
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.7, 1]
        let lap = CAAnimationGroup()
        lap.animations = [start, end, fade]
        lap.duration = LensTuning.sparkDuration
        lap.timingFunction = CAMediaTimingFunction(name: .linear)
        lap.beginTime = CACurrentMediaTime() + delay
        lap.fillMode = .backwards
        lens.spark.removeAnimation(forKey: "spark")
        lens.spark.add(lap, forKey: "spark")
    }

    fileprivate func glideLens(from old: CGRect, to new: CGRect, duration: TimeInterval) -> Bool {
        guard let p = panel, isVisible, let host = hostView, let lens else { return false }
        let union = old.union(new)
        p.setFrame(panelRect(for: union), display: false)
        layoutHostView(in: p)
        let m = LensTuning.margin
        func local(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX - union.minX + m, y: union.maxY - r.maxY + m, width: r.width, height: r.height)
        }
        let from = local(old), to = local(new)
        let r = lensRadius
        let bounds = host.bounds
        stampLens(window: to, host: host)
        trackedFrame = new
        glideTarget = new

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finishGlide(at: new) }
        func move(_ layer: CALayer, _ key: String, _ value: CGPath) {
            layer.removeAnimation(forKey: "appear")
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = value
            a.duration = duration
            a.timingFunction = LensTuning.glide
            layer.add(a, forKey: "glide")
        }
        move(lens.inner, "path", LensTuning.ring(from, outset: LensTuning.innerOutset, radius: r))
        move(lens.outer, "path", LensTuning.ring(from, outset: LensTuning.outerOutset, radius: r))
        move(lens.haloNear, "shadowPath", LensTuning.ring(from, outset: 0, radius: r))
        move(lens.haloFar, "shadowPath", LensTuning.ring(from, outset: 0, radius: r))
        move(lens.haloMask, "path", LensTuning.outside(from, radius: r, in: bounds))
        lens.inner.opacity = 1
        lens.outer.opacity = 1
        lens.halo.opacity = 1
        CATransaction.commit()
        runSpark(lens, delay: duration * 0.55)
        return true
    }

    fileprivate func animateLensLeave(_ lens: LensLayers, panel captured: NSPanel) {
        let window = lensWindowRect()
        let r = lensRadius
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard self?.isVisible == false else { return }
            captured.orderOut(nil)
            lens.root.opacity = 1
        }
        for layer in [lens.inner, lens.outer] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            var animations: [CAAnimation] = [fade]
            if let window {
                let path = CABasicAnimation(keyPath: "path")
                path.toValue = LensTuning.ring(window, outset: -LensTuning.leaveInset, radius: r)
                animations.append(path)
            }
            let group = CAAnimationGroup()
            group.animations = animations
            group.duration = LensTuning.leaveDuration
            group.timingFunction = CAMediaTimingFunction(name: .easeIn)
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "leave")
        }
        let dim = CABasicAnimation(keyPath: "opacity")
        dim.fromValue = 1
        dim.toValue = 0
        dim.duration = LensTuning.leaveDuration
        dim.fillMode = .forwards
        dim.isRemovedOnCompletion = false
        lens.halo.add(dim, forKey: "leave")
        lens.spark.removeAnimation(forKey: "spark")
        CATransaction.commit()
    }

    private func lensWindowRect() -> CGRect? {
        guard let host = hostView else { return nil }
        return host.bounds.insetBy(dx: LensTuning.margin, dy: LensTuning.margin)
    }
}
