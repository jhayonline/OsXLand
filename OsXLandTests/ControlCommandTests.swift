import XCTest
@testable import OsXLand

final class ControlCommandTests: XCTestCase {
    private func action(_ args: String..., scratchpads: [ScratchpadDefinition] = []) -> Action? {
        guard case let .success(.dispatch(action)) = ControlCommand.parse(["dispatch"] + args,
                                                                            scratchpads: scratchpads) else { return nil }
        return action
    }

    private func error(_ args: String...) -> String? {
        guard case let .failure(error) = ControlCommand.parse(args) else { return nil }
        return error.message
    }

    func testHyprlandNamesMapOntoActions() {
        XCTAssertEqual(action("movefocus", "l"), .focusDirection(.left))
        XCTAssertEqual(action("swapwindow", "d"), .swapDirection(.down))
        XCTAssertEqual(action("movewindow", "u"), .swapDirection(.up))
        XCTAssertEqual(action("movewindow", "mon:r"), .moveWindowToMonitor(.right))
        XCTAssertEqual(action("workspace", "3"), .switchWorkspace(3))
        XCTAssertEqual(action("workspace", "e+1"), .cycleWorkspace(1))
        XCTAssertEqual(action("workspace", "e-1"), .cycleWorkspace(-1))
        XCTAssertEqual(action("movetoworkspace", "4"), .moveToWorkspaceAndFollow(4))
        XCTAssertEqual(action("movetoworkspace", "empty"), .moveToNextEmptyWorkspace)
        XCTAssertEqual(action("movetoworkspace", "special"), .moveToScratchpad)
        XCTAssertEqual(action("movetoworkspacesilent", "4"), .moveToWorkspace(4))
        XCTAssertEqual(action("togglefloating"), .toggleFloating)
        XCTAssertEqual(action("togglesplit"), .toggleSplit)
        XCTAssertEqual(action("fullscreen"), .toggleMaximize)
        XCTAssertEqual(action("killactive"), .closeWindow)
        XCTAssertEqual(action("cyclenext"), .cycleWindowFocus(1))
        XCTAssertEqual(action("cyclenext", "prev"), .cycleWindowFocus(-1))
        XCTAssertEqual(action("togglespecialworkspace"), .toggleScratchpad)
    }

    func testEveryLinkNameIsAnAliasIgnoringCase() {
        XCTAssertEqual(action("switchWorkspace", "3"), .switchWorkspace(3))
        XCTAssertEqual(action("FOCUSDIRECTION", "left"), .focusDirection(.left))
        XCTAssertEqual(action("cycleWorkspace", "-1"), .cycleWorkspace(-1))
        XCTAssertEqual(action("resizeDirection", "r"), .resizeDirection(.right))
        let names = Set(ControlCommand.actionNames)
        for name in ExternalCommand.actionNames {
            XCTAssertTrue(names.contains(name.lowercased()), name)
        }
    }

    func testActionsWithoutALinkAreReachable() {
        XCTAssertEqual(action("launchApp", "com.apple.Terminal"), .launchApp(bundleID: "com.apple.Terminal"))
        XCTAssertEqual(action("saveLayout"), .saveLayout)
        XCTAssertEqual(action("toggleNotch"), .toggleNotch)
        XCTAssertEqual(action("showWindowRules"), .showWindowRules)
    }

    func testCustomScratchpadsGoByNameOrPosition() {
        let pads = [ScratchpadDefinition(id: 101, name: "Terminal"), ScratchpadDefinition(id: 102, name: "Notes")]
        XCTAssertEqual(action("togglespecialworkspace", "notes", scratchpads: pads), .toggleCustomScratchpad(102))
        XCTAssertEqual(action("toggleCustomScratchpad", "1", scratchpads: pads), .toggleCustomScratchpad(101))
        XCTAssertNil(action("togglespecialworkspace", "mail", scratchpads: pads))
    }

    func testExecKeepsOneArgumentAsACommandLineAndQuotesSeveral() {
        XCTAssertEqual(action("exec", "open -a Safari"), .runCommand(label: "osxlandctl", command: "open -a Safari"))
        let quoted = ControlCommand.commandLine(["open", "-a", "Visual Studio Code", "it's"])
        XCTAssertEqual(try CommandLineParser.tokenize(quoted), ["open", "-a", "Visual Studio Code", "it's"])
    }

    func testBadArgumentsNameTheAction() {
        XCTAssertEqual(error("dispatch", "movefocus", "x"), "movefocus: direction must be l, r, u or d, not x")
        XCTAssertEqual(error("dispatch", "workspace", "11"), "workspace: workspace must be 1–10, not 11")
        XCTAssertEqual(error("dispatch", "togglefloating", "now"), "togglefloating: takes no arguments")
        XCTAssertEqual(error("dispatch", "exec"), "exec needs a command")
        XCTAssertEqual(error("dispatch", "nope"), "unknown action nope. Run osxlandctl help")
        XCTAssertNotNil(error("dispatch"))
        XCTAssertNotNil(error("clients", "extra"))
        XCTAssertNotNil(error("frobnicate"))
    }

