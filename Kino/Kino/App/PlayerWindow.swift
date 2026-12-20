import SwiftUI
import UniformTypeIdentifiers

final class PlayerWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}

final class OverlayView: NSHostingView<RootView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

final class ContentView: NSView {
    var onMove: (() -> Void)?
    var onExit: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove?() }
    override func mouseEntered(with event: NSEvent) { onMove?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}
