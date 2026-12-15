import Cocoa

class AppDelegate: NSObject, NSApplicationDelegate {
    var windowManager: WindowManager?
    private var whatsNewController: WhatsNewWindowController?
    private var stage: StageSession?
    private var permissionPollTimer: Timer?
    private var diagnosticOnly = false
    private var dockIconObserver: NSObjectProtocol?
    private var terminateSignalSource: DispatchSourceSignal?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    static func activationPolicy(showDockIcon: Bool) -> NSApplication.ActivationPolicy {
        showDockIcon ? .regular : .accessory
    }

    private func installDockIconPolicy() {
        applyDockIconPolicy()
        dockIconObserver = NotificationCenter.default.addObserver(
            forName: .osXLandDockIconChanged, object: nil, queue: .main) { [weak self] _ in
                self?.applyDockIconPolicy()
                NSApp.activate(ignoringOtherApps: true)
            }
    }

    private func applyDockIconPolicy() {
        let showDockIcon = RuntimeVariant.inheritedBool(forKey: UserConfig.showDockIconKey)
        let wanted = Self.activationPolicy(showDockIcon: showDockIcon)
        let current = NSApp.activationPolicy()
        guard current != wanted else { return }
        hyprLog(.debug, .lifecycle, "activation policy \(current.rawValue) → \(wanted.rawValue) showDockIcon=\(showDockIcon)")
        NSApp.setActivationPolicy(wanted)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !SettingsWindow.show() {
            hyprLog(.notice, .lifecycle, "reopen: no settings opener captured yet")
        }
        return false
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
        installDockIconPolicy()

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

        if AXIsProcessTrusted() {
            startAfterPermissionGranted()
        } else {
            showAccessStage()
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

    private func startAfterPermissionGranted() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        PauseLessonModel.resumeOwnedPause(config: UserConfig.shared)
        XenithConfigCoordinator.shared.start(config: UserConfig.shared)
        KeyRemapper.applySuperKey(UserConfig.shared.superKey, enabled: UserConfig.shared.enabled)
        startWindowManager()
    }

    private func showAccessStage() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard AXIsProcessTrusted() else { return }
            hyprLog(.notice, .lifecycle, "AX permission granted — starting")
            self?.permissionPollTimer?.invalidate()
            self?.permissionPollTimer = nil
            self?.startAfterPermissionGranted()
            self?.stage?.noteAccessGranted()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer

        if alreadyOnboarded {
            presentStage(.accessOnly())
        } else {
            presentStage(.onboarding(accessGranted: false, practiceHost: practiceHost))
        }
    }

    func startWindowManager() {
        let config = UserConfig.shared
        windowManager = WindowManager(config: config)
        #if !OSXLAND_DEBUG_VARIANT
        UpdateController.shared.windowManager = { [weak self] in self?.windowManager }
        #endif
        windowManager?.keybindOverlay.onShowTutorial = { [weak self] in
            self?.showTutorial()
        }
        windowManager?.holdsNotices = { [weak self] in self?.stage?.isShowing == true }
        ScreenRecordingAccess.shared.reopenApp = { [weak self] in self?.reopen() }
        PracticeSession.removeRules(bundleID: PracticeSession.helperBundleID, from: config)
        windowManager?.discardTutorialDesk()
        if config.enabled {
            windowManager?.start()
        }
        checkFirstLaunchOrUpdate()
    }

    private lazy var alreadyOnboarded: Bool = RuntimeVariant.alreadyOnboarded(
        hasSeenOnboarding: RuntimeVariant.inheritedBool(forKey: "hasSeenOnboarding"),
        lastVersion: UserDefaults.standard.string(forKey: "lastSeenVersion"),
        hadConfigFile: UserConfig.shared.hadConfigFileAtLoad)

    private func checkFirstLaunchOrUpdate() {
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let mode = Self.forcesOnboarding ? .onboarding : Self.forcesWhatsNew ? .whatsNew : RuntimeVariant.shouldShowWelcome(
            alreadyOnboarded: alreadyOnboarded,
            lastVersion: UserDefaults.standard.string(forKey: "lastSeenVersion"),
            currentVersion: currentVersion)

        if let mode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.present(mode)
            }
        }
        if mode != .onboarding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.windowManager?.checkSwipeConflicts()
            }
        } else if UserDefaults.standard.bool(forKey: Self.tutorialAfterReopenKey) {
            UserDefaults.standard.removeObject(forKey: Self.tutorialAfterReopenKey)
            showTutorialOnceSettled()
        }
        UserDefaults.standard.set(true, forKey: "hasSeenOnboarding")
        UserDefaults.standard.set(currentVersion, forKey: "lastSeenVersion")
    }

    private static var forcesOnboarding: Bool {
        #if OSXLAND_DEBUG_VARIANT
        return CommandLine.arguments.contains("--force-onboarding")
        #else
        return false
        #endif
    }

    private static var forcesWhatsNew: Bool {
        #if OSXLAND_DEBUG_VARIANT
        return CommandLine.arguments.contains("--force-whats-new")
        #else
        return false
        #endif
    }

    private func present(_ mode: WelcomeMode) {
        switch mode {
        case .onboarding:
            presentStage(.onboarding(accessGranted: true, practiceHost: practiceHost))
        case .whatsNew:
            whatsNewController?.dismiss()
            let controller = WhatsNewWindowController()
            whatsNewController = controller
            controller.show()
        }
    }

    private func showTutorialOnceSettled(waited: TimeInterval = 0) {
        let settled = windowManager?.hasSettledAfterLaunch == true || !UserConfig.shared.enabled
        guard settled || waited >= 10 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.showTutorialOnceSettled(waited: waited + 0.25)
            }
            return
        }
        hyprLog(.notice, .lifecycle, "tutorial after reopen: opening, \(settled ? "settled" : "gave up waiting") after \(waited) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showTutorial() }
    }

    static let tutorialAfterReopenKey = "openTutorialAfterReopen"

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

    func showTutorial() {
        hyprLog(.debug, .lifecycle, "tutorial requested")
        presentStage(.tutorial(practiceHost: practiceHost, resume: TutorialResume.load()))
    }

    private var practiceHost: PracticeHost { LatePracticeHost { [weak self] in self?.windowManager } }

    private func presentStage(_ session: StageSession) {
        guard stage?.isShowing != true else { return }
        whatsNewController?.dismiss()
        session.onTutorialStart = { [weak self] in self?.windowManager?.snapshotDeskForTutorial() }
        session.onClose = { [weak self, weak session] in
            if session?.tutorialStarted == true { self?.windowManager?.restoreDeskAfterTutorial() }
            self?.stage = nil
            self?.windowManager?.checkSwipeConflicts()
        }
        session.onQuit = { [weak self] in
            self?.permissionPollTimer?.invalidate()
            self?.permissionPollTimer = nil
            NSApp.terminate(nil)
        }
        stage = session
        session.show()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        windowManager?.checkSwipeConflicts()
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !diagnosticOnly else { return }
        stage?.noteLeaving()
        stage?.cleanUp()
        if stage?.tutorialStarted == true { windowManager?.restoreDeskAfterTutorial() }
        windowManager?.stop(keepPauseShortcut: false)
        KeyRemapper.restoreCapsLock()
    }
}
