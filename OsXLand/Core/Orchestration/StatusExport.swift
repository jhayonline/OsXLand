import Cocoa

struct StatusSnapshot: Codable, Equatable {
    struct Monitor: Codable, Equatable {
        let name: String
        let visibleWorkspace: Int
        let focused: Bool
    }

    struct Window: Codable, Equatable {
        let id: CGWindowID
        let app: String
        let bundleID: String?
        var floating: Bool? = nil
        var focused: Bool? = nil
    }

    struct Workspace: Codable, Equatable {
        let id: Int
        let name: String?
        let monitor: String?
        let visible: Bool
        let windows: [Window]
    }

    struct CustomScratchpad: Codable, Equatable {
        let id: Int
        let name: String
        let visible: Bool
        let windows: [Window]
    }

    var version = 1
    let focusedWorkspace: Int?
    let focusedMonitor: String?
    let monitors: [Monitor]
    let workspaces: [Workspace]
    let scratchpad: [Window]
    let scratchpadVisible: Bool
    var scratchpads: [CustomScratchpad]? = nil

    struct Input {
        struct Screen { let name: String; let visibleWorkspace: Int }
        struct App { let name: String; let bundleID: String? }

        var screens: [Screen]
        var homeScreens: [Int: String]
        var assigned: [Int: Set<CGWindowID>]
        var scratchpad: Set<CGWindowID>
        var scratchpadVisible: Bool
        struct Custom { let id: Int; let name: String; let members: Set<CGWindowID> }
        var customScratchpads: [Custom] = []
        var visibleCustomScratchpad: Int? = nil
        var hidden: Set<CGWindowID>
        var floating: Set<CGWindowID>
        var focusedWindowID: CGWindowID
        var cursorScreen: String?
        var apps: [CGWindowID: App]
        var names: [String: String]
        var switchedTo: Int? = nil
    }

    static func build(_ input: Input) -> StatusSnapshot {
        let visible = Set(input.screens.map(\.visibleWorkspace))
        func live(_ ids: Set<CGWindowID>) -> [CGWindowID] { ids.subtracting(input.hidden).sorted() }

        let focusID = input.focusedWindowID
        let focusWorkspace = input.assigned.first {
            visible.contains($0.key) && live($0.value).contains(focusID)
        }?.key
        let upCustom = input.customScratchpads.first { $0.id == input.visibleCustomScratchpad }
        let focusInScratchpad = (input.scratchpadVisible && live(input.scratchpad).contains(focusID))
            || (upCustom.map { live($0.members).contains(focusID) } ?? false)
        let heldElsewhere = input.switchedTo.map { visible.contains($0) && $0 != focusWorkspace } ?? false
        let focusedWindow: CGWindowID? = !heldElsewhere && (focusWorkspace != nil || focusInScratchpad) ? focusID : nil
        let focusScreen = focusedScreenIndex(
            visibleWorkspaces: input.screens.map(\.visibleWorkspace),
            assigned: input.assigned,
            hidden: input.hidden,
            focusedWindowID: focusID,
            cursorScreenIndex: input.screens.firstIndex { $0.name == input.cursorScreen },
            switchedTo: input.switchedTo
        ).map { input.screens[$0] }

        func window(_ id: CGWindowID, detailed: Bool) -> Window {
            let app = input.apps[id]
            var w = Window(id: id, app: app?.name ?? "Unknown app", bundleID: app?.bundleID)
            if detailed {
                w.floating = input.floating.contains(id)
                w.focused = id == focusedWindow
            }
            return w
        }

        let workspaces = Constants.workspaceRange.compactMap { ws -> Workspace? in
            guard let monitor = input.homeScreens[ws] else { return nil }
            let name = input.names[String(ws)]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Workspace(id: ws, name: name?.isEmpty == false ? name : nil, monitor: monitor,
                             visible: visible.contains(ws),
                             windows: live(input.assigned[ws] ?? []).map { window($0, detailed: true) })
        }
        return StatusSnapshot(
            focusedWorkspace: focusScreen?.visibleWorkspace,
            focusedMonitor: focusScreen?.name,
            monitors: input.screens.map {
                Monitor(name: $0.name, visibleWorkspace: $0.visibleWorkspace,
                        focused: $0.visibleWorkspace == focusScreen?.visibleWorkspace)
            },
            workspaces: workspaces,
            scratchpad: live(input.scratchpad).map { window($0, detailed: false) },
            scratchpadVisible: input.scratchpadVisible,
            scratchpads: input.customScratchpads.isEmpty ? nil : input.customScratchpads.map {
                CustomScratchpad(id: $0.id, name: $0.name, visible: $0.id == input.visibleCustomScratchpad,
                                 windows: live($0.members).map { window($0, detailed: false) })
            })
    }

