import AppKit

final class NotchController {
    var contentSource: () -> (snapshot: StatusSnapshot, screens: [NSScreen])? = { nil }
    var onSelectWorkspace: (Int) -> Void = { _ in }
    var opensOnHover = true {
        didSet { for surface in surfaces.values { surface.opensOnHover = opensOnHover } }
    }

    var showsScreenshots = true {
        didSet { updateScreenshotWatcher() }
    }

    var airDropEnabled: () -> Bool = { true }

    private var dragChangeCount = NSPasteboard(name: .drag).changeCount
    private var dragFromNotch = false
    private var fileDragCount: Int?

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

    func noteChange() {
        guard isRunning, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesceDelay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.refreshContent()
        }
    }

    private func updateScreenshotWatcher() {
        if isRunning && showsScreenshots {
            screenshots.start()
        } else {
            screenshots.stop()
        }
    }

    private func captureArrived(_ url: URL) {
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

    private func surfaceUnderPointer() -> NotchSurface? {
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        if let screen, let id = Self.displayID(of: screen), let surface = surfaces[id] {
            return surface
        }
        return surfaces.values.first
    }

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
                let surface = NotchSurface(displayID: id, geometry: geometry,
                                           airDropEnabled: { [weak self] in self?.airDropEnabled() ?? false }) { [weak self] workspace in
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

    private func installMonitors() {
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
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in self?.endFileDrag() }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] event in
            self?.endFileDrag()
            return event
        }) {
            monitors.append(m)
        }
    }

    private func pointerMoved() {
        let point = NSEvent.mouseLocation
        trackFileDrag(at: point)
        for surface in surfaces.values { surface.pointerMoved(to: point) }
    }

    private func mouseDown() {
        let point = NSEvent.mouseLocation
        dragChangeCount = NSPasteboard(name: .drag).changeCount
        dragFromNotch = surfaces.values.contains { $0.contains(point) }
        endFileDrag()
        for surface in surfaces.values { surface.mouseDown(at: point) }
    }

    private func trackFileDrag(at point: CGPoint) {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            endFileDrag()
            return
        }
        if fileDragCount == nil {
            guard !dragFromNotch, airDropEnabled() else { return }
            let pasteboard = NSPasteboard(name: .drag)
            guard pasteboard.changeCount != dragChangeCount else { return }
            dragChangeCount = pasteboard.changeCount
            let urls = NotchAirDrop.fileURLs(on: pasteboard)
            guard !urls.isEmpty else { return }
            fileDragCount = urls.count
            hyprLog(.debug, .notch, "file drag of \(urls.count) started")
        }
        guard let count = fileDragCount else { return }
        for surface in surfaces.values { surface.fileDrag(at: point, count: count) }
    }

    private func endFileDrag() {
        guard fileDragCount != nil else { return }
        fileDragCount = nil
        for surface in surfaces.values { surface.fileDrag(at: nil, count: 0) }
    }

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
