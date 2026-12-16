import AppKit

final class NotchController {
    var contentSource: () -> (snapshot: StatusSnapshot, screens: [NSScreen])? = { nil }
    var opensOnHover = true {
        didSet { for surface in surfaces.values { surface.opensOnHover = opensOnHover } }
    }

    var showsScreenshots = true {
        didSet { updateScreenshotWatcher() }
    }

    var airDropEnabled: () -> Bool = { true }
    var featureSource: () -> NotchFeatures = { NotchFeatures() }
    var ownCapture: () -> Bool = { false }

    static let coalesceDelay: TimeInterval = 0.03

    private let screenshots = ScreenshotWatcher()
    private let received = AirDropReceiveWatcher()
    private let nowPlaying = NowPlayingService()
    private let recording = ScreenRecordingWatcher()
    private let devices = DeviceUseWatcher()
    private let downloads = DownloadWatcher()
    private let trayStore = FileTrayStore()
    private var timer: NotchTimerState?
    private var fileDrag = FileDragWatch()
    private let authPrompts = AuthPromptWatcher()
    private var lockFromPrompt = false
    private var timerEnd: DispatchWorkItem?
    private var lock: NotchLockPhase?
    private var lockClear: DispatchWorkItem?
    private var unlockObserver: NSObjectProtocol?
    static let onboardingDelay: TimeInterval = 1.5
    private let calendar = NotchCalendar()
    private let volume = VolumeControl()
    private let battery = BatteryMonitor()
    private let keys = MediaKeyTap()
    private var features: NotchFeatures?
    private var lockObserver: NSObjectProtocol?
    private var keyHandles: MediaKeyTap.Handles?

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
        screenshots.onCapture = { [weak self] url in self?.captureArrived(url, origin: .screenshot) }
        received.onReceive = { [weak self] url in self?.captureArrived(url, origin: .airDrop) }
        nowPlaying.onChange = { [weak self] track, artwork in
            guard let self else { return }
            for surface in self.surfaces.values { surface.update(media: track, artwork: artwork) }
        }
        recording.ownCapture = { [weak self] in self?.ownCapture() ?? false }
        recording.onChange = { [weak self] _ in self?.pushActivity() }
        devices.onChange = { [weak self] _ in self?.pushActivity() }
        downloads.onChange = { [weak self] _ in self?.pushActivity() }
        authPrompts.onChange = { [weak self] showing in self?.authPrompt(showing) }
        downloads.onFinished = { [weak self] name in
            self?.showAlert(NotchNotice(kind: .info, text: name, style: .download))
        }
        trayStore.onChange = { [weak self] tray in
            guard let self else { return }
            for surface in self.surfaces.values { surface.update(tray: tray) }
        }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.leaveLockScreenSpace()
            self?.screenUnlocked()
        }
        calendar.onChange = { [weak self] agenda in
            guard let self else { return }
            for surface in self.surfaces.values { surface.update(agenda: agenda) }
        }
        volume.onDeviceChange = { [weak self] in self?.updateKeyHandles() }
        battery.onEvent = { [weak self] event, state in
            self?.showHUD(.battery(event, percent: state.percent))
        }
        keys.onKey = { [weak self] key, fine in self?.pressed(key, fine: fine) }
        applyFeatures()
        updateScreenshotWatcher()
        updateReceiveWatcher()
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.screenLocked() }
        hyprLog(.notice, .notch, "notch started on \(surfaces.count) screen(s)")
        if NotchOnboarding.shouldShow() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.onboardingDelay) { [weak self] in
                guard let self, self.isRunning, NotchOnboarding.shouldShow() else { return }
                self.showOnboarding()
            }
        }
    }

    func showOnboarding() {
        guard isRunning, let surface = surfaceUnderPointer() else { return }
        hyprLog(.notice, .notch, "onboarding shown")
        surface.showOnboarding()
    }

    var timerState: NotchTimerState? { timer }
    var trayItems: [URL] { trayStore.tray.items }

    func timer(_ command: NotchTimerCommand) {
        switch command {
        case .start(let seconds):
            setTimer(NotchTimerState(start: Date(), duration: seconds))
        case .add(let seconds):
            guard let timer else { return }
            setTimer(timer.adding(seconds))
        case .cancel:
            setTimer(nil)
        }
    }

    @discardableResult
    func addToTray(_ urls: [URL]) -> Int {
        let added = trayStore.add(urls)
        if added > 0 {
            showAlert(NotchNotice(kind: .info, text: added == 1 ? urls[0].lastPathComponent : "\(added) files",
                                  style: .tray))
        }
        return added
    }

    func tray(_ command: FileTrayCommand) {
        trayStore.perform(command)
    }

    func previewLock() {
        guard isRunning else { return }
        setLock(.locked)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.screenUnlocked(force: true) }
    }

    private func setTimer(_ next: NotchTimerState?) {
        timerEnd?.cancel()
        timerEnd = nil
        timer = next
        if let next {
            hyprLog(.notice, .notch, "timer: \(TimerDuration.describe(next.duration)), ends \(next.end)")
            let work = DispatchWorkItem { [weak self] in self?.timerFinished(next) }
            timerEnd = work
            DispatchQueue.main.asyncAfter(deadline: .now() + next.remaining(at: Date()), execute: work)
        } else {
            hyprLog(.notice, .notch, "timer: off")
        }
        for surface in surfaces.values { surface.update(timer: next) }
        pushActivity()
    }

    private func timerFinished(_ finished: NotchTimerState) {
        guard timer == finished else { return }
        setTimer(nil)
        NSSound(named: "Glass")?.play()
        NotchHaptics.play(.done)
        showAlert(NotchNotice(kind: .info, text: TimerDuration.describe(finished.duration) + " is up", style: .timer))
    }

    private func showAlert(_ notice: NotchNotice) {
        guard isRunning, let surface = surfaceUnderPointer() else { return }
        let shown = surface.showNotice(notice)
        hyprLog(.notice, .notch, "\(notice.title) \(shown ? "shown" : "not shown"): \(notice.text)")
    }

    private func setLock(_ phase: NotchLockPhase?) {
        lockClear?.cancel()
        lockClear = nil
        lock = phase
        for surface in surfaces.values { surface.update(lock: phase) }
        guard phase == .unlocked else { return }
        let work = DispatchWorkItem { [weak self] in self?.setLock(nil) }
        lockClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchLockPhase.unlockedShowsFor, execute: work)
    }

    private func screenUnlocked(force: Bool = false) {
        guard isRunning, lock == .locked || force else { return }
        setLock(.unlocked)
        NotchHaptics.play(.done)
    }

    func stop() {
        mainThreadOnly()
        guard isRunning else { return }
        isRunning = false
        screenshots.stop()
        received.stop()
        nowPlaying.stop()
        recording.stop()
        devices.stop()
        downloads.stop()
        authPrompts.stop()
        setTimer(nil)
        setLock(nil)
        LockScreenSpace.disengage()
        if let unlockObserver { DistributedNotificationCenter.default().removeObserver(unlockObserver) }
        unlockObserver = nil
        calendar.stop()
        volume.stop()
        battery.stop()
        keys.stop()
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver) }
        lockObserver = nil
        features = nil
        keyHandles = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for surface in surfaces.values { surface.close() }
        surfaces.removeAll()
        hyprLog(.notice, .notch, "notch stopped")
    }

    func noteChange() {
        guard isRunning else { return }
        updateReceiveWatcher()
        applyFeatures()
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesceDelay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.refreshContent()
        }
    }

    private var activities: [NotchActivity] {
        NotchActivity.stack(recordingSince: recording.since, devices: devices.tracker, timer: timer,
                            downloads: downloads.summary, features: (features ?? NotchFeatures()).activity)
    }

    private func pushActivity() {
        let activities = activities
        for surface in surfaces.values { surface.update(activities: activities) }
    }

    private func configureShelf(_ surface: NotchSurface, _ features: NotchFeatures) {
        surface.update(shelf: features.timer, tray: features.tray,
                       onTimer: { [weak self] command in self?.timer(command) },
                       onTray: { [weak self] command in self?.tray(command) })
    }

    private var dropModes: (airDrop: Bool, tray: Bool) {
        (airDrop: airDropEnabled(), tray: (features ?? NotchFeatures()).tray)
    }

    private func updateScreenshotWatcher() {
        if isRunning && showsScreenshots {
            screenshots.start()
        } else {
            screenshots.stop()
        }
    }

    private func applyFeatures() {
        let next = featureSource()
        guard next != features else { return }
        features = next
        if next.media { nowPlaying.start() } else { nowPlaying.stop() }
        if next.calendar { calendar.start() } else { calendar.stop() }
        if next.recording { recording.start() } else { recording.stop() }
        if next.watchesDevices { devices.start() } else { devices.stop() }
        if next.downloads { downloads.start() } else { downloads.stop() }
        if !next.timer, timer != nil { setTimer(nil) }
        if !next.lock { setLock(nil) }
        if next.lock { authPrompts.start() } else { authPrompts.stop() }
        NotchHaptics.enabled = next.haptics
        for surface in surfaces.values { configureShelf(surface, next) }
        pushActivity()
        if next.battery { battery.start() } else { battery.stop() }
        if next.volume { volume.start() } else { volume.stop() }
        if next.volume || next.brightness { keys.start() } else { keys.stop() }
        updateKeyHandles()
        for surface in surfaces.values { surface.update(panels: next.media, calendar: next.calendar) }
        hyprLog(.notice, .notch, "notch features: \(next.summary)")
    }

    private func updateKeyHandles() {
        let f = features ?? NotchFeatures()
        let next = MediaKeyTap.Handles(volume: f.volume && volume.canSet,
                                       brightness: f.brightness && BrightnessControl.level() != nil)
        guard next != keyHandles else { return }
        keyHandles = next
        keys.update(next)
        hyprLog(.notice, .notch, "notch handles volume keys: \(next.volume), brightness keys: \(next.brightness)")
    }

    private func pressed(_ key: MediaKey, fine: Bool) {
        switch key {
        case .volumeUp, .volumeDown:
            let up = key == .volumeUp
            if up, volume.muted { volume.set(muted: false) }
            volume.set(level: LevelStep.step(volume.level, up: up, fine: fine))
            showHUD(.volume(level: volume.level, muted: volume.muted))
        case .mute:
            volume.set(muted: !volume.muted)
            showHUD(.volume(level: volume.level, muted: volume.muted))
        case .brightnessUp, .brightnessDown:
            guard let level = BrightnessControl.level() else { return }
            _ = BrightnessControl.set(LevelStep.step(level, up: key == .brightnessUp, fine: fine))
            showHUD(.brightness(level: BrightnessControl.level() ?? level))
        }
    }

    func toggleOpen() {
        guard isRunning else { return }
        let surface = surfaceUnderPointer()
        hyprLog(.notice, .notch, "notch toggled by key on \(surface == nil ? "no screen" : "the pointer's screen")")
        surface?.toggleOpen()
    }

    func showNotice(_ kind: ConfigNoticeController.Kind, _ text: String) -> Bool {
        guard isRunning, let surface = surfaceUnderPointer() else { return false }
        let shown = surface.showNotice(NotchNotice(kind: kind, text: text))
        hyprLog(.notice, .notch, "\(kind) \(shown ? "shown in the notch" : "left to the banner"): \(text)")
        return shown
    }

    private func leaveLockScreenSpace() {
        guard LockScreenSpace.engaged else { return }
        LockScreenSpace.disengage()
        guard isRunning else { return }
        for surface in surfaces.values { surface.close() }
        surfaces.removeAll()
        rebuildSurfaces()
        hyprLog(.notice, .notch, "unlocked: notch panels rebuilt on the ordinary Spaces")
    }

    private func authPrompt(_ showing: Bool) {
        guard isRunning else { return }
        if showing {
            guard lock != .locked else { return }
            lockFromPrompt = true
            setLock(.locked)
        } else if lockFromPrompt {
            lockFromPrompt = false
            if lock == .locked { setLock(nil) }
        }
    }

    private func screenLocked() {
        lockFromPrompt = false
        if (features ?? NotchFeatures()).lock { setLock(.locked) }
        LockScreenSpace.engage(surfaces.values.flatMap(\.lockScreenWindows))
        for delay in [0.5, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning else { return }
                for (id, surface) in self.surfaces {
                    for window in surface.lockScreenWindows {
                        hyprLog(.notice, .notch, "locked +\(delay)s display \(id): \(LockScreenSpace.describe(window))")
                    }
                }
            }
        }
    }

    private func showHUD(_ hud: NotchHUD) {
        surfaceUnderPointer()?.showHUD(hud)
    }


    private func updateReceiveWatcher() {
        if isRunning && airDropEnabled() {
            received.start()
        } else {
            received.stop()
        }
    }

    private func captureArrived(_ url: URL, origin: NotchCapture.Origin) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var capture = NotchCapture.load(url, origin: origin)
            if capture == nil {
                Thread.sleep(forTimeInterval: 0.3)
                capture = NotchCapture.load(url, origin: origin)
            }
            DispatchQueue.main.async {
                guard let self, self.isRunning else { return }
                guard origin == .airDrop ? self.airDropEnabled() : self.showsScreenshots else { return }
                guard let capture else {
                    hyprLog(.notice, .notch, "\(origin == .airDrop ? "AirDrop file" : "screenshot") \(url.lastPathComponent) could not be read")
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
                                           dropModes: { [weak self] in self?.dropModes ?? (false, false) }) { [weak self] command in
                    self?.nowPlaying.send(command)
                }
                surface.onTrayDrop = { [weak self] urls in self?.addToTray(urls) ?? 0 }
                surface.onOnboardingDone = {
                    NotchOnboarding.markDone()
                    hyprLog(.notice, .notch, "onboarding finished")
                }
                surface.update(timer: timer)
                surface.update(tray: trayStore.tray)
                surface.update(lock: lock)
                configureShelf(surface, features ?? NotchFeatures())
                surface.update(media: nowPlaying.track, artwork: nowPlaying.artwork)
                surface.update(agenda: calendar.agenda)
                surface.update(activities: activities)
                if let features { surface.update(panels: features.media, calendar: features.calendar) }
                surface.onOpened = { [weak self] in
                    self?.calendar.noteOpened()
                    self?.trayStore.refresh()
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
        updateKeyHandles()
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
        fileDrag.mouseUp(change: NSPasteboard(name: .drag).changeCount)
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        let downs: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.pointerMoved()
            if event.type == .leftMouseDragged { self?.fileDragMoved() }
        }) {
            monitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: downs, handler: { [weak self] _ in self?.mouseDown() }) {
            monitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            self?.fileDrag.mouseUp(change: NSPasteboard(name: .drag).changeCount)
        }) {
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

    private func fileDragMoved() {
        let board = NSPasteboard(name: .drag)
        let count = fileDrag.files(change: board.changeCount) { NotchAirDrop.fileURLs(on: board).count }
        guard count > 0 else { return }
        let point = NSEvent.mouseLocation
        for surface in surfaces.values { surface.fileDragMoved(to: point, count: count) }
    }

    private func mouseDown() {
        let point = NSEvent.mouseLocation
        for surface in surfaces.values { surface.mouseDown(at: point) }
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