    static func focusedScreenIndex(visibleWorkspaces: [Int],
                                   assigned: [Int: Set<CGWindowID>],
                                   hidden: Set<CGWindowID>,
                                   focusedWindowID: CGWindowID,
                                   cursorScreenIndex: Int?,
                                   switchedTo: Int? = nil) -> Int? {
        if let switchedTo, let index = visibleWorkspaces.firstIndex(of: switchedTo) {
            return index
        }
        if let index = visibleWorkspaces.firstIndex(where: {
            assigned[$0, default: []].subtracting(hidden).contains(focusedWindowID)
        }) {
            return index
        }
        if let cursorScreenIndex, visibleWorkspaces.indices.contains(cursorScreenIndex) {
            return cursorScreenIndex
        }
        return visibleWorkspaces.isEmpty ? nil : 0
    }

    func hookEnvironment(stateFile: URL) -> [String: String] {
        Self.hookEnvironment(self, stateFile: stateFile)
    }

    static func hookEnvironment(_ snapshot: StatusSnapshot?, stateFile: URL) -> [String: String] {
        let focused = snapshot?.focusedWorkspace
        return [
            "OSXLAND_STATE_FILE": stateFile.path,
            "OSXLAND_FOCUSED_WORKSPACE": focused.map(String.init) ?? "",
            "OSXLAND_FOCUSED_WORKSPACE_NAME": snapshot?.workspaces.first { $0.id == focused }?.name ?? "",
            "OSXLAND_FOCUSED_MONITOR": snapshot?.focusedMonitor ?? "",
        ]
    }
}

final class StatusExporter {
    static let coalesceDelay: TimeInterval = 0.05

    var isEnabled: () -> Bool = { false }
    var hookCommand: () -> String? = { nil }
    var snapshot: () -> StatusSnapshot? = { nil }

    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let publish: (StatusSnapshot, String?) -> Void
    private let clearFile: (String?, Bool) -> Void
    private var flushPending = false
    private var generation: UInt64 = 0
    private var lastPublished: StatusSnapshot?

    init(schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void,
         publish: @escaping (StatusSnapshot, String?) -> Void,
         clear: @escaping (String?, Bool) -> Void) {
        self.schedule = schedule
        self.publish = publish
        self.clearFile = clear
    }

    func noteChange() {
        guard isEnabled() else {
            lastPublished = nil
            return
        }
        guard !flushPending else { return }
        flushPending = true
        let current = generation
        schedule(Self.coalesceDelay) { [weak self] in
            guard let self, self.generation == current else { return }
            self.flush()
        }
    }

    func clear(quitting: Bool) {
        guard isEnabled() else { return }
        generation &+= 1
        flushPending = false
        lastPublished = nil
        clearFile(hookCommand(), quitting)
    }

    private func flush() {
        flushPending = false
        guard isEnabled() else {
            lastPublished = nil
            return
        }
        guard let next = snapshot(), next != lastPublished else { return }
        lastPublished = next
        publish(next, hookCommand())
    }
}

final class StatusHookRunner {
    typealias Launch = (_ command: String, _ environment: [String: String],
                        _ onExit: @escaping () -> Void) -> (() -> Void)?

