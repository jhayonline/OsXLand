import Cocoa

enum FloaterMarkStyle: Equatable {
    case outline, none

    static func resolve(showFocusBorder: Bool, bracketStyle: FocusBracketStyle) -> Self {
        showFocusBorder || bracketStyle != .off ? .outline : .none
    }
}

enum FloaterOutlineGeometry {
    static func glowRoom(glowRadius: CGFloat) -> CGFloat {
        (glowRadius * 3).rounded(.up)
    }

    static func panelExpansion(borderWidth: CGFloat, glowRadius: CGFloat) -> CGFloat {
        (borderWidth / 2 + glowRoom(glowRadius: glowRadius)).rounded(.up)
    }

    static func outlineFrame(inPanelBounds bounds: CGRect, borderWidth: CGFloat, glowRadius: CGFloat) -> CGRect {
        let inset = panelExpansion(borderWidth: borderWidth, glowRadius: glowRadius) - borderWidth / 2
        return bounds.insetBy(dx: inset, dy: inset)
    }

    static func ringPath(in bounds: CGRect, cornerRadius: CGFloat, borderWidth: CGFloat) -> CGPath {
        let center = bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
        guard center.width > 0, center.height > 0, borderWidth > 0 else { return CGMutablePath() }
        let r = max(0, min(cornerRadius - borderWidth / 2, center.width / 2, center.height / 2))
        let line = CGPath(roundedRect: center, cornerWidth: r, cornerHeight: r, transform: nil)
        return line.copy(strokingWithWidth: borderWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
    }
}

enum ChromeLevel {
    static let normal = NSWindow.Level.floating

    static func forWindow(layer: Int?) -> NSWindow.Level {
        guard let layer, layer > normal.rawValue,
              WindowAdmissionFilter.walkedLayers.contains(layer) else { return normal }
        return NSWindow.Level(rawValue: layer + 1)
    }
}

struct FocusBorderFeedbackLifecycle {
    private(set) var isActive = false

    var permitsPersistentShow: Bool { !isActive }

    func persistentTrackedID(_ renderedWindowID: CGWindowID?) -> CGWindowID? {
        isActive ? nil : renderedWindowID
    }

    mutating func begin() { isActive = true }

    mutating func finish() -> Bool {
        guard isActive else { return false }
        isActive = false
        return true
    }

    mutating func cancel() { isActive = false }
}

class FocusBorder {
    private var renderedWindowID: CGWindowID?
    var trackedWindowID: CGWindowID? {
        errorFeedback.persistentTrackedID(renderedWindowID)
    }

    var isEnabled = true {
        didSet {
            guard !isEnabled else { return }
            disableImmediately()
        }
    }

    var flashesOnFocus = true {
        didSet {
            guard flashesOnFocus != oldValue, state == .active, !errorFeedback.isActive else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glowView?.layer?.backgroundColor = Self.activeFill(for: accentCGColor, flashesOnFocus: flashesOnFocus)
            CATransaction.commit()
        }
    }

    static func activeFill(for color: CGColor, flashesOnFocus: Bool) -> CGColor {
        flashesOnFocus ? color.copy(alpha: Tuning.activeFillAlpha) ?? CGColor.clear : CGColor.clear
    }

    private var panel: NSPanel?
    private var glowView: NSView?
    private var floatingPanels: [CGWindowID: BorderPanel] = [:]
    private var settleWork: DispatchWorkItem?
    private var shakeTimer: DispatchSourceTimer?
    private var shakeBaseX: CGFloat = 0
    private var state: State = .hidden
    private var messageBanner: NSView?
    private var infoPanels: [NSPanel] = []
    private let observedPanels = NSHashTable<NSPanel>.weakObjects()
    private var renderGeneration = 0
    private var restoreShakenWindow: (() -> Void)?
    var onShakeRestore: () -> Void = {}
    var onErrorFeedbackFinished: () -> Void = {}
    var onErrorFeedbackFinishedToken: (Int) -> Void = { _ in }
    private var errorFeedback = FocusBorderFeedbackLifecycle()
    private var errorFeedbackWindowID: CGWindowID?
    var isErrorFeedbackActive: Bool { errorFeedback.isActive }

    var visibleOwnedPanelCount: Int { observedPanels.allObjects.filter(\.isVisible).count }
    static func errorFeedbackCanRender(isEnabled _: Bool) -> Bool { true }

    private var trackedWindowFrame: CGRect?
    var frame: CGRect? { state == .hidden ? nil : trackedWindowFrame }
    private var glideTarget: CGRect?
    private var glideOccluders: [CGRect] = []
    private var floaterFrames: [CGWindowID: CGRect] = [:]
    private var floaterDrag: (id: CGWindowID, frame: CGRect)?
    private var switchOutgoing: Set<CGWindowID> = []