    func testTopLevelCommands() {
        XCTAssertEqual(try ControlCommand.parse(["workspaces"]).get(), .query(.workspaces))
        XCTAssertEqual(try ControlCommand.parse(["ACTIVEWINDOW"]).get(), .query(.activewindow))
        XCTAssertEqual(try ControlCommand.parse(["reload"]).get(), .reload)
        XCTAssertEqual(try ControlCommand.parse(["status"]).get(), .status)
        XCTAssertEqual(try ControlCommand.parse(["version"]).get(), .version)
        XCTAssertEqual(try ControlCommand.parse(["restart"]).get(), .restart)
        XCTAssertEqual(try ControlCommand.parse(["update"]).get(), .update)
        XCTAssertEqual(try ControlCommand.parse(["timer"]).get(), .timer(.status))
        XCTAssertEqual(try ControlCommand.parse(["timer", "25m"]).get(), .timer(.start(1500)))
        XCTAssertEqual(try ControlCommand.parse(["timer", "add", "1m"]).get(), .timer(.add(60)))
        XCTAssertEqual(try ControlCommand.parse(["timer", "Cancel"]).get(), .timer(.cancel))
        XCTAssertNotNil(error("timer", "soon"))
        XCTAssertNotNil(error("timer", "5m", "10m"))
        XCTAssertEqual(try ControlCommand.parse(["tray"]).get(), .tray(.list))
        XCTAssertEqual(try ControlCommand.parse(["tray", "add", "/a", "/b"]).get(), .tray(.add(["/a", "/b"])))
        XCTAssertEqual(try ControlCommand.parse(["tray", "clear"]).get(), .tray(.clear))
        XCTAssertNotNil(error("tray", "add"))
        XCTAssertEqual(try ControlCommand.parse(["notch", "preview", "lock"]).get(), .preview(.lock))
        XCTAssertEqual(try ControlCommand.parse(["notch", "preview", "onboarding"]).get(), .preview(.onboarding))
        XCTAssertNotNil(error("notch", "preview", "fireworks"))
        XCTAssertNotNil(error("update", "now"))
        XCTAssertEqual(try ControlCommand.parse([]).get(), .help)
    }
}

final class ControlQueriesTests: XCTestCase {
    private func snapshot() -> StatusSnapshot {
        StatusSnapshot.build(.init(
            screens: [.init(name: "Built-in", visibleWorkspace: 1), .init(name: "DELL", visibleWorkspace: 4)],
            homeScreens: Dictionary(uniqueKeysWithValues: (1...10).map { ($0, $0 < 4 ? "Built-in" : "DELL") }),
            assigned: [1: [10], 4: [20, 21], 7: [30]],
            scratchpad: [40],
            scratchpadVisible: false,
            hidden: [],
            floating: [21],
            focusedWindowID: 20,
            cursorScreen: "DELL",
            apps: [10: .init(name: "Ghostty", bundleID: "com.mitchellh.ghostty"),
                   20: .init(name: "VLC", bundleID: "org.videolan.vlc"),
                   21: .init(name: "Finder", bundleID: "com.apple.finder"),
                   30: .init(name: "Notes", bundleID: "com.apple.Notes"),
                   40: .init(name: "Music", bundleID: "com.apple.Music")],
            names: ["4": "media"]))
    }

    func testWorkspacesListOnlyThoseInUse() {
        let list = ControlQueries.workspaces(snapshot())
        XCTAssertEqual(list.map(\.id), [1, 4, 7])
        XCTAssertEqual(list[1], .init(id: 4, name: "media", monitor: "DELL", visible: true, windows: 2))
    }

    func testClientsCoverWorkspacesAndTheScratchpad() {
        let clients = ControlQueries.clients(snapshot())
        XCTAssertEqual(clients.map(\.id), [10, 20, 21, 30, 40])
        XCTAssertEqual(clients.first { $0.id == 21 }?.floating, true)
        XCTAssertEqual(clients.first { $0.id == 40 }?.scratchpad, "main")
        XCTAssertEqual(clients.filter(\.focused).map(\.id), [20])
    }

    func testActiveWindowText() {
        let reply = ControlQueries.reply(.activewindow, snapshot: snapshot(), json: false)
        XCTAssertTrue(reply.ok)
        XCTAssertTrue(reply.output.hasPrefix("window 20 -> VLC:"))
        XCTAssertTrue(reply.output.contains("\tworkspace: 4"))
    }

