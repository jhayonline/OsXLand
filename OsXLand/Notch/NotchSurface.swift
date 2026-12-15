import AppKit
import SwiftUI

final class NotchPanel: NSPanel {
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = Self.level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class NotchHostingView: NSHostingView<NotchView> {
    var onPointerMove: () -> Void = {}
    var acceptsDrop: () -> Bool = { false }
    var onDropTargeted: (Bool) -> Void = { _ in }
    var onDrop: ([URL]) -> Bool = { _ in false }
    private var tracking: NSTrackingArea?

    func listenForFileDrops() {
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = acceptsDrop() && !NotchAirDrop.fileURLs(on: sender.draggingPasteboard).isEmpty
        onDropTargeted(ok)
        return ok ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDropTargeted(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsDrop()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDropTargeted(false)
        return onDrop(NotchAirDrop.fileURLs(on: sender.draggingPasteboard))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerMove()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerMove()
    }
}

final class NotchSurface {
    let displayID: CGDirectDisplayID
    private let panel: NotchPanel
    private let model: NotchViewModel
    private var interaction = NotchInteraction()
    private var timers: [NotchInteraction.Timer: DispatchWorkItem] = [:]
    private var pointerInside = false

    private let airDropEnabled: () -> Bool

    init(displayID: CGDirectDisplayID, geometry: NotchGeometry, airDropEnabled: @escaping () -> Bool,
         onSelectWorkspace: @escaping (Int) -> Void) {
        self.displayID = displayID
        self.airDropEnabled = airDropEnabled
        let layout = NotchLayout(geometry: geometry)
        model = NotchViewModel(layout: layout)
        panel = NotchPanel(frame: layout.panelFrame())
        model.onSelectWorkspace = { [weak self] workspace in
            onSelectWorkspace(workspace)
            self?.refreshPresentation()
        }
        model.onCaptureAction = { [weak self] action, capture in
            self?.handleCapture(action, on: capture)
        }
        let host = NotchHostingView(rootView: NotchView(model: model))
        panel.contentView = host
        host.onPointerMove = { [weak self] in self?.pointerMoved(to: NSEvent.mouseLocation) }
        host.acceptsDrop = { [weak self] in self?.interaction.phase == .dropping }
        host.onDropTargeted = { [weak self] on in
            guard let self, self.model.dropTargeted != on else { return }
            self.model.dropTargeted = on
        }
        host.onDrop = { [weak self] urls in self?.receiveDrop(urls) ?? false }
        host.listenForFileDrops()
    }

    var geometry: NotchGeometry { model.layout.geometry }
    var isExpanded: Bool { interaction.phase == .expanded }
    var opensOnHover: Bool {
        get { interaction.opensOnHover }
        set { interaction.opensOnHover = newValue }
    }

    static let captureStackLimit = 3

    func showCapture(_ capture: NotchCapture) {
        model.showsAirDrop = airDropEnabled()
        model.captures.insert(capture, at: 0)
        if model.captures.count > Self.captureStackLimit {
            model.captures.removeLast(model.captures.count - Self.captureStackLimit)
        }
        model.flash += 1
        apply(interaction.handle(.captureArrived))
        refreshPresentation()
        pointerMoved(to: NSEvent.mouseLocation)
    }

    private func handleCapture(_ action: NotchCaptureAction, on capture: NotchCapture) {
        NotchCaptureAction.perform(action, on: capture)
        switch action {
        case .copy:
            break
        case .airDrop:
            NotchAirDrop.shared.send([capture.url])
            dismissCapture()
        case .delete:
            model.captures.removeAll { $0.id == capture.id }
            if model.captures.isEmpty { dismissCapture() }
        case .open, .reveal, .close:
            dismissCapture()
        }
    }

    private func dismissCapture() {
        apply(interaction.handle(.captureDismissed))
        refreshPresentation()
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        OwnPanelTracker.shared.untrack(panel)
        panel.orderOut(nil)
        panel.close()
    }

    func update(geometry: NotchGeometry) {
        guard geometry != model.layout.geometry else { return }
        model.layout = NotchLayout(geometry: geometry)
        panel.setFrame(model.layout.panelFrame(), display: true)
    }

    func update(content: NotchContent?) {
        let previous = model.content
        model.content = content
        if content == nil, previous != nil {
            apply(interaction.handle(.contentCleared))
        } else if let content, let previous, content.workspace != previous.workspace {
            apply(interaction.handle(.workspaceChanged))
        }
        refreshPresentation()
    }

    func pointerMoved(to point: CGPoint) {
        let inside = isLive && model.layout.hitFrame(model.presentation).contains(point)
        guard inside != pointerInside else { return }
        pointerInside = inside
        hyprLog(.debug, .notch, "pointer \(inside ? "entered" : "left") notch on display \(displayID)")
        panel.ignoresMouseEvents = !inside
        apply(interaction.handle(inside ? .pointerEntered : .pointerExited))
        refreshPresentation()
    }

    func mouseDown(at point: CGPoint) {
        guard isLive else { return }
        let inside = model.layout.hitFrame(model.presentation).contains(point)
        apply(interaction.handle(inside ? .clicked : .clickedOutside))
        refreshPresentation()
    }

    private var isLive: Bool { model.content != nil || model.presentation == .capture || model.presentation == .drop }

    func contains(_ point: CGPoint) -> Bool {
        isLive && model.layout.hitFrame(model.presentation).contains(point)
    }

    func fileDrag(at point: CGPoint?, count: Int) {
        guard let point else {
            endFileDrag(reason: "drag ended")
            return
        }
        let presentation = interaction.phase == .dropping ? NotchPresentation.drop : model.presentation
        let zone = model.layout.hitFrame(presentation).union(model.layout.hitFrame(.compact))
        let inside = zone.contains(point)
        if inside, interaction.phase != .dropping {
            model.dropCount = count
            hyprLog(.notice, .notch, "file drag of \(count) reached the notch on display \(displayID)")
            apply(interaction.handle(.fileDragEntered))
            panel.ignoresMouseEvents = false
            pointerInside = true
            refreshPresentation()
        } else if !inside, interaction.phase == .dropping {
            endFileDrag(reason: "drag left the notch")
        }
    }

    private func endFileDrag(reason: String) {
        guard interaction.phase == .dropping else { return }
        hyprLog(.debug, .notch, "notch drop target closed: \(reason)")
        model.dropTargeted = false
        apply(interaction.handle(.fileDragLeft))
        pointerInside = false
        refreshPresentation()
        pointerMoved(to: NSEvent.mouseLocation)
    }

    private func receiveDrop(_ urls: [URL]) -> Bool {
        guard interaction.phase == .dropping, !urls.isEmpty else { return false }
        let sent = NotchAirDrop.shared.send(urls)
        endFileDrag(reason: "dropped \(urls.count) file(s)")
        return sent
    }

    private func apply(_ effects: [NotchInteraction.Effect]) {
        for effect in effects {
            switch effect {
            case .cancel(let timer):
                timers.removeValue(forKey: timer)?.cancel()
                if timer == .captureEnd { model.captureCountdown = nil }
            case .start(let timer, let delay):
                timers.removeValue(forKey: timer)?.cancel()
                if timer == .captureEnd {
                    model.captureCountdown = NotchViewModel.Countdown(start: Date(), duration: delay)
                }
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.timers.removeValue(forKey: timer)
                    self.apply(self.interaction.handle(.timerFired(timer)))
                    self.refreshPresentation()
                }
                timers[timer] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    private func refreshPresentation() {
        let next = interaction.presentation(hasContent: model.content != nil)
        if model.presentation != next {
            model.presentation = next
        }
        if next != .capture, next != .drop, !model.captures.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.model.presentation != .capture, self.model.presentation != .drop else { return }
                self.model.captures.removeAll()
                self.model.captureCountdown = nil
            }
        }
        if next == .expanded || next == .capture || next == .drop {
            OwnPanelTracker.shared.track(panel)
        } else {
            OwnPanelTracker.shared.untrack(panel)
        }
        if geometry.kind == .pill, model.content == nil, next != .capture, next != .drop {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }
}
