// Runs the notch on every enabled screen: one surface per display, kept in
// step with the screens, fed from the status snapshot, and given the mouse.
// WindowManager owns it and calls `noteChange` wherever the status bar
// export hears of a change, so the notch never needs its own polling.
//
// Threading: main-thread only.

import AppKit

final class NotchController {
    /// The current snapshot and the enabled screens left to right, in the
    /// order of the snapshot's monitors. nil while tiling is off.
    var contentSource: () -> (snapshot: StatusSnapshot, screens: [NSScreen])? = { nil }
    /// A workspace button was pressed.
    var onSelectWorkspace: (Int) -> Void = { _ in }
    /// Hovering opens the switcher; off, only a click does.
    var opensOnHover = true {
        didSet { for surface in surfaces.values { surface.opensOnHover = opensOnHover } }
    }

    /// New screenshots drop down from the notch.
    var showsScreenshots = true {
        didSet { updateScreenshotWatcher() }
    }

    static let coalesceDelay: TimeInterval = 0.03

    private let screenshots = ScreenshotWatcher()

    private var surfaces: [CGDirectDisplayID: NotchSurface] = [:]
    private var monitors: [Any] = []
    private var screenObserver: NSObjectProtocol?
    private var refreshPending = false
    private(set) var isRunning = false

    func start() {
        mainThreadOnly()
        guard !isRunning else { return }
        isRunning = true
        rebuildSurfaces()
        installMonitors()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.rebuildSurfaces()
        }
        screenshots.onCapture = { [weak self] url in self?.captureArrived(url) }
        updateScreenshotWatcher()
        hyprLog(.notice, .notch, "notch started on \(surfaces.count) screen(s)")
    }

    func stop() {
        mainThreadOnly()
        guard isRunning else { return }
        isRunning = false
        screenshots.stop()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for surface in surfaces.values { surface.close() }
        surfaces.removeAll()
        hyprLog(.notice, .notch, "notch stopped")
    }

    /// Something the notch shows may have changed. Changes close together
    /// make one refresh.
    func noteChange() {
        guard isRunning, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesceDelay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.refreshContent()
        }
    }

    // MARK: - screenshots

    private func updateScreenshotWatcher() {
        if isRunning && showsScreenshots {
            screenshots.start()
        } else {
            screenshots.stop()
        }
    }

    private func captureArrived(_ url: URL) {
        // reading a big HEIC takes a moment: off the main thread. A file
        // still being finished gets one more try.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var capture = NotchCapture.load(url)
            if capture == nil {
                Thread.sleep(forTimeInterval: 0.3)
                capture = NotchCapture.load(url)
            }
            DispatchQueue.main.async {
                guard let self, self.isRunning, self.showsScreenshots else { return }
                guard let capture else {
                    hyprLog(.notice, .notch, "screenshot \(url.lastPathComponent) could not be read")
                    return
                }
                self.surfaceUnderPointer()?.showCapture(capture)
            }
        }
    }

    /// The surface on the screen the pointer is on: where the user just
    /// took the screenshot. The main screen's when the pointer is lost.
    private func surfaceUnderPointer() -> NotchSurface? {
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        if let screen, let id = Self.displayID(of: screen), let surface = surfaces[id] {
            return surface
        }
        return surfaces.values.first
    }

    // MARK: - screens

    private func rebuildSurfaces() {
        guard isRunning else { return }
        var seen = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            guard let id = Self.displayID(of: screen) else { continue }
            seen.insert(id)
            let geometry = NotchGeometry.measure(Self.metrics(of: screen))
            if let surface = surfaces[id] {
                surface.update(geometry: geometry)
            } else {
                let surface = NotchSurface(displayID: id, geometry: geometry) { [weak self] workspace in
                    self?.onSelectWorkspace(workspace)
                }
                surface.opensOnHover = opensOnHover
                surfaces[id] = surface
                hyprLog(.notice, .notch, "notch surface for display \(id): \(geometry.kind) at \(geometry.rest)")
            }
        }
        for (id, surface) in surfaces where !seen.contains(id) {
            surface.close()
            surfaces.removeValue(forKey: id)
        }
        refreshContent()
    }

    private func refreshContent() {
        guard isRunning else { return }
        let source = contentSource()
        var contentByDisplay: [CGDirectDisplayID: NotchContent] = [:]
        if let source {
            for (index, screen) in source.screens.enumerated() {
                guard let id = Self.displayID(of: screen),
                      let content = NotchContent.build(from: source.snapshot, screenIndex: index) else { continue }
                contentByDisplay[id] = content
            }
        }
        for (id, surface) in surfaces {
            surface.update(content: contentByDisplay[id])
        }
    }

    // MARK: - mouse

    private func installMonitors() {
        // global: events headed to other apps; local: ones headed to OsXLand,
        // the notch panel included. Mouse events need no permission.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        let downs: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in self?.pointerMoved() }) {
            monitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: downs, handler: { [weak self] _ in self?.mouseDown() }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.pointerMoved()
            return event
        }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: downs, handler: { [weak self] event in
            self?.mouseDown()
            return event
        }) {
            monitors.append(m)
        }
    }

    private func pointerMoved() {
        let point = NSEvent.mouseLocation
        for surface in surfaces.values { surface.pointerMoved(to: point) }
    }

    private func mouseDown() {
        let point = NSEvent.mouseLocation
        for surface in surfaces.values { surface.mouseDown(at: point) }
    }

    // MARK: - screen facts

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func metrics(of screen: NSScreen) -> NotchGeometry.ScreenMetrics {
        var metrics = NotchGeometry.ScreenMetrics(
            frame: screen.frame, visibleFrame: screen.visibleFrame,
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil)
        if #available(macOS 12.0, *) {
            metrics.safeAreaTop = screen.safeAreaInsets.top
            metrics.auxiliaryLeftWidth = screen.auxiliaryTopLeftArea?.width
            metrics.auxiliaryRightWidth = screen.auxiliaryTopRightArea?.width
        }
        return metrics
    }
}
