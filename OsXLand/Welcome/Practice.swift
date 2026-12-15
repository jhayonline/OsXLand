import AppKit

struct PracticeWindowState: Equatable {
    let number: Int
    let workspace: Int?
    let floating: Bool
}

protocol PracticeHost: AnyObject {
    func currentWorkspace() -> Int?
    func emptyWorkspaces() -> [Int]
    func switchToWorkspace(_ number: Int)
    func tileCapacity(of workspace: Int) -> Int
    func practiceWindows(pid: pid_t) -> [PracticeWindowState]
    func floatPracticeWindow(pid: pid_t, number: Int) -> Bool
    func keybindSearchText() -> String
    func removeRules(bundleID: String)
    func setBottomInset(_ inset: CGFloat?, workspace: Int)
    func preselectTileRule(for bundleID: String?)
    func closeOsXLandPanels()
}

extension PracticeHost {
    func practiceWindows(pid: pid_t) -> [PracticeWindowState] { [] }
    func floatPracticeWindow(pid: pid_t, number: Int) -> Bool { false }
    func keybindSearchText() -> String { "" }
    func removeRules(bundleID: String) {}
    func setBottomInset(_ inset: CGFloat?, workspace: Int) {}
    func preselectTileRule(for bundleID: String?) {}
    func closeOsXLandPanels() {}
}

final class WindowManagerPracticeHost: PracticeHost {
    private weak var windowManager: WindowManager?

    init(_ windowManager: WindowManager?) {
        self.windowManager = windowManager
    }

    func currentWorkspace() -> Int? {
        guard let wm = windowManager, let workspaces = wm.workspaceManager,
              let screen = wm.displayManager.screenUnderCursor() else { return nil }
        return workspaces.workspaceForScreen(screen)
    }

    func emptyWorkspaces() -> [Int] {
        guard let wm = windowManager, let workspaces = wm.workspaceManager, let current = currentWorkspace(),
              let screen = wm.displayManager.screenUnderCursor() else { return [] }
        return workspaces.emptyWorkspaces(after: current, on: screen)
    }

    func switchToWorkspace(_ number: Int) {
        windowManager?.handleAction(.switchWorkspace(number))
    }

    func tileCapacity(of workspace: Int) -> Int {
        guard let wm = windowManager, let workspaces = wm.workspaceManager,
              let screen = workspaces.homeScreenForWorkspace(workspace),
              !workspaces.isMonitorDisabled(screen) else { return 0 }
        return RetileAllPlanner.workspaceCapacity(maxDepth: wm.tilingEngine.maxDepth(for: screen))
    }

    func practiceWindows(pid: pid_t) -> [PracticeWindowState] {
        guard let wm = windowManager, let workspaces = wm.workspaceManager else { return [] }
        let found = wm.stateCache.cachedWindows.values.filter { $0.ownerPID == pid }
        if found.isEmpty { hyprLog(.debug, .lifecycle, "tutorial practice: no cached windows for pid \(pid)") }
        return found.compactMap { window in
            guard window.ownerPID == pid, let number = Self.number(of: window) else { return nil }
            return PracticeWindowState(number: number,
                                       workspace: workspaces.workspaceFor(window.windowID),
                                       floating: wm.stateCache.floatingWindowIDs.contains(window.windowID))
        }
    }

    func floatPracticeWindow(pid: pid_t, number: Int) -> Bool {
        guard let wm = windowManager, let workspaces = wm.workspaceManager,
              let window = wm.stateCache.cachedWindows.values.first(where: {
                  $0.ownerPID == pid && Self.number(of: $0) == number }),
              !wm.stateCache.floatingWindowIDs.contains(window.windowID),
              let workspace = workspaces.workspaceFor(window.windowID),
              let screen = workspaces.homeScreenForWorkspace(workspace) else { return false }
        wm.floatingController.toggle(window, on: screen, in: workspace)
        return true
    }

