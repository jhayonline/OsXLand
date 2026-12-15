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
    private var tracking: NSTrackingArea?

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

    init(displayID: CGDirectDisplayID, geometry: NotchGeometry, onSelectWorkspace: @escaping (Int) -> Void) {
        self.displayID = displayID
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
    }

    var geometry: NotchGeometry { model.layout.geometry }
    var isExpanded: Bool { interaction.phase == .expanded }
    var opensOnHover: Bool {
        get { interaction.opensOnHover }
        set { interaction.opensOnHover = newValue }
    }

    static let captureStackLimit = 3

    func showCapture(_ capture: NotchCapture) {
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

    private var isLive: Bool { model.content != nil || model.presentation == .capture }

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
        if next != .capture, !model.captures.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.model.presentation != .capture else { return }
                self.model.captures.removeAll()
                self.model.captureCountdown = nil
            }
        }
        if next == .expanded || next == .capture {
            OwnPanelTracker.shared.track(panel)
        } else {
            OwnPanelTracker.shared.untrack(panel)
        }
        if geometry.kind == .pill, model.content == nil, next != .capture {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }
}