    private enum State { case active, settled, hidden }
    private struct BorderPanel {
        let panel: NSPanel
        let glowView: NSView
        let outline: CALayer
    }

    private(set) var floaterMarks: FloaterMarkStyle = .outline

    private enum Tuning {
        static let settleDelaySec: TimeInterval = 0.5
        static let settleAnimationDurationSec: TimeInterval = 0.3
        static let showAnimationDurationSec: TimeInterval = 0.22
        static let shakeStepDurationSec: TimeInterval = 0.04
        static let shakeOffsets: [CGFloat] = [10, -10, 7, -7, 3, -3, 0]
        static let errorMessageHoldSec: TimeInterval = 1.15
        static let activeBorderWidth: CGFloat = 2
        static let settledBorderWidth: CGFloat = 1.5
        static let floatingBorderWidth: CGFloat = 1.5
        static let floatingGlowRadius: CGFloat = 3
        static let floatingGlowOpacity: Float = 0.45
        static let errorBorderWidth: CGFloat = 2.5
        static let activeFillAlpha: CGFloat = 0.08
        static let errorFillAlpha: CGFloat = 0.12
    }

    static let settledBorderWidth = Tuning.settledBorderWidth

    static let floaterPanelExpansion = FloaterOutlineGeometry.panelExpansion(
        borderWidth: Tuning.floatingBorderWidth, glowRadius: Tuning.floatingGlowRadius)

    private var focusedCornerRadiusExpansion = Tuning.activeBorderWidth / 2

    var accentCGColor: CGColor = NSColor.controlAccentColor.cgColor

    var fadeDurationSec: TimeInterval = Tuning.showAnimationDurationSec

    var windowLayers: ([CGWindowID]) -> [CGWindowID: Int] = WindowStacking.layers(of:)

    private func markLevel(for windowID: CGWindowID) -> NSWindow.Level {
        ChromeLevel.forWindow(layer: windowLayers([windowID])[windowID])
    }

    func refreshAppearance(focusColor: CGColor, floatingColor: CGColor) {
        mainThreadOnly()
        guard !errorFeedback.isActive else { return }
        let focusedColor = renderedWindowID.map { floaterFrames[$0] != nil } == true
            ? floatingColor : focusColor
        accentCGColor = focusedColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = glowView?.layer {
            layer.borderColor = focusedColor
            layer.backgroundColor = state == .active
                ? Self.activeFill(for: focusedColor, flashesOnFocus: flashesOnFocus)
                : CGColor.clear
        }
        for (_, border) in floatingPanels {
            border.outline.borderColor = floatingColor
            border.outline.shadowColor = floatingColor
        }
        CATransaction.commit()
    }

    deinit {
        settleWork?.cancel()
        cancelActiveShake()
        panel?.orderOut(nil)
        for (_, border) in floatingPanels { border.panel.orderOut(nil) }
    }

    func show(around rect: CGRect, windowID: CGWindowID, glide: TimeInterval? = nil) {
        mainThreadOnly()
        guard isEnabled else { return }
        guard errorFeedback.permitsPersistentShow else { return }
        let level = markLevel(for: windowID)
        if let panel, panel.level != level { panel.level = level }
        if isGliding(to: rect, windowID: windowID) { return }
        cancelGlide()
        if state != .hidden, renderedWindowID == windowID,
           let f = trackedWindowFrame,
           abs(f.minX - rect.minX) < 1, abs(f.minY - rect.minY) < 1,
           abs(f.width - rect.width) < 1, abs(f.height - rect.height) < 1 {
            return
        }
        renderGeneration += 1
        settleWork?.cancel()
        cancelActiveShake()
        removeMessageBanner()

        let isFreshAppearance = (panel == nil) || (state == .hidden)
        let isWindowSwitch = (renderedWindowID != nil) && (renderedWindowID != windowID)
        let shouldFadeIn = isFreshAppearance || isWindowSwitch
        let glideFrom = glide != nil && !isFreshAppearance && isWindowSwitch ? trackedWindowFrame : nil

        let expansion = Tuning.activeBorderWidth / 2
        focusedCornerRadiusExpansion = expansion
        let nsRect = panelRect(for: rect, expansion: expansion)
        let windowRadius = WindowCornerRadius.resolve(for: windowID)

        let p: NSPanel
        if let existing = panel {
            p = existing
            if glideFrom == nil {
                p.setFrame(nsRect, display: false)
                positionGlowView(in: p)
            }
        } else {
            p = makePanel(frame: nsRect)
            p.level = level
            panel = p
        }

        if let layer = glowView?.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.borderColor = accentCGColor
            layer.borderWidth = Tuning.activeBorderWidth
            layer.cornerRadius = windowRadius + expansion
            layer.backgroundColor = Self.activeFill(for: accentCGColor, flashesOnFocus: flashesOnFocus)
            CATransaction.commit()
        }

