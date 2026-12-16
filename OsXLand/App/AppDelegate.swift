import Cocoa

class AppDelegate: NSObject, NSApplicationDelegate {
    var windowManager: WindowManager?
    private var statusToggle: StatusToggle?
    private var permissionPollTimer: Timer?
    private var diagnosticOnly = false
    private var terminateSignalSource: DispatchSourceSignal?
    private let accessNotice = ConfigNoticeController()
    private var controlServer: ControlServer?
    private let updateNotice = ConfigNoticeController()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        guard let url = URL(string: text), let command = ExternalCommand.parse(url) else {
            hyprLog(.notice, .lifecycle, "osxland:// link not understood: \(text.prefix(200))")
            return
        }
        windowManager?.handleExternalURL(command)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        hyprLog(.debug, .lifecycle, "bundle: \(Bundle.main.bundleIdentifier ?? "?")")
        hyprLog(.debug, .lifecycle, "AXIsProcessTrusted=\(AXIsProcessTrusted())")
        hyprLog(.debug, .lifecycle, "Input Monitoring access=\(PhysicalKeyMonitor.accessDescription)")

        #if OSXLAND_DEBUG_VARIANT
        if CommandLine.arguments.contains("--request-accessibility") {
            diagnosticOnly = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            let trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
            print("OsXLand accessibility request trusted=\(trusted) bundle=\(Bundle.main.bundleIdentifier ?? "?")")
            fflush(stdout)
            NSApp.terminate(nil)
            return
        }

        if CommandLine.arguments.contains("--check-input-monitoring") {
            diagnosticOnly = true
            print("OsXLand input monitoring access=\(PhysicalKeyMonitor.accessDescription) bundle=\(Bundle.main.bundleIdentifier ?? "?")")
            fflush(stdout)
            NSApp.terminate(nil)
            return
        }

        if CommandLine.arguments.contains("--check-accessibility") {
            diagnosticOnly = true
            let trusted = AXIsProcessTrusted()
            print("OsXLand accessibility trusted=\(trusted) bundle=\(Bundle.main.bundleIdentifier ?? "?")")
            fflush(stdout)
            NSApp.terminate(nil)
            return
        }
        #endif

        #if DEBUG
        if OverlayPreview.isRequested {
            diagnosticOnly = true
            OverlayPreview.run()
            return
        }
        #endif

        #if DEBUG
        if let probe = ProbeFrameArguments.parse(CommandLine.arguments) {
            switch probe {
            case let .success(arguments):
                ProbeFrame.run(arguments)
            case let .failure(reason):
                print("OsXLand --probe-frame: \(reason)")
                fflush(stdout)
                exit(1)
            }
        }
        #endif

        quitCleanlyOnSIGTERM()
        startControlServer()

        statusToggle = StatusToggle(config: UserConfig.shared)

