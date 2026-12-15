import Cocoa

final class ScreenshotPickerWatcher {
    static let uiBundleID = "com.apple.screencaptureui"
    static let overlayOwner = "screencapture"
    static let captureAppBundleIDs: Set<String> = ["com.getcleanshot.app-setapp", "pl.maketheweb.cleanshotx"]
    static let pollInterval: TimeInterval = 0.2
    static let overlayGrace: CFAbsoluteTime = 1

    private(set) var isOpen = false
    var onChange: (Bool) -> Void = { _ in }

    var isUIRunning: () -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ScreenshotPickerWatcher.uiBundleID).isEmpty
    }
    var isOverlayVisible: () -> Bool = {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowOwnerName as String] as? String == ScreenshotPickerWatcher.overlayOwner }
    }
    var now: () -> CFAbsoluteTime = { CFAbsoluteTimeGetCurrent() }

    private var observation: NSKeyValueObservation?
    private var timer: Timer?
    private var forkSources: [pid_t: DispatchSourceProcess] = [:]
    private var signalAt: CFAbsoluteTime?
    private var forkPending = false
    private var overlaySeen = false

    func start() {
        mainThreadOnly()
        guard observation == nil else { return }
        observation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.watchCaptureApps()
                self?.evaluate()
            }
        }
        watchCaptureApps()
        evaluate()
    }

    func stop() {
        mainThreadOnly()
        observation = nil
        forkSources.values.forEach { $0.cancel() }
        forkSources = [:]
        timer?.invalidate()
        timer = nil
        signalAt = nil
        forkPending = false
        overlaySeen = false
        setOpen(false, reason: "stopped")
    }

    func captureAppForked() {
        forkPending = true
        signalAt = now()
        overlaySeen = false
        setOpen(true, reason: "capture app started a process")
        evaluate()
    }

    func evaluate() {
        let uiRunning = isUIRunning()
        guard uiRunning || forkPending else {
            timer?.invalidate()
            timer = nil
            signalAt = nil
            overlaySeen = false
            setOpen(false, reason: "screencaptureui gone")
            return
        }
        let time = now()
        if signalAt == nil {
            signalAt = time
            setOpen(true, reason: "screencaptureui running")
        }
        if timer == nil {
            let tick = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.evaluate() }
            RunLoop.main.add(tick, forMode: .common)
            timer = tick
        }
        if isOverlayVisible() {
            overlaySeen = true
            setOpen(true, reason: "picker overlay up")
        } else if overlaySeen || time - (signalAt ?? time) >= Self.overlayGrace {
            setOpen(false, reason: overlaySeen ? "picker overlay gone" : "no picker overlay")
            if forkPending {
                forkPending = false
                if !uiRunning { evaluate() }
            }
        }
    }

    private func watchCaptureApps() {
        let pids = Set(NSWorkspace.shared.runningApplications
            .filter { Self.captureAppBundleIDs.contains($0.bundleIdentifier ?? "") }
            .map(\.processIdentifier))
        for (pid, source) in forkSources where !pids.contains(pid) {
            source.cancel()
            forkSources[pid] = nil
        }
        for pid in pids where forkSources[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .fork, queue: .main)
            source.setEventHandler { [weak self] in self?.captureAppForked() }
            source.resume()
            forkSources[pid] = source
        }
    }

    private func setOpen(_ open: Bool, reason: String) {
        guard open != isOpen else { return }
        isOpen = open
        hyprLog(.notice, .lifecycle, "screenshot picker \(open ? "open" : "closed"): \(reason)")
        onChange(open)
    }
}
