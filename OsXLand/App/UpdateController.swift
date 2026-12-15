#if !OSXLAND_DEBUG_VARIANT
import Cocoa
import Sparkle
import SwiftUI

final class UpdateController: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = UpdateController()

    private var controller: SPUStandardUpdaterController!
    private let state = UpdateState.shared
    let channel = UpdateChannel.shared
    private var installNow: (() -> Void)?
    private var idleTimer: Timer?
    private var lastWait: IdleInstallPolicy.Wait?
    var windowManager: () -> WindowManager? = { nil }
    @Published private(set) var canCheckForUpdates = true
    private var canCheckObservation: NSKeyValueObservation?

    var updater: SPUUpdater { controller.updater }

    private override init() {
        super.init()
        channel.adoptBetaBuild()
        controller = SPUStandardUpdaterController(
            startingUpdater: !RuntimeVariant.updatesManagedExternally,
            updaterDelegate: self, userDriverDelegate: self)
        channel.onChange = { [weak self] in self?.channelChanged() }
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            DispatchQueue.main.async { self?.canCheckForUpdates = updater.canCheckForUpdates }
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            center.addObserver(self, selector: #selector(windowCameForward(_:)), name: name, object: nil)
        }
        #if DEBUG
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(activateFromTest), name: Self.testActivateNotification, object: nil)
        #endif
    }

    var checksAutomatically: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); updater.automaticallyChecksForUpdates = newValue }
    }

    var installsAutomatically: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set { objectWillChange.send(); updater.automaticallyDownloadsUpdates = newValue }
    }

    private func channelChanged() {
        guard !RuntimeVariant.updatesManagedExternally else { return }
        updater.resetUpdateCycle()
    }

    func activate() {
        if let installNow {
            hyprLog(.notice, .lifecycle, "update: installing now, asked from the menu or Settings")
            installNow()
            return
        }
        checkForUpdates()
    }

    func checkForUpdates() {
        updater.checkForUpdates()
        bringWindowsForward()
    }

    #if DEBUG
    static let testActivateNotification = Notification.Name("com.jhayonline.OsXLand.test.activateUpdate")
    @objc private func activateFromTest() { activate() }
    #endif

    @objc private func windowCameForward(_ note: Notification) {
        guard let window = note.object as? NSWindow, UpdateWindows.isUpdateWindow(window) else { return }
        UpdateWindows.float(window, bringForward: false)
    }

    private func bringWindowsForward() {
        for delay in [0, 0.15, 0.5, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let found = UpdateWindows.floatAll(in: NSApp.windows, bringForward: true)
                if found > 0, !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            }
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        let iconShown = MenuBarStyle.stored != .hidden
        return immediateFocus || !iconShown
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if handleShowingUpdate {
            bringWindowsForward()
        } else {
            hyprLog(.notice, .lifecycle, "update: \(update.displayVersionString) found by a scheduled check, shown in the menu bar")
            self.state.notice = .available(version: update.displayVersionString)
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        if case .available = state.notice { state.notice = nil }
    }

    func standardUserDriverWillFinishUpdateSession() {
        if case .available = state.notice { state.notice = nil }
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        channel.allowedChannels
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        hyprLog(.notice, .lifecycle, "update: found \(item.displayVersionString) (\(item.versionString)) on \(item.channel ?? "stable"), beta updates \(channel.getsBetaUpdates ? "on" : "off")")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        hyprLog(.notice, .lifecycle, "update: none found, beta updates \(channel.getsBetaUpdates ? "on" : "off")")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        hyprLog(.notice, .lifecycle, "update: \(item.displayVersionString) downloaded, waiting for an idle Mac or a quit")
        installNow = immediateInstallHandler
        state.notice = .ready(version: item.displayVersionString)
        startIdleWatch()
        return true
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        idleTimer?.invalidate()
        windowManager()?.saveRelaunchHandoff()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        RelaunchHandoffStore.shared.discard()
        guard installNow != nil else { return }
        hyprLog(.notice, .lifecycle, "update: aborted with the download pending: \(error.localizedDescription)")
        installNow = nil
        idleTimer?.invalidate()
        state.notice = nil
    }

    private func startIdleWatch() {
        idleTimer?.invalidate()
        lastWait = nil
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.checkIdle() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func checkIdle() {
        guard let installNow, installsAutomatically else { return }
        let conditions = IdleInstallConditions.current(
            fullscreenInFront: windowManager()?.isFullscreenAppInFront() ?? false)
        if let wait = IdleInstallPolicy.wait(conditions, threshold: IdleInstallPolicy.threshold()) {
            if wait != lastWait, wait != .inUse {
                hyprLog(.notice, .lifecycle, "update: idle install waits, \(wait.rawValue)")
            }
            lastWait = wait
            return
        }
        hyprLog(.notice, .lifecycle, "update: installing, the Mac has been idle \(Int(conditions.idleSeconds))s")
        idleTimer?.invalidate()
        installNow()
    }
}

private struct UpdateControllerKey: EnvironmentKey {
    static let defaultValue: UpdateController? = nil
}

extension EnvironmentValues {
    var updateController: UpdateController? {
        get { self[UpdateControllerKey.self] }
        set { self[UpdateControllerKey.self] = newValue }
    }
}
#endif
