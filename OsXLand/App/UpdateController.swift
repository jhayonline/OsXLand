#if !OSXLAND_DEBUG_VARIANT
import Cocoa
import Sparkle

final class UpdateController: NSObject, SPUUpdaterDelegate {
    static let shared = UpdateController()

    #if DEBUG
    static let checksOnSchedule = false
    #else
    static let checksOnSchedule = true
    #endif

    private var updater: SPUUpdater!
    private let driver = SilentUpdateDriver()
    let channel = UpdateChannel.shared
    private let notice = ConfigNoticeController()
    private var installNow: (() -> Void)?
    private var readyVersion: String?
    private var idleTimer: Timer?
    private var lastWait: IdleInstallPolicy.Wait?
    private var pendingReply: ((ControlReply) -> Void)?
    private var installWhenReady = false
    var windowManager: () -> WindowManager? = { nil }

    private override init() {
        super.init()
        channel.adoptBetaBuild()
        driver.controller = self
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        channel.onChange = { [weak self] in self?.channelChanged() }
        guard !RuntimeVariant.updatesManagedExternally else { return }
        updater.automaticallyChecksForUpdates = Self.checksOnSchedule
        updater.automaticallyDownloadsUpdates = Self.checksOnSchedule
        do {
            try updater.start()
        } catch {
            hyprLog(.notice, .lifecycle, "update: could not start: \(error.localizedDescription)")
        }
    }

    private func channelChanged() {
        guard !RuntimeVariant.updatesManagedExternally else { return }
        updater.resetUpdateCycle()
    }

    func update(reply: @escaping (ControlReply) -> Void) {
        if RuntimeVariant.updatesManagedExternally { return reply(.failure(UpdateMessages.managedElsewhere)) }
        if let installNow, let version = readyVersion {
            hyprLog(.notice, .lifecycle, "update: installing \(version) now, asked by osxlandctl")
            reply(.success(UpdateMessages.installing(version)))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { installNow() }
            return
        }
        guard pendingReply == nil, updater.canCheckForUpdates else { return reply(.failure(UpdateMessages.busy)) }
        hyprLog(.notice, .lifecycle, "update: checking, asked by osxlandctl")
        pendingReply = reply
        updater.checkForUpdates()
    }

    private func answer(_ reply: ControlReply) {
        pendingReply?(reply)
        pendingReply = nil
    }

    fileprivate func found(_ item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = item.displayVersionString
        if item.isInformationOnlyUpdate {
            hyprLog(.notice, .lifecycle, "update: \(version) is information only")
            answer(.failure(UpdateMessages.informationOnly(version, item.infoURL)))
            return reply(.dismiss)
        }
        hyprLog(.notice, .lifecycle, "update: \(version) found, \(state.userInitiated ? "asked for" : "scheduled"), stage \(state.stage.rawValue)")
        if state.userInitiated { answer(.success(UpdateMessages.found(version))) }
        installWhenReady = state.userInitiated
        readyVersion = version
        reply(.install)
    }

    fileprivate func readyToInstall(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = readyVersion ?? "update"
        if installWhenReady {
            installWhenReady = false
            hyprLog(.notice, .lifecycle, "update: \(version) installing, as asked")
            return reply(.install)
        }
        holdForIdle(version: version) { reply(.install) }
    }

    fileprivate func notFound() {
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        answer(.success(UpdateMessages.upToDate(current)))
    }

    fileprivate func failed(_ error: Error) {
        hyprLog(.notice, .lifecycle, "update: error: \(error.localizedDescription)")
        answer(.failure("update failed: \(error.localizedDescription)"))
    }

    fileprivate func sessionEnded() {
        installWhenReady = false
        if pendingReply != nil { answer(.success("no update to install")) }
    }

    private func holdForIdle(version: String, install: @escaping () -> Void) {
        hyprLog(.notice, .lifecycle, "update: \(version) downloaded, waiting for an idle Mac, a quit or osxlandctl update")
        installNow = install
        readyVersion = version
        notice.show(.info, UpdateMessages.ready(version))
        startIdleWatch()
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
        holdForIdle(version: item.displayVersionString, install: immediateInstallHandler)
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
        readyVersion = nil
        idleTimer?.invalidate()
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
        guard let installNow else { return }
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

private final class SilentUpdateDriver: NSObject, SPUUserDriver {
    weak var controller: UpdateController?

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let controller else { return reply(.dismiss) }
        controller.found(appcastItem, state: state, reply: reply)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        controller?.notFound()
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        controller?.failed(error)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {}

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}

    func showDownloadDidReceiveData(ofLength length: UInt64) {}

    func showDownloadDidStartExtractingUpdate() {}

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let controller else { return reply(.dismiss) }
        controller.readyToInstall(reply)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {}

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        controller?.sessionEnded()
    }
}
#endif