    func keybindSearchText() -> String {
        windowManager?.keybindOverlay.isShowing == true ? windowManager?.keybindOverlay.searchText ?? "" : ""
    }

    func removeRules(bundleID: String) {
        PracticeSession.removeRules(bundleID: bundleID, from: UserConfig.shared)
    }

    func setBottomInset(_ inset: CGFloat?, workspace: Int) {
        windowManager?.setTutorialBottomInset(inset, workspace: workspace)
    }

    func preselectTileRule(for bundleID: String?) {
        windowManager?.windowRulesOverlay.preselectsTileFor = bundleID
    }

    func closeOsXLandPanels() {
        windowManager?.closeOwnPanels()
    }

    private static func number(of window: HyprWindow) -> Int? {
        guard let title = window.title, title.hasPrefix("Practice ") else { return nil }
        return Int(title.dropFirst("Practice ".count))
    }
}

final class LatePracticeHost: PracticeHost {
    private let windowManager: () -> WindowManager?

    init(_ windowManager: @escaping () -> WindowManager?) {
        self.windowManager = windowManager
    }

    private var host: WindowManagerPracticeHost { WindowManagerPracticeHost(windowManager()) }
    func currentWorkspace() -> Int? { host.currentWorkspace() }
    func emptyWorkspaces() -> [Int] { host.emptyWorkspaces() }
    func switchToWorkspace(_ number: Int) { host.switchToWorkspace(number) }
    func tileCapacity(of workspace: Int) -> Int { host.tileCapacity(of: workspace) }
    func practiceWindows(pid: pid_t) -> [PracticeWindowState] { host.practiceWindows(pid: pid) }
    func floatPracticeWindow(pid: pid_t, number: Int) -> Bool { host.floatPracticeWindow(pid: pid, number: number) }
    func keybindSearchText() -> String { host.keybindSearchText() }
    func removeRules(bundleID: String) { host.removeRules(bundleID: bundleID) }
    func setBottomInset(_ inset: CGFloat?, workspace: Int) { host.setBottomInset(inset, workspace: workspace) }
    func preselectTileRule(for bundleID: String?) { host.preselectTileRule(for: bundleID) }
    func closeOsXLandPanels() { host.closeOsXLandPanels() }
}

protocol PracticeHelperProcess: AnyObject {
    var processIdentifier: pid_t { get }
    func terminate() -> Bool
}

extension NSRunningApplication: PracticeHelperProcess {}

final class PracticeSession: ObservableObject {
    @Published private(set) var focused: Int?
    @Published private(set) var order: [Int] = []
    @Published private(set) var isRunning = false
    @Published private(set) var windows: [Int: PracticeWindowState] = [:]
    @Published private(set) var workspace: Int?
    @Published private(set) var helperIsFront = false
    @Published private(set) var keybindSearch = ""

    private(set) var practiceWorkspace: Int?
    private(set) var otherWorkspace: Int?
    private(set) var cardInset: CGFloat?
    @Published private(set) var unavailable: String?

    static let needsEmptyWorkspace = "Practice needs one empty workspace. Move the windows off one, then try again."
    static let tilesNeeded = 4
    static let needsRoomForTiles = "Practice needs this display to tile 4 windows. Check Tile windows on this display and Max splits in Settings → Monitors, then try again."
    static let switchRefused = "Practice couldn't move to an empty workspace just now. Wait a moment, then try again."
    static let needsSecondEmptyWorkspace = "This lesson needs a second empty workspace. Move the windows off one, then try again."

    static let stateNotification = Notification.Name("com.jhayonline.OsXLand.practice.state")
    static let commandNotification = Notification.Name("com.jhayonline.OsXLand.practice.command")
    static let helperBundleID = "com.jhayonline.OsXLand.practice"

    private let host: PracticeHost?
    private var startWorkspace: Int?
    private var observer: NSObjectProtocol?
    private var helper: PracticeHelperProcess?
    private(set) var launch = 0
    private var poll: Timer?
    private var pendingFloat: (number: Int, deadline: Date)?