        p.alphaValue = 1.0
        p.orderFront(nil)
        if let glow = glowView {
            if shouldFadeIn, glideFrom == nil {
                fadeViewAlpha(glow, from: 0, to: 1, duration: fadeDurationSec)
            } else {
                glow.layer?.removeAnimation(forKey: "fade")
                glow.layer?.opacity = 1
                glow.alphaValue = 1.0
            }
        }
        state = .active
        renderedWindowID = windowID
        trackedWindowFrame = rect
        if let glideFrom, let glide, !self.glide(from: glideFrom, to: rect, duration: glide) {
            p.setFrame(nsRect, display: false)
            positionGlowView(in: p)
        }

        let work = DispatchWorkItem { [weak self] in self?.settle() }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Tuning.settleDelaySec, execute: work)
    }

    func updatePosition(_ rect: CGRect) {
        mainThreadOnly()
        guard let p = panel, state != .hidden, trackedWindowID != nil else { return }
        if isGliding(to: rect, windowID: renderedWindowID) { return }
        cancelGlide()
        let expansion = Tuning.activeBorderWidth / 2
        let nsRect = panelRect(for: rect, expansion: expansion)
        p.setFrame(nsRect, display: false)
        positionGlowView(in: p)
        trackedWindowFrame = rect
    }

    func refreshCornerRadius() {
        mainThreadOnly()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let windowID = errorFeedbackWindowID ?? renderedWindowID, let layer = glowView?.layer {
            layer.cornerRadius = WindowCornerRadius.resolve(for: windowID)
                + focusedCornerRadiusExpansion
        }
        for (windowID, border) in floatingPanels {
            stampOutlineShape(border.outline, cornerRadius: WindowCornerRadius.resolve(for: windowID)
                + Tuning.floatingBorderWidth / 2)
        }
        CATransaction.commit()
    }

    func setFloaterMarks(_ style: FloaterMarkStyle) {
        mainThreadOnly()
        floaterMarks = style
        if style == .none { hideFloatingBorders() }
    }

    func currentFloaterOutlineWidth(for windowID: CGWindowID) -> CGFloat? {
        floatingPanels[windowID]?.outline.borderWidth
    }

    func currentFloaterOutline(for windowID: CGWindowID)
        -> (panel: NSRect, outline: CGRect, cornerRadius: CGFloat,
            glowRadius: CGFloat, glowOpacity: Float, glowColor: CGColor?, glowPath: CGPath?)? {
        guard let border = floatingPanels[windowID] else { return nil }
        let o = border.outline
        return (border.panel.frame, o.frame, o.cornerRadius, o.shadowRadius, o.shadowOpacity,
                o.shadowColor, o.shadowPath)
    }

    var currentFocusedPanelLevel: NSWindow.Level? { panel?.level }

    func currentFloaterPanelLevel(for windowID: CGWindowID) -> NSWindow.Level? {
        floatingPanels[windowID]?.panel.level
    }

    func currentFocusedBorderCornerRadius() -> CGFloat? {
        glowView?.layer?.cornerRadius
    }

    func updateFloatingBorders(_ incoming: [CGWindowID: CGRect], color: CGColor) {
        mainThreadOnly()
        guard floaterMarks == .outline else { return }
        var frames = incoming
        if let drag = floaterDrag, frames[drag.id] != nil { frames[drag.id] = drag.frame }
        let visibleIDs = Set(frames.keys)
        let staleIDs = floatingPanels.keys.filter { !visibleIDs.contains($0) }
        for windowID in staleIDs {
            if switchOutgoing.contains(windowID) {
                dropFloatingBorder(for: windowID)
            } else {
                hideFloatingBorder(for: windowID)
            }
        }

        floaterFrames = frames
        let expansion = Tuning.floatingBorderWidth / 2
        let layers = frames.isEmpty ? [:] : windowLayers(Array(frames.keys))
        for (windowID, frame) in frames {
            let nsRect = panelRect(for: frame, expansion: Self.floaterPanelExpansion)
            let windowRadius = WindowCornerRadius.resolve(for: windowID)
            let border: BorderPanel
            if let existing = floatingPanels[windowID] {
                border = existing
                border.panel.setFrame(nsRect, display: false)
                positionFloaterViews(border)
            } else {
                border = makeFloatingPanel(frame: nsRect)
                floatingPanels[windowID] = border
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let outline = border.outline
            outline.borderColor = color
            outline.borderWidth = Tuning.floatingBorderWidth
            outline.backgroundColor = CGColor.clear
            outline.shadowColor = color
            outline.shadowOpacity = Tuning.floatingGlowOpacity
            outline.shadowRadius = Tuning.floatingGlowRadius
            outline.shadowOffset = .zero
            stampOutlineShape(outline, cornerRadius: windowRadius + expansion)
            CATransaction.commit()

            let level = ChromeLevel.forWindow(layer: layers[windowID])
            if border.panel.level != level { border.panel.level = level }

            border.panel.alphaValue = 1.0
            border.glowView.alphaValue = 1.0
            border.panel.orderFront(nil)
        }
    }

    func followFloaterDrag(_ windowID: CGWindowID, to frame: CGRect) {
        mainThreadOnly()
        floaterDrag = (windowID, frame)
        guard let border = floatingPanels[windowID] else { return }
        floaterFrames[windowID] = frame
        border.panel.setFrame(panelRect(for: frame, expansion: Self.floaterPanelExpansion), display: false)
        positionFloaterViews(border)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.glowView.layer?.mask = nil
        CATransaction.commit()
    }

    func endFloaterDrag() {
        mainThreadOnly()
        floaterDrag = nil
    }

    var currentFloaterDrag: (id: CGWindowID, frame: CGRect)? { floaterDrag }

    func currentFloaterGlowLayer(for windowID: CGWindowID) -> CALayer? {
        floatingPanels[windowID]?.glowView.layer
    }

    func hideFloatingBorders() {
        mainThreadOnly()
        let toFade = Array(floatingPanels.values)
        floatingPanels.removeAll()
        floaterFrames.removeAll()
        for border in toFade { fadeOutAndOrderOut(border.panel, layer: border.glowView.layer, duration: fadeDurationSec) }
    }

    func beginInstantSwitch(outgoing: Set<CGWindowID>) {
        mainThreadOnly()
        switchOutgoing = outgoing
    }

    func endInstantSwitch() {
        mainThreadOnly()
        switchOutgoing = []
    }

    func hideFloatingBorder(for windowID: CGWindowID) {
        mainThreadOnly()
        guard let border = floatingPanels.removeValue(forKey: windowID) else { return }
        floaterFrames.removeValue(forKey: windowID)
        fadeOutAndOrderOut(border.panel, layer: border.glowView.layer, duration: fadeDurationSec)
    }

    func dropFloatingBorder(for windowID: CGWindowID) {
        mainThreadOnly()
        guard let border = floatingPanels.removeValue(forKey: windowID) else { return }
        floaterFrames.removeValue(forKey: windowID)
        border.panel.orderOut(nil)
    }

    func followFloater(_ windowID: CGWindowID, to frame: CGRect) {
        mainThreadOnly()
        guard let border = floatingPanels[windowID], floaterFrames[windowID] != frame else { return }
        if floaterDrag?.id == windowID { floaterDrag = (windowID, frame) }
        floaterFrames[windowID] = frame
        border.panel.setFrame(panelRect(for: frame, expansion: Self.floaterPanelExpansion), display: false)
        positionFloaterViews(border)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.glowView.layer?.mask = nil
        CATransaction.commit()
    }

    var errorFeedbackTarget: CGWindowID? { errorFeedback.isActive ? errorFeedbackWindowID : nil }

    func followErrorFlash(_ windowID: CGWindowID, to frame: CGRect) {
        mainThreadOnly()
        guard errorFeedbackTarget == windowID, let p = panel, trackedWindowFrame != frame else { return }
        trackedWindowFrame = frame
        let shakeOffset = p.frame.origin.x - shakeBaseX
        let panelFrame = layoutErrorPanel(p, windowPanelRect: panelRect(for: frame, expansion: Tuning.errorBorderWidth / 2))
        shakeBaseX = panelFrame.origin.x
        if shakeTimer != nil { p.setFrameOrigin(NSPoint(x: panelFrame.origin.x + shakeOffset, y: panelFrame.origin.y)) }
    }

    @discardableResult
    private func layoutErrorPanel(_ p: NSPanel, windowPanelRect: NSRect) -> NSRect {
        var panelFrame = windowPanelRect
        var pillFrame: NSRect?
        if let banner = messageBanner {
            let pill = MessagePillLayout.frame(size: banner.frame.size, centeredOn: windowPanelRect,
                                               within: Self.visibleFrame(around: windowPanelRect))
            panelFrame = panelFrame.union(pill)
            pillFrame = pill
        }
        let origin = panelFrame.origin
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        p.setFrame(panelFrame, display: false)
        glowView?.frame = windowPanelRect.offsetBy(dx: -origin.x, dy: -origin.y)
        if let pillFrame { messageBanner?.frame = pillFrame.offsetBy(dx: -origin.x, dy: -origin.y) }
        CATransaction.commit()
        return panelFrame
    }

    private static func visibleFrame(around rect: NSRect) -> NSRect? {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        return (NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main)?.visibleFrame
    }

    func floaterOutlineWindowNumber(_ windowID: CGWindowID) -> Int? {
        guard let panel = floatingPanels[windowID]?.panel, panel.isVisible else { return nil }
        return panel.windowNumber
    }

    func floaterOutlineFrame(_ windowID: CGWindowID) -> CGRect? {
        floatingPanels[windowID] == nil ? nil : floaterFrames[windowID]
    }

    func settle() {
        mainThreadOnly()
        guard state == .active, let layer = glowView?.layer else { return }
        state = .settled

        CATransaction.begin()
        CATransaction.setAnimationDuration(Tuning.settleAnimationDurationSec)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        layer.backgroundColor = CGColor.clear
        layer.borderWidth = Tuning.settledBorderWidth
        CATransaction.commit()
    }

    func hide(fade: Bool = true) {
        mainThreadOnly()
        if errorFeedback.isActive {
            hyprLog(.notice, .border, "error feedback cancel: wid=\(errorFeedbackWindowID ?? 0)")
        }
        settleWork?.cancel()
        cancelActiveShake()
        cancelGlide()
        errorFeedback.cancel()
        errorFeedbackWindowID = nil
        renderedWindowID = nil
        trackedWindowFrame = nil
        focusedCornerRadiusExpansion = Tuning.activeBorderWidth / 2
        removeMessageBanner()
        guard let p = panel, state != .hidden else { return }
        state = .hidden

        let glowLayer = glowView?.layer
        panel = nil
        glowView = nil

        guard fade else { p.orderOut(nil); return }
        fadeOutAndOrderOut(p, layer: glowLayer, duration: fadeDurationSec)
    }

    func hidePersistentBorder() {
        mainThreadOnly()
        guard errorFeedback.permitsPersistentShow else { return }
        hide()
    }

    func beginErrorFeedback(windowID: CGWindowID) {
        errorFeedback.begin()
        errorFeedbackWindowID = windowID
        hyprLog(.notice, .border, "error feedback begin: wid=\(windowID)")
    }

    @discardableResult
    func flashError(around rect: CGRect, windowID: CGWindowID,
                    message: String? = nil) -> Int? {
        guard Self.errorFeedbackCanRender(isEnabled: isEnabled) else { return nil }
        mainThreadOnly()
        renderGeneration += 1
        let generation = renderGeneration
        settleWork?.cancel()
        cancelActiveShake()
        cancelGlide()
        beginErrorFeedback(windowID: windowID)

        let expansion = Tuning.errorBorderWidth / 2
        focusedCornerRadiusExpansion = expansion
        let nsRect = panelRect(for: rect, expansion: expansion)
        let windowRadius = WindowCornerRadius.resolve(for: windowID)
        let p: NSPanel
        if let existing = panel {
            p = existing
            p.setFrame(nsRect, display: false)
            positionGlowView(in: p)
        } else {
            p = makePanel(frame: nsRect)
            panel = p
        }
        p.level = windowID == 0 ? ChromeLevel.normal : markLevel(for: windowID)

        let red = NSColor.systemRed.cgColor
        if let layer = glowView?.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.borderColor = red
            layer.borderWidth = Tuning.errorBorderWidth
            layer.cornerRadius = windowRadius + expansion
            layer.backgroundColor = red.copy(alpha: Tuning.errorFillAlpha)
            CATransaction.commit()
        }

        p.alphaValue = 1.0
        p.orderFront(nil)
        state = .active
        renderedWindowID = windowID
        trackedWindowFrame = rect

        removeMessageBanner()
        if let message, let content = p.contentView {
            let banner = makeMessageBanner(message, over: rect)
            content.addSubview(banner)
            messageBanner = banner
        }
        let panelFrame = layoutErrorPanel(p, windowPanelRect: nsRect)

        shakeBaseX = panelFrame.origin.x
        restoreShakenWindow = { [weak self] in self?.onShakeRestore() }
        let offsets = Tuning.shakeOffsets
        let stepDuration = Tuning.shakeStepDurationSec
        var step = 0

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(Int(stepDuration * 1000)))
        shakeTimer = timer

        timer.setEventHandler { [weak self] in
            guard let self, let p = self.panel else { return }
            if step < offsets.count {
                let offset = offsets[step]
                var frame = p.frame
                frame.origin.x = self.shakeBaseX + offset
                p.setFrame(frame, display: false)
                step += 1
            } else {
                self.cancelActiveShake()
                DispatchQueue.main.asyncAfter(deadline: .now() + Tuning.errorMessageHoldSec) { [weak self] in
                    guard let self, self.renderGeneration == generation else { return }
                    guard self.errorFeedback.finish() else { return }
                    let finishedID = self.errorFeedbackWindowID ?? 0
                    self.errorFeedbackWindowID = nil
                    hyprLog(.notice, .border, "error feedback end: wid=\(finishedID)")
                    self.hide()
                    self.onErrorFeedbackFinishedToken(generation)
                    self.onErrorFeedbackFinished()
                }
            }
        }
        timer.resume()
        return generation
    }

    @discardableResult
    func cancelErrorFeedback(token: Int) -> Bool {
        guard errorFeedback.isActive, renderGeneration == token else { return false }
        hide()
        return true
    }

    func applyOcclusion(focusedOccluders: [CGRect], floaterCuts: [CGWindowID: [ChromeCut]]) {
        mainThreadOnly()
        if glideTarget != nil {
            glideOccluders = focusedOccluders
        } else if let frame = trackedWindowFrame, let glow = glowView {
            applyMask(to: glow, windowCGRect: frame,
                      expansion: Tuning.activeBorderWidth / 2,
                      cuts: focusedOccluders.map { ChromeCut(rect: $0, rounded: false) })
        }
        for (wid, border) in floatingPanels {
            guard let frame = floaterFrames[wid] else { continue }
            let cuts = wid == floaterDrag?.id ? [] : floaterCuts[wid] ?? []
            applyMask(to: border.glowView, windowCGRect: frame,
                      expansion: Self.floaterPanelExpansion, cuts: cuts)
        }
    }

    private func applyMask(to glow: NSView, windowCGRect: CGRect, expansion: CGFloat, occluders: [CGRect]) {
        applyMask(to: glow, windowCGRect: windowCGRect, expansion: expansion,
                  cuts: occluders.map { ChromeCut(rect: $0, rounded: false) })
    }

    private func applyMask(to glow: NSView, windowCGRect: CGRect, expansion: CGFloat, cuts: [ChromeCut]) {
        guard let layer = glow.layer else { return }
        ChromeCutMask.apply(to: layer, size: layer.bounds.size,
                            topLeftCG: CGPoint(x: windowCGRect.minX - expansion, y: windowCGRect.minY - expansion),
                            cuts: cuts, cornerRadius: WindowCornerRadius.global,
                            scale: glow.window?.backingScaleFactor ?? 2)
    }

    func orderFloaterOutlineFront(_ windowID: CGWindowID) {
        mainThreadOnly()
        floatingPanels[windowID]?.panel.orderFront(nil)
    }

    @discardableResult
    func glide(from old: CGRect, to new: CGRect, duration: TimeInterval) -> Bool {
        mainThreadOnly()
        guard let p = panel, let glow = glowView, let layer = glow.layer, state != .hidden,
              renderedWindowID != nil, !errorFeedback.isActive else { return false }
        let e = Tuning.activeBorderWidth / 2
        let union = old.union(new)
        p.setFrame(panelRect(for: union, expansion: e), display: false)
        func local(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX - union.minX, y: union.maxY - r.maxY,
                   width: r.width + 2 * e, height: r.height + 2 * e)
        }
        let from = local(old), to = local(new)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.mask = nil
        glow.frame = to
        CATransaction.commit()
        trackedWindowFrame = new
        glideTarget = new
        glideOccluders = []

        let anchor = layer.anchorPoint
        func position(_ r: CGRect) -> CGPoint {
            CGPoint(x: r.minX + anchor.x * r.width, y: r.minY + anchor.y * r.height)
        }
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: position(from))
        move.toValue = NSValue(point: position(to))
        let size = CABasicAnimation(keyPath: "bounds.size")
        size.fromValue = NSValue(size: from.size)
        size.toValue = NSValue(size: to.size)
        let group = CAAnimationGroup()
        group.animations = [move, size]
        group.duration = duration
        group.timingFunction = timing
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finishGlide(at: new) }
        layer.add(group, forKey: "glide")
        CATransaction.commit()
        return true
    }

    @discardableResult
    func arrive(at new: CGRect) -> Bool {
        mainThreadOnly()
        guard panel != nil, let glow = glowView, state != .hidden,
              renderedWindowID != nil, !errorFeedback.isActive else { return false }
        updatePosition(new)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.layer?.mask = nil
        CATransaction.commit()
        glideTarget = new
        glideOccluders = []
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finishGlide(at: new) }
        fadeViewAlpha(glow, from: 0, to: 1, duration: fadeDurationSec)
        CATransaction.commit()
        return true
    }

    private func isGliding(to rect: CGRect, windowID: CGWindowID?) -> Bool {
        guard let glideTarget, state != .hidden, windowID == renderedWindowID else { return false }
        return TeleportPlanner.travel(glideTarget, rect) < TeleportPlanner.minimumTravel
    }

    private func cancelGlide() {
        guard glideTarget != nil else { return }
        glideTarget = nil
        glowView?.layer?.removeAnimation(forKey: "glide")
        if let p = panel, let rect = trackedWindowFrame {
            p.setFrame(panelRect(for: rect, expansion: Tuning.activeBorderWidth / 2), display: false)
            positionGlowView(in: p)
        }
    }

    private func finishGlide(at rect: CGRect) {
        guard let glideTarget, glideTarget.equalTo(rect), state != .hidden,
              let p = panel, let glow = glowView else { return }
        self.glideTarget = nil
        let e = Tuning.activeBorderWidth / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        p.setFrame(panelRect(for: rect, expansion: e), display: false)
        positionGlowView(in: p)
        CATransaction.commit()
        if !glideOccluders.isEmpty {
            applyMask(to: glow, windowCGRect: rect, expansion: e, occluders: glideOccluders)
            glideOccluders = []
        }
    }

    private func makePanel(frame: NSRect) -> NSPanel {
        let p = makeBasePanel(frame: frame)
        let glow = makeGlowView()
        p.contentView?.addSubview(glow)
        glowView = glow
        positionGlowView(in: p)

        return p
    }

    private func makeFloatingPanel(frame: NSRect) -> BorderPanel {
        let p = makeBasePanel(frame: frame)
        let glow = makeGlowView()
        p.contentView?.addSubview(glow)
        let outline = CALayer()
        outline.masksToBounds = false
        glow.layer?.addSublayer(outline)
        let border = BorderPanel(panel: p, glowView: glow, outline: outline)
        positionFloaterViews(border)
        return border
    }

    private func makeGlowView() -> NSView {
        let glow = NSView()
        let hosted = CALayer()
        hosted.masksToBounds = true
        glow.layer = hosted
        glow.wantsLayer = true
        return glow
    }

    private func removeMessageBanner() {
        messageBanner?.removeFromSuperview()
        messageBanner = nil
    }

    func flashInfo(message: String, around rect: CGRect, windowID: CGWindowID = 0) {
        mainThreadOnly()
        guard isEnabled else { return }
        let frame = panelRect(for: rect, expansion: 0)
        let pill = makeMessageBanner(message, over: rect)
        let pillFrame = MessagePillLayout.frame(size: pill.frame.size, centeredOn: frame,
                                                within: Self.visibleFrame(around: frame))
        let panelFrame = frame.union(pillFrame)
        let origin = panelFrame.origin
        let panel = makeBasePanel(frame: panelFrame)
        panel.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: panelFrame.size))
        content.wantsLayer = true
        let outline = NSView(frame: frame.offsetBy(dx: -origin.x, dy: -origin.y))
        outline.wantsLayer = true
        if let layer = outline.layer {
            layer.borderColor = accentCGColor
            layer.borderWidth = 2.0
            layer.cornerRadius = WindowCornerRadius.resolve(for: windowID)
        }
        content.addSubview(outline)
        pill.frame = pillFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        content.addSubview(pill)
        panel.contentView?.addSubview(content)
        infoPanels.append(panel)
        panel.orderFrontRegardless()
        fadeViewAlpha(content, from: 0, to: 1, duration: 0.12)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self, weak panel] in
            guard let self, let panel else { return }
            fadeOutAndOrderOut(panel, layer: nil, duration: 0.3)
            infoPanels.removeAll { $0 === panel }
        }
    }

    private func makeMessageBanner(_ text: String, over rect: CGRect) -> NSView {
        let label = MessagePillLayout.makeLabel(text)
        let screenWidth = Self.visibleFrame(around: panelRect(for: rect, expansion: 0))?.width
        let maxWidth = MessagePillLayout.maxWidth(windowWidth: rect.width, screenWidth: screenWidth)
        let size = MessagePillLayout.size(of: label, maxWidth: maxWidth)

        let pill = NSView(frame: NSRect(origin: .zero, size: size.pill))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        pill.layer?.cornerRadius = 10
        label.frame = NSRect(x: MessagePillLayout.padX, y: MessagePillLayout.padY,
                             width: size.text.width, height: size.text.height)
        pill.addSubview(label)
        return pill
    }

    private func makeBasePanel(frame: NSRect) -> NSPanel {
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
        observedPanels.add(p)
        return p
    }

    private func disableImmediately() {
        mainThreadOnly()
        renderGeneration += 1
        settleWork?.cancel()
        settleWork = nil
        cancelActiveShake()
        errorFeedback.cancel()
        errorFeedbackWindowID = nil
        for owned in observedPanels.allObjects {
            owned.contentView?.subviews.forEach { $0.layer?.removeAllAnimations() }
            owned.orderOut(nil)
        }
        panel = nil
        glowView = nil
        floatingPanels.removeAll()
        floaterFrames.removeAll()
        floaterDrag = nil
        infoPanels.removeAll()
        renderedWindowID = nil
        trackedWindowFrame = nil
        state = .hidden
        focusedCornerRadiusExpansion = Tuning.activeBorderWidth / 2
        removeMessageBanner()
    }

    private func cancelActiveShake() {
        shakeTimer?.cancel()
        shakeTimer = nil
        let restore = restoreShakenWindow
        restoreShakenWindow = nil
        restore?()
    }

    private func positionGlowView(in panel: NSPanel) {
        guard let glow = glowView else { return }
        positionGlowView(glow, in: panel)
    }

    private func positionGlowView(_ glow: NSView, in panel: NSPanel) {
        guard let content = panel.contentView else { return }
        glow.frame = content.bounds
    }

    private func positionFloaterViews(_ border: BorderPanel) {
        positionGlowView(border.glowView, in: border.panel)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.outline.frame = FloaterOutlineGeometry.outlineFrame(
            inPanelBounds: border.glowView.bounds, borderWidth: Tuning.floatingBorderWidth,
            glowRadius: Tuning.floatingGlowRadius)
        stampOutlineShape(border.outline, cornerRadius: border.outline.cornerRadius)
        CATransaction.commit()
    }

    private func stampOutlineShape(_ outline: CALayer, cornerRadius: CGFloat) {
        outline.cornerRadius = cornerRadius
        outline.shadowPath = FloaterOutlineGeometry.ringPath(
            in: outline.bounds, cornerRadius: cornerRadius, borderWidth: Tuning.floatingBorderWidth)
    }

    private func fadeViewAlpha(_ view: NSView, from: CGFloat, to: CGFloat, duration: TimeInterval) {
        guard let layer = view.layer else { view.alphaValue = to; return }
        layer.removeAnimation(forKey: "fade")
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = Float(from)
        anim.toValue = Float(to)
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        anim.fillMode = .both
        anim.isRemovedOnCompletion = true
        layer.opacity = Float(to)
        layer.add(anim, forKey: "fade")
    }

    private func fadeOutAndOrderOut(_ p: NSPanel, layer: CALayer?,
                                    duration: TimeInterval) {
        guard let glowLayer = (p.contentView?.subviews.first?.layer) else {
            p.orderOut(nil); return
        }
        let fromOpacity = glowLayer.opacity
        glowLayer.removeAnimation(forKey: "fade")
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = fromOpacity
        anim.toValue = 0
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { p.orderOut(nil) }
        glowLayer.opacity = 0
        glowLayer.add(anim, forKey: "fade")
        CATransaction.commit()
    }

    var primaryScreenHeight: CGFloat = 0

    private func panelRect(for cgRect: CGRect, expansion: CGFloat) -> NSRect {
        let primaryH = primaryScreenHeight
        let nsY = primaryH - cgRect.origin.y - cgRect.height
        return NSRect(x: cgRect.origin.x - expansion,
                      y: nsY - expansion,
                      width: cgRect.width + expansion * 2,
                      height: cgRect.height + expansion * 2)
    }
}