        if AXIsProcessTrusted() {
            startAfterPermissionGranted()
        } else {
            waitForAccessibility()
        }
    }

    private func quitCleanlyOnSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            hyprLog(.notice, .lifecycle, "SIGTERM — quitting")
            NSApp.terminate(nil)
        }
        source.resume()
        terminateSignalSource = source
    }

    private func startControlServer() {
        guard !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("XCTest") }) else { return }
        let server = ControlServer { [weak self] request, reply in
            guard let self else { return reply(.failure("OsXLand is quitting")) }
            self.handleControl(request, reply: reply)
        }
        server.start()
        controlServer = server
    }

    private func handleControl(_ request: ControlRequest, reply: @escaping (ControlReply) -> Void) {
        let command: ControlCommand
        switch ControlCommand.parse(request.args, scratchpads: UserConfig.shared.scratchpads) {
        case .success(let parsed): command = parsed
        case .failure(let error): return reply(.failure(error.message))
        }
        let coordinator = XenithConfigCoordinator.shared
        let directory = (coordinator.configDirectory.path as NSString).abbreviatingWithTildeInPath
        switch command {
        case .help:
            reply(.success(ControlProtocol.usage))
        case .version:
            reply(.success(ControlReports.version(Bundle.main.infoDictionary ?? [:],
                                                  bundleID: Bundle.main.bundleIdentifier ?? "?")))
        case .status:
            reply(ControlReports.status(.init(
                tiling: UserConfig.shared.enabled, accessibility: AXIsProcessTrusted(),
                config: coordinator.lastOutcome, configDirectory: directory,
                xenith: XenithConfigLoader.xenithExecutable()?.path,
                commandLineTools: FileManager.default.isExecutableFile(atPath: "/Library/Developer/CommandLineTools/usr/bin/cc")
                    || FileManager.default.isExecutableFile(atPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/cc"),
                updates: UpdateMessages.statusLine(beta: UpdateChannel.shared.getsBetaUpdates,
                                                   managedElsewhere: RuntimeVariant.updatesManagedExternally,
                                                   debugBuild: RuntimeVariant.isDebugApp,
                                                   onSchedule: Self.updatesOnSchedule))))
        case .reload:
            guard AXIsProcessTrusted() else { return reply(.failure(Self.accessMessage)) }
            coordinator.reload { reply(ControlReports.reload($0, directory: directory)) }
        case .update:
            #if OSXLAND_DEBUG_VARIANT
            reply(.failure(UpdateMessages.debugBuild))
            #else
            UpdateController.shared.update(reply: reply)
            #endif
        case .timer(let request):
            reply(handleTimer(request))
        case .tray(let request):
            reply(handleTray(request))
        case .preview(let preview):
            guard let notch = windowManager?.notch, notch.isRunning else { return reply(.failure("the notch is off")) }
            switch preview {
            case .lock: notch.previewLock()
            case .onboarding: notch.showOnboarding()
            }
            reply(.success("showing \(preview.rawValue) in the notch"))
        case .restart:
            reply(.success("restarting OsXLand"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.reopen() }
        case .dispatch(let action):
            guard let windowManager else { return reply(.failure(Self.accessMessage)) }
            reply(windowManager.handleControlAction(action))
        case .query(let query):
            guard let windowManager else { return reply(.failure(Self.accessMessage)) }
            reply(ControlQueries.reply(query, snapshot: windowManager.controlSnapshot(), json: request.json))
        }
    }

    private func startAfterPermissionGranted() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        announceInstalledUpdate()
        XenithConfigCoordinator.shared.start(config: UserConfig.shared)
        KeyRemapper.applySuperKey(UserConfig.shared.superKey, enabled: UserConfig.shared.enabled)
        startWindowManager()
    }

    #if OSXLAND_DEBUG_VARIANT
    static let updatesOnSchedule = false
    #else
    static var updatesOnSchedule: Bool { UpdateController.checksOnSchedule }
    #endif

    private func handleTimer(_ request: ControlCommand.TimerRequest) -> ControlReply {
        guard let notch = windowManager?.notch, notch.isRunning else { return .failure("the notch is off") }
        let time = DateFormatter()
        time.timeStyle = .short
        switch request {
        case .start(let seconds):
            notch.timer(.start(seconds))
        case .add(let seconds):
            guard notch.timerState != nil else { return .failure("no timer is running") }
            notch.timer(.add(seconds))
        case .cancel:
            guard notch.timerState != nil else { return .failure("no timer is running") }
            notch.timer(.cancel)
            return .success("timer stopped")
        case .status:
            break
        }
        guard let timer = notch.timerState else { return .success("no timer") }
        return .success("timer: \(timer.clockText(at: Date())) left of \(TimerDuration.describe(timer.duration)), "
                        + "ends at \(time.string(from: timer.end))")
    }

    private func handleTray(_ request: ControlCommand.TrayRequest) -> ControlReply {
        guard let notch = windowManager?.notch, notch.isRunning else { return .failure("the notch is off") }
        switch request {
        case .list:
            let items = notch.trayItems
            return .success(items.isEmpty ? "the tray is empty" : items.map(\.path).joined(separator: "\n"))
        case .clear:
            notch.tray(.clear)
            return .success("tray cleared")
        case .add(let paths):
            let missing = paths.filter { !FileManager.default.fileExists(atPath: $0) }
            guard missing.isEmpty else { return .failure("no such file: " + missing.joined(separator: ", ")) }
            let added = notch.addToTray(paths.map { URL(fileURLWithPath: $0) })
            return .success(added == 1 ? "added 1 file to the tray" : "added \(added) files to the tray")
        }
    }

    private func announceInstalledUpdate() {
        guard let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let updated = UpdateLaunchMemory.updatedVersion(current: current) else { return }
        hyprLog(.notice, .lifecycle, "update: now running \(updated)")
        updateNotice.show(.info, UpdateMessages.installed(updated))
    }

    static let accessMessage = "OsXLand needs Accessibility: System Settings → Privacy & Security → Accessibility"

    private func waitForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        accessNotice.show(.warning, Self.accessMessage)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard AXIsProcessTrusted() else { return }
            hyprLog(.notice, .lifecycle, "AX permission granted — starting")
            self?.permissionPollTimer?.invalidate()
            self?.permissionPollTimer = nil
            self?.accessNotice.close()
            self?.startAfterPermissionGranted()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer
    }

    func startWindowManager() {
        let config = UserConfig.shared
        windowManager = WindowManager(config: config)
        #if !OSXLAND_DEBUG_VARIANT
        UpdateController.shared.windowManager = { [weak self] in self?.windowManager }
        #endif
        ScreenRecordingAccess.shared.reopenApp = { [weak self] in self?.reopen() }
        if config.enabled {
            windowManager?.start()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.windowManager?.checkSwipeConflicts()
        }
    }

    func reopen() {
        windowManager?.saveRelaunchHandoff()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$2\"",
                             "reopen", "\(getpid())", Bundle.main.bundlePath]
        do {
            try process.run()
        } catch {
            hyprLog(.warning, .lifecycle, "reopen: could not start the relaunch shell: \(error)")
            return
        }
        hyprLog(.notice, .lifecycle, "reopen: quitting, \(Bundle.main.bundlePath) opens once this copy is gone")
        NSApp.terminate(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        windowManager?.checkSwipeConflicts()
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !diagnosticOnly else { return }
        controlServer?.stop()
        windowManager?.stop(keepPauseShortcut: false)
        KeyRemapper.restoreCapsLock()
    }
}