    init(host: PracticeHost?) {
        self.host = host
    }

    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OsXLand Practice.app")
    }

    var isActive: Bool { observer != nil }

    private var helperPID: pid_t? {
        helper?.processIdentifier
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: Self.helperBundleID).first?.processIdentifier
    }

    func begin(windows count: Int = 3) {
        guard !isActive else { return }
        let empty = host?.emptyWorkspaces() ?? []
        guard let home = empty.first else {
            unavailable = Self.needsEmptyWorkspace
            hyprLog(.notice, .lifecycle, "tutorial practice: no empty workspace on this screen, not starting")
            return
        }
        guard (host?.tileCapacity(of: home) ?? 0) >= Self.tilesNeeded else {
            unavailable = Self.needsRoomForTiles
            hyprLog(.notice, .lifecycle, "tutorial practice: ws\(home) tiles fewer than \(Self.tilesNeeded) windows, not starting")
            return
        }
        let start = host?.currentWorkspace()
        host?.switchToWorkspace(home)
        guard host?.currentWorkspace() == home else {
            unavailable = Self.switchRefused
            hyprLog(.notice, .lifecycle, "tutorial practice: the switch to ws\(home) didn't happen, not starting")
            return
        }
        unavailable = nil
        launch += 1
        startWorkspace = start
        practiceWorkspace = home
        otherWorkspace = nil
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.stateNotification, object: nil, queue: .main
        ) { [weak self] note in
            self?.apply(note.userInfo)
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
        guard FileManager.default.fileExists(atPath: Self.helperURL.path) else {
            hyprLog(.notice, .lifecycle, "tutorial practice: helper missing at \(Self.helperURL.path)")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--windows", "\(count)", "--parent", "\(getpid())"]
        let launch = launch
        NSWorkspace.shared.openApplication(at: Self.helperURL, configuration: configuration) { [weak self] app, error in
            DispatchQueue.main.async {
                if let error { hyprLog(.notice, .lifecycle, "tutorial practice: helper did not open (\(error.localizedDescription))") }
                guard let self else { _ = app?.terminate(); return }
                self.adoptHelper(app, launch: launch)
            }
        }
    }

    func adoptHelper(_ app: PracticeHelperProcess?, launch: Int) {
        guard let app else { return }
        guard isActive, launch == self.launch else {
            hyprLog(.notice, .lifecycle, "tutorial practice: helper opened after the session ended, quitting it")
            _ = app.terminate()
            return
        }
        helper = app
    }

    func setCardHeight(_ height: CGFloat) {
        guard isActive, let workspace = practiceWorkspace else { return }
        let inset = Self.cardInset(forCardHeight: height)
        guard inset != cardInset else { return }
        cardInset = inset
        host?.setBottomInset(inset, workspace: workspace)
    }

    static func cardInset(forCardHeight height: CGFloat) -> CGFloat {
        ((height + 12) / 4).rounded(.up) * 4
    }

    func pickSendTarget() {
        otherWorkspace = isActive
            ? host?.emptyWorkspaces().first { $0 != practiceWorkspace }
            : nil
    }

    func openWindow(_ number: Int, floating: Bool) {
        sendOpen(number)
        if floating { pendingFloat = (number, Date().addingTimeInterval(5)) }
    }

    var sendOpen: (Int) -> Void = { number in
        DistributedNotificationCenter.default().postNotificationName(
            PracticeSession.commandNotification, object: nil, userInfo: ["open": number], deliverImmediately: true)
    }

    func closeOsXLandPanels() { host?.closeOsXLandPanels() }

    func preselectTileRule(_ on: Bool) {
        host?.preselectTileRule(for: on ? Self.helperBundleID : nil)
    }

    var sendClose: (Int) -> Void = { number in
        DistributedNotificationCenter.default().postNotificationName(
            PracticeSession.commandNotification, object: nil, userInfo: ["close": number], deliverImmediately: true)
    }

    func bringBackTiled(_ number: Int) {
        floatsOnReopen.remove(number)
        if openWindows.contains(number) {
            hyprLog(.notice, .lifecycle, "tutorial practice: window \(number) is away or floating, opening it here again")
            sendClose(number)
        } else {
            openWindow(number, floating: false)
        }
    }

    var openWindowNumbers: Set<Int> { openWindows }

    var floatsOnReopen: Set<Int> = []
    private var openWindows: Set<Int> = []
    private var reopenAsked: [Int: Date] = [:]
    private let now: () -> Date = Date.init

    private func reopenClosed(_ open: Set<Int>) {
        defer { openWindows = open }
        guard isActive else { return }
        for number in openWindows.subtracting(open).sorted() {
            if let asked = reopenAsked[number], now().timeIntervalSince(asked) < 2 { continue }
            reopenAsked[number] = now()
            hyprLog(.notice, .lifecycle, "tutorial practice: window \(number) closed, opening it again")
            openWindow(number, floating: floatsOnReopen.contains(number))
        }
    }

    func end() {
        unavailable = nil
        guard isActive || helper != nil else { return }
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        poll?.invalidate()
        poll = nil
        pendingFloat = nil
        _ = helper?.terminate()
        helper = nil
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.helperBundleID).forEach { $0.terminate() }
        host?.removeRules(bundleID: Self.helperBundleID)
        if cardInset != nil, let workspace = practiceWorkspace { host?.setBottomInset(nil, workspace: workspace) }
        cardInset = nil
        openWindows = []
        reopenAsked = [:]
        floatsOnReopen = []
        host?.preselectTileRule(for: nil)
        isRunning = false
        focused = nil
        order = []
        windows = [:]
        if let start = startWorkspace, start != host?.currentWorkspace() {
            host?.switchToWorkspace(start)
        }
        startWorkspace = nil
        practiceWorkspace = nil
        otherWorkspace = nil
    }

    func apply(_ info: [AnyHashable: Any]?) {
        guard let info else { return }
        isRunning = true
        let number = info["focused"] as? Int ?? 0
        focused = number > 0 ? number : nil
        order = info["order"] as? [Int] ?? order
        if let open = info["open"] as? [Int] { reopenClosed(Set(open)) }
    }

    func refresh() {
        guard let host else { return }
        let current = host.currentWorkspace()
        if current != workspace { workspace = current }
        let search = host.keybindSearchText()
        if search != keybindSearch { keybindSearch = search }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.helperBundleID
        if front != helperIsFront { helperIsFront = front }
        guard let pid = helperPID else { return }
        let states = Dictionary(host.practiceWindows(pid: pid).map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        if states != windows {
            windows = states
            let line = states.values.sorted { $0.number < $1.number }
                .map { "\($0.number):ws\($0.workspace.map(String.init) ?? "-")\($0.floating ? " floating" : "")" }
            hyprLog(.notice, .lifecycle, "tutorial practice windows: \(line.joined(separator: ", "))")
        }
        if let pending = pendingFloat {
            if host.floatPracticeWindow(pid: pid, number: pending.number) || Date() > pending.deadline {
                pendingFloat = nil
            }
        }
    }

    func setWindowsForTesting(_ states: [PracticeWindowState], workspace: Int?) {
        windows = Dictionary(states.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        self.workspace = workspace
    }

    func setWorkspacesForTesting(practice: Int?, other: Int?) {
        practiceWorkspace = practice
        otherWorkspace = other
    }

    func setFrontForTesting(_ front: Bool, search: String = "") {
        helperIsFront = front
        keybindSearch = search
    }

    static func removeRules(bundleID: String, from config: UserConfig) {
        if config.floatingRules.contains(where: { $0.bundleID == bundleID }) {
            config.floatingRules.removeAll { $0.bundleID == bundleID }
        }
        if config.excludedBundleIDs.contains(bundleID) {
            config.excludedBundleIDs.remove(bundleID)
        }
    }
}