enum MessagePillLayout {
    static let padX: CGFloat = 14
    static let padY: CGFloat = 8
    static let margin: CGFloat = 12
    static let minWidth: CGFloat = 160

    static func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.isSelectable = false
        return label
    }

    static func maxWidth(windowWidth: CGFloat, screenWidth: CGFloat?) -> CGFloat {
        let width = max(windowWidth - margin * 2, minWidth)
        guard let screenWidth else { return width }
        return min(width, max(screenWidth - margin * 2, padX * 2 + 1))
    }

    static func size(of label: NSTextField, maxWidth: CGFloat) -> (pill: CGSize, text: CGSize) {
        let textWidth = max(maxWidth - padX * 2, 1)
        let measured = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth,
                                                              height: .greatestFiniteMagnitude))
            ?? label.fittingSize
        let text = CGSize(width: min(ceil(measured.width), textWidth), height: ceil(measured.height))
        return (CGSize(width: text.width + padX * 2, height: text.height + padY * 2), text)
    }

    static func frame(size: CGSize, centeredOn window: NSRect, within screen: NSRect?) -> NSRect {
        var f = NSRect(x: window.midX - size.width / 2, y: window.midY - size.height / 2,
                       width: size.width, height: size.height)
        guard let screen else { return f }
        let bounds = screen.insetBy(dx: margin, dy: margin)
        f.origin.x = min(max(f.minX, bounds.minX), max(bounds.maxX - f.width, bounds.minX))
        f.origin.y = min(max(f.minY, bounds.minY), max(bounds.maxY - f.height, bounds.minY))
        return f
    }
}
