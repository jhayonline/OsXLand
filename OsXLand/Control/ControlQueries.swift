import Cocoa

enum ControlQueries {
    struct Client: Codable, Equatable {
        let id: CGWindowID
        let app: String
        let bundleID: String?
        let workspace: Int?
        let scratchpad: String?
        let monitor: String?
        let floating: Bool
        let focused: Bool
    }

    struct WorkspaceInfo: Codable, Equatable {
        let id: Int
        let name: String?
        let monitor: String?
        let visible: Bool
        let windows: Int
    }

    static func clients(_ snapshot: StatusSnapshot) -> [Client] {
        var clients: [Client] = []
        for workspace in snapshot.workspaces {
            for window in workspace.windows {
                clients.append(Client(id: window.id, app: window.app, bundleID: window.bundleID,
                                      workspace: workspace.id, scratchpad: nil, monitor: workspace.monitor,
                                      floating: window.floating ?? false, focused: window.focused ?? false))
            }
        }
        for window in snapshot.scratchpad {
            clients.append(Client(id: window.id, app: window.app, bundleID: window.bundleID,
                                  workspace: nil, scratchpad: "main", monitor: nil,
                                  floating: true, focused: window.focused ?? false))
        }
        for pad in snapshot.scratchpads ?? [] {
            for window in pad.windows {
                clients.append(Client(id: window.id, app: window.app, bundleID: window.bundleID,
                                      workspace: nil, scratchpad: pad.name, monitor: nil,
                                      floating: true, focused: window.focused ?? false))
            }
        }
        return clients
    }

    static func workspaces(_ snapshot: StatusSnapshot) -> [WorkspaceInfo] {
        snapshot.workspaces
            .filter { $0.visible || !$0.windows.isEmpty }
            .map { WorkspaceInfo(id: $0.id, name: $0.name, monitor: $0.monitor,
                                 visible: $0.visible, windows: $0.windows.count) }
    }

    static func reply(_ query: ControlCommand.Query, snapshot: StatusSnapshot, json: Bool) -> ControlReply {
        switch query {
        case .workspaces:
            let list = workspaces(snapshot)
            return json ? encoded(list) : .success(list.map { text($0, focused: snapshot.focusedWorkspace) }
                .joined(separator: "\n\n"))
        case .clients:
            let list = clients(snapshot)
            return json ? encoded(list) : .success(list.map(text).joined(separator: "\n\n"))
        case .activewindow:
            let active = clients(snapshot).first(where: \.focused)
            if json { return active.map(encoded) ?? .success("{}") }
            return .success(active.map(text) ?? "no focused window")
        case .monitors:
            return json ? encoded(snapshot.monitors)
                : .success(snapshot.monitors.map { text($0, snapshot: snapshot) }.joined(separator: "\n\n"))
        }
    }

    private static func encoded<T: Encodable>(_ value: T) -> ControlReply {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return .failure("could not encode the reply")
        }
        return .success(text)
    }

    private static func yes(_ flag: Bool) -> String { flag ? "yes" : "no" }

    private static func label(_ id: Int, _ name: String?) -> String {
        name.map { "\(id) (\($0))" } ?? "\(id)"
    }

    private static func text(_ workspace: WorkspaceInfo, focused: Int?) -> String {
        """
        workspace \(label(workspace.id, workspace.name)) on monitor \(workspace.monitor ?? "none"):
        \tvisible: \(yes(workspace.visible))
        \tfocused: \(yes(workspace.id == focused))
        \twindows: \(workspace.windows)
        """
    }

    private static func text(_ client: Client) -> String {
        let place = client.workspace.map { "workspace: \($0)" } ?? "scratchpad: \(client.scratchpad ?? "main")"
        return """
        window \(client.id) -> \(client.app):
        \tapp: \(client.app)
        \tbundleID: \(client.bundleID ?? "unknown")
        \t\(place)
        \tmonitor: \(client.monitor ?? "none")
        \tfloating: \(yes(client.floating))
        \tfocused: \(yes(client.focused))
        """
    }

    private static func text(_ monitor: StatusSnapshot.Monitor, snapshot: StatusSnapshot) -> String {
        let name = snapshot.workspaces.first { $0.id == monitor.visibleWorkspace }?.name
        return """
        monitor \(monitor.name):
        \tworkspace: \(label(monitor.visibleWorkspace, name))
        \tfocused: \(yes(monitor.focused))
        """
    }
}
