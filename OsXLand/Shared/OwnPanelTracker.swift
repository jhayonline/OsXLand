import AppKit
import SwiftUI

final class OwnPanelTracker {
    static let shared = OwnPanelTracker()

    private final class WeakWindow {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }
    private var windows: [WeakWindow] = []

    func track(_ window: NSWindow) {
        windows.removeAll { $0.window == nil || $0.window === window }
        windows.append(WeakWindow(window))
    }

    func untrack(_ window: NSWindow) {
        windows.removeAll { $0.window == nil || $0.window === window }
    }

    var isAnyOpen: Bool {
        windows.contains { $0.window?.isVisible == true }
    }
}

struct HostingWindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.found = found
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        var found: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }
}