    static let timeout: TimeInterval = 2

    private let launch: Launch
    private let after: (TimeInterval, @escaping () -> Void) -> Void
    private var generation: UInt64 = 0
    private var inFlight = false
    private var killInFlight: (() -> Void)?
    private var queued: (command: String, environment: [String: String])?
    private var loggedTimeout = false
    private var loggedLaunchFailure = false

    init(launch: @escaping Launch, after: @escaping (TimeInterval, @escaping () -> Void) -> Void) {
        self.launch = launch
        self.after = after
    }

    func request(command: String, environment: [String: String]) {
        guard !inFlight else {
            queued = (command, environment)
            return
        }
        start(command, environment)
    }

    func runNow(command: String, environment: [String: String]) {
        if inFlight { killInFlight?() }
        inFlight = false
        queued = nil
        start(command, environment)
    }

    private func start(_ command: String, _ environment: [String: String]) {
        generation &+= 1
        let current = generation
        inFlight = true
        guard let kill = launch(command, environment, { [weak self] in self?.finished(current) }) else {
            inFlight = false
            hyprLog(loggedLaunchFailure ? .debug : .notice, .lifecycle, "status hook did not start")
            loggedLaunchFailure = true
            return
        }
        killInFlight = kill
        after(Self.timeout) { [weak self] in
            guard let self, self.inFlight, self.generation == current else { return }
            kill()
            hyprLog(self.loggedTimeout ? .debug : .notice, .lifecycle,
                    "status hook ran past \(Int(Self.timeout)) s, killed")
            self.loggedTimeout = true
            self.finished(current)
        }
    }

    private func finished(_ run: UInt64) {
        guard inFlight, run == generation else { return }
        inFlight = false
        killInFlight = nil
        if let next = queued {
            queued = nil
            start(next.command, next.environment)
        }
    }
}

final class StatusFilePublisher {
    static let stateFileURL = ConfigStore.configDir.appendingPathComponent("state.json")

    private let stateFile: URL

    private let queue = DispatchQueue(label: "OsXLand.StatusExport", qos: .utility)
    private let runner = CommandRunner()
    private lazy var hook = StatusHookRunner(
        launch: { [queue, runner] command, environment, onExit in
            let launched = runner.launch(command: command, environment: environment,
                                         logName: "status hook") { _ in queue.async(execute: onExit) }
            guard case .success(let process) = launched else { return nil }
            return { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        },
        after: { [queue] delay, work in queue.asyncAfter(deadline: .now() + delay, execute: work) })

    init(stateFile: URL = StatusFilePublisher.stateFileURL) {
        self.stateFile = stateFile
    }

    func clear(hookCommand: String?, quitting: Bool) {
        let work = { [self] in
            do {
                try FileManager.default.removeItem(at: stateFile)
            } catch CocoaError.fileNoSuchFile {
            } catch {
                hyprLog(.warning, .persistence, "state.json remove failed (code \((error as NSError).code))")
            }
            guard let command = trimmed(hookCommand) else { return }
            let environment = StatusSnapshot.hookEnvironment(nil, stateFile: stateFile)
            if quitting {
                hook.runNow(command: command, environment: environment)
            } else {
                hook.request(command: command, environment: environment)
            }
        }
        if quitting { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    func publish(_ snapshot: StatusSnapshot, hookCommand: String?) {
        queue.async { [self] in
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            do {
                try encoder.encode(snapshot).write(to: stateFile, options: .atomic)
            } catch {
                hyprLog(.warning, .persistence, "state.json write failed (code \((error as NSError).code))")
                return
            }
            guard let command = trimmed(hookCommand) else { return }
            hook.request(command: command, environment: snapshot.hookEnvironment(stateFile: stateFile))
        }
    }

    private func trimmed(_ command: String?) -> String? {
        guard let command = command?.trimmingCharacters(in: .whitespacesAndNewlines),
              !command.isEmpty else { return nil }
        return command
    }
}
