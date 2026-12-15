// One screen's notch: a borderless panel at the top of the screen, the
// interaction state machine, and its timers. The controller feeds it
// content and pointer events; it never reads HyprOsX state itself.

import AppKit
import SwiftUI

/// The window the notch draws in. Never key or main, so HyprOsX never takes
/// focus from the app in front, and the first click on a button works.
final class NotchPanel: NSPanel {
    /// Above the menu bar and its status items, below menus and alerts.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = Self.level
        // every Space, fullscreen ones included, and left out of Mission
        // Control and the window cycle
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        // clicks pass through until the pointer is over the shape
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class NotchHostingView: NSHostingView<NotchView> {
    /// The pointer moved or left while over the panel. While the panel takes
    /// mouse events, moves over it reach HyprOsX instead of the global
    /// monitor, so without this a pointer leaving the shape for the panel's
    /// empty corners would never be seen leaving.
    var onPointerMove: () -> Void = {}
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        // activeAlways: the panel is never key, and still has to hear moves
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
            // the switcher stays open while the pointer is on it; the new
            // workspace shows in it at once
            self?.refreshPresentation()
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

    // MARK: - pointer

    /// The pointer moved; `point` is in screen coordinates.
    func pointerMoved(to point: CGPoint) {
        let inside = model.content != nil && model.layout.hitFrame(model.presentation).contains(point)
        guard inside != pointerInside else { return }
        pointerInside = inside
        hyprLog(.debug, .notch, "pointer \(inside ? "entered" : "left") notch on display \(displayID)")
        // take clicks only over the shape, so the menu bar and windows
        // under the panel's empty corners keep working
        panel.ignoresMouseEvents = !inside
        apply(interaction.handle(inside ? .pointerEntered : .pointerExited))
        refreshPresentation()
    }

    /// A mouse button went down anywhere; `point` is in screen coordinates.
    func mouseDown(at point: CGPoint) {
        guard model.content != nil else { return }
        let inside = model.layout.hitFrame(model.presentation).contains(point)
        apply(interaction.handle(inside ? .clicked : .clickedOutside))
        refreshPresentation()
    }

    // MARK: - state

    private func apply(_ effects: [NotchInteraction.Effect]) {
        for effect in effects {
            switch effect {
            case .cancel(let timer):
                timers.removeValue(forKey: timer)?.cancel()
            case .start(let timer, let delay):
                timers.removeValue(forKey: timer)?.cancel()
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
        // while open the switcher counts as one of HyprOsX's panels, which
        // pauses hover focus so moving across it can't focus a window under it
        if next == .expanded {
            OwnPanelTracker.shared.track(panel)
        } else {
            OwnPanelTracker.shared.untrack(panel)
        }
        // a bare pill would be a black blob in an empty menu bar: hide it
        if geometry.kind == .pill, model.content == nil {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }
}