    func testJSONRepliesDecode() throws {
        let reply = ControlQueries.reply(.clients, snapshot: snapshot(), json: true)
        let decoded = try JSONDecoder().decode([ControlQueries.Client].self, from: Data(reply.output.utf8))
        XCTAssertEqual(decoded, ControlQueries.clients(snapshot()))
        let monitors = ControlQueries.reply(.monitors, snapshot: snapshot(), json: true)
        XCTAssertEqual(try JSONDecoder().decode([StatusSnapshot.Monitor].self, from: Data(monitors.output.utf8)),
                       snapshot().monitors)
    }

    func testNoFocusedWindowIsAnEmptyObjectInJSON() {
        let empty = StatusSnapshot(focusedWorkspace: nil, focusedMonitor: nil, monitors: [], workspaces: [],
                                   scratchpad: [], scratchpadVisible: false)
        XCTAssertEqual(ControlQueries.reply(.activewindow, snapshot: empty, json: true).output, "{}")
        XCTAssertEqual(ControlQueries.reply(.activewindow, snapshot: empty, json: false).output, "no focused window")
    }
}

final class ControlReportsTests: XCTestCase {
    func testVersionNamesTheRevisionWhenKnown() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.30.1", "CFBundleVersion": "300199",
                                   "OsXLandSourceRevision": "abc123"]
        XCTAssertEqual(ControlReports.version(info, bundleID: "com.jhayonline.OsXLand"),
                       "OsXLand 0.30.1 (build 300199) com.jhayonline.OsXLand revision abc123")
        XCTAssertFalse(ControlReports.version(["OsXLandSourceRevision": "unknown"], bundleID: "x").contains("revision"))
    }

    func testStatusFailsAndExplainsEachMissingPiece() {
        let reply = ControlReports.status(.init(tiling: false, accessibility: false,
                                                config: .failed("main.xen:3: expected }"),
                                                configDirectory: "~/.config/osxland",
                                                xenith: nil, commandLineTools: false,
                                                updates: "automatic, beta channel"))
        XCTAssertFalse(reply.ok)
        XCTAssertTrue(reply.output.contains("tiling: paused"))
        XCTAssertTrue(reply.output.contains("accessibility: missing"))
        XCTAssertTrue(reply.output.contains("the last good config stays: main.xen:3: expected }"))
        XCTAssertTrue(reply.output.contains("xenith: missing"))
        XCTAssertTrue(reply.output.contains("command line tools: missing"))
        XCTAssertTrue(reply.output.hasSuffix("updates: automatic, beta channel"))
    }

    func testReloadFailureIsAFailedReply() {
        let reply = ControlReports.reload(.absent, directory: "~/.config/osxland")
        XCTAssertFalse(reply.ok)
        XCTAssertEqual(reply.output, "none: write ~/.config/osxland/src/main.xen (see docs/config.md)")
    }
}

final class ControlServerTests: XCTestCase {
    func testOneRequestAndOneReplyOverTheSocket() throws {
        let path = NSTemporaryDirectory() + "ctl-\(getpid()).sock"
        var received: ControlRequest?
        let server = ControlServer(path: path) { request, reply in
            received = request
            reply(.success("pong \(request.args.joined(separator: " "))"))
        }
        XCTAssertTrue(server.start())
        defer { server.stop() }

        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        let replied = expectation(description: "reply")
        var answer: ControlReply?
        DispatchQueue.global().async {
            answer = Self.send(ControlRequest(args: ["ping", "a b"], json: true), to: path)
            replied.fulfill()
        }
        wait(for: [replied], timeout: 5)
        XCTAssertEqual(answer, .success("pong ping a b"))
        XCTAssertEqual(received, ControlRequest(args: ["ping", "a b"], json: true))
    }

    func testAnOtherProtocolVersionIsRefusedWithoutReachingTheHandler() {
        let path = NSTemporaryDirectory() + "ctl-v-\(getpid()).sock"
        var reached = false
        let server = ControlServer(path: path) { _, reply in reached = true; reply(.success("")) }
        XCTAssertTrue(server.start())
        defer { server.stop() }
        let replied = expectation(description: "reply")
        var answer: ControlReply?
        DispatchQueue.global().async {
            answer = Self.send(ControlRequest(version: 99, args: ["status"]), to: path)
            replied.fulfill()
        }
        wait(for: [replied], timeout: 5)
        XCTAssertEqual(answer?.ok, false)
        XCTAssertFalse(reached)
    }

    private static func send(_ request: ControlRequest, to path: String) -> ControlReply? {
        guard var address = ControlProtocol.socketAddress(path) else { return nil }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(descriptor) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, let data = ControlProtocol.encode(request),
              ControlProtocol.writeAll(descriptor, data) else { return nil }
        shutdown(descriptor, SHUT_WR)
        return ControlProtocol.readAll(descriptor).flatMap { ControlProtocol.decode(ControlReply.self, from: $0) }
    }
}
