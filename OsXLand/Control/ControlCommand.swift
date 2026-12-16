import Foundation

enum ControlCommand: Equatable {
    enum Query: String, Equatable, CaseIterable {
        case workspaces, clients, activewindow, monitors
    }

    case dispatch(Action)
    case query(Query)
    case reload
    case version
    case status
    case restart
    case update
    case help

    struct ParseError: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func parse(_ args: [String], scratchpads: [ScratchpadDefinition] = []) -> Result<ControlCommand, ParseError> {
        guard let first = args.first else { return .success(.help) }
        let rest = Array(args.dropFirst())
        let name = first.lowercased()
        if let query = Query(rawValue: name) {
            return rest.isEmpty ? .success(.query(query)) : .failure(ParseError("\(name) takes no arguments"))
        }
        switch name {
        case "dispatch":
            guard let action = rest.first else {
                return .failure(ParseError("dispatch needs an action: osxlandctl dispatch <action> [args]"))
            }
            return dispatch(action, Array(rest.dropFirst()), scratchpads: scratchpads).map(ControlCommand.dispatch)
        case "reload", "version", "status", "restart", "update", "help":
            guard rest.isEmpty else { return .failure(ParseError("\(name) takes no arguments")) }
            switch name {
            case "reload": return .success(.reload)
            case "version": return .success(.version)
            case "status": return .success(.status)
            case "restart": return .success(.restart)
            case "update": return .success(.update)
            default: return .success(.help)
            }
        default:
            return .failure(ParseError("unknown command \(first). Run osxlandctl help"))
        }
    }

    static func dispatch(_ name: String, _ args: [String],
                         scratchpads: [ScratchpadDefinition] = []) -> Result<Action, ParseError> {
        let key = name.lowercased()
        if key == "exec" || key == "runcommand" {
            guard !args.isEmpty else { return .failure(ParseError("\(name) needs a command")) }
            return .success(.runCommand(label: "osxlandctl", command: commandLine(args)))
        }
        guard let builder = builders[key] else {
            return .failure(ParseError("unknown action \(name). Run osxlandctl help"))
        }
        return builder(args, scratchpads).mapError { ParseError("\(name): \($0.message)") }
    }

    static func commandLine(_ args: [String]) -> String {
        if args.count == 1 { return args[0] }
        return args.map(quoted).joined(separator: " ")
    }

    private static func quoted(_ word: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./=:,+@%~"))
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private typealias Builder = ([String], [ScratchpadDefinition]) -> Result<Action, ParseError>

    static var actionNames: [String] { builders.keys.sorted() }

    private static let builders: [String: Builder] = {
        func plain(_ action: Action) -> Builder {
            { args, _ in args.isEmpty ? .success(action) : .failure(ParseError("takes no arguments")) }
        }
        func direction(_ make: @escaping (Direction) -> Action) -> Builder {
            { args, _ in one(args).flatMap(parseDirection).map(make) }
        }
        func workspace(_ make: @escaping (Int) -> Action) -> Builder {
            { args, _ in one(args).flatMap(parseWorkspace).map(make) }
        }
        func delta(_ make: @escaping (Int) -> Action) -> Builder {
            { args, _ in one(args).flatMap(parseDelta).map(make) }
        }
        var table: [String: Builder] = [
            "movefocus": direction(Action.focusDirection),
            "swapwindow": direction(Action.swapDirection),
            "movewindow": { args, _ in
                one(args).flatMap { value in
                    let lower = value.lowercased()
                    if lower.hasPrefix("mon:") {
                        return parseDirection(String(lower.dropFirst(4))).map(Action.moveWindowToMonitor)
                    }
                    return parseDirection(lower).map(Action.swapDirection)
                }
            },
            "workspace": { args, _ in
                one(args).flatMap { value in
                    switch value.lowercased() {
                    case "e+1": return .success(.cycleWorkspace(1))
                    case "e-1": return .success(.cycleWorkspace(-1))
                    default: return parseWorkspace(value).map(Action.switchWorkspace)
                    }
                }
            },
            "movetoworkspace": { args, _ in
                one(args).flatMap { value in
                    switch value.lowercased() {
                    case "empty": return .success(.moveToNextEmptyWorkspace)
                    case "special": return .success(.moveToScratchpad)
                    default: return parseWorkspace(value).map(Action.moveToWorkspaceAndFollow)
                    }
                }
            },
            "movetoworkspacesilent": { args, _ in
                one(args).flatMap { value in
                    value.lowercased() == "special"
                        ? .success(.moveToScratchpad) : parseWorkspace(value).map(Action.moveToWorkspace)
                }
            },
            "togglefloating": plain(.toggleFloating),
            "togglesplit": plain(.toggleSplit),
            "fullscreen": plain(.toggleMaximize),
            "killactive": plain(.closeWindow),
            "cyclenext": { args, _ in
                switch args.map({ $0.lowercased() }) {
                case []: return .success(.cycleWindowFocus(1))
                case ["prev"]: return .success(.cycleWindowFocus(-1))
                default: return .failure(ParseError("takes nothing or prev"))
                }
            },
            "togglespecialworkspace": { args, scratchpads in
                switch args.count {
                case 0: return .success(.toggleScratchpad)
                case 1: return parseScratchpad(args[0], scratchpads).map(Action.toggleCustomScratchpad)
                default: return .failure(ParseError("takes nothing or a scratchpad name"))
                }
            },
            "focusdirection": direction(Action.focusDirection),
            "swapdirection": direction(Action.swapDirection),
            "resizedirection": direction(Action.resizeDirection),
            "movewindowtomonitor": direction(Action.moveWindowToMonitor),
            "switchworkspace": workspace(Action.switchWorkspace),
            "movetoworkspaceandfollow": workspace(Action.moveToWorkspaceAndFollow),
            "cycleworkspace": delta(Action.cycleWorkspace),
            "cyclewindowfocus": delta(Action.cycleWindowFocus),
            "toggleScratchpad": plain(.toggleScratchpad),
            "moveToScratchpad": plain(.moveToScratchpad),
            "toggleCustomScratchpad": { args, scratchpads in
                one(args).flatMap { parseScratchpad($0, scratchpads) }.map(Action.toggleCustomScratchpad)
            },
            "showKeybinds": plain(.showKeybinds),
            "showWorkspaceOverview": plain(.showWorkspaceOverview),
            "showWindowRules": plain(.showWindowRules),
            "focusMenuBar": plain(.focusMenuBar),
            "focusFloating": plain(.focusFloating),
            "moveToNextEmptyWorkspace": plain(.moveToNextEmptyWorkspace),
            "toggleMaximize": plain(.toggleMaximize),
            "closeWindow": plain(.closeWindow),
            "toggleFloating": plain(.toggleFloating),
            "toggleSplit": plain(.toggleSplit),
            "toggleTiling": plain(.toggleTiling),
            "toggleNotch": plain(.toggleNotch),
            "saveLayout": plain(.saveLayout),
            "restoreLayout": plain(.restoreLayout),
            "retileAll": plain(.retileAll),
            "launchApp": { args, _ in one(args).map { Action.launchApp(bundleID: $0) } },
        ]
        table = Dictionary(table.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        return table
    }()

    private static func one(_ args: [String]) -> Result<String, ParseError> {
        args.count == 1 ? .success(args[0]) : .failure(ParseError("takes one argument"))
    }

    static func parseDirection(_ value: String) -> Result<Direction, ParseError> {
        switch value.lowercased() {
        case "l", "left": return .success(.left)
        case "r", "right": return .success(.right)
        case "u", "up": return .success(.up)
        case "d", "down": return .success(.down)
        default: return .failure(ParseError("direction must be l, r, u or d, not \(value)"))
        }
    }

    static func parseWorkspace(_ value: String) -> Result<Int, ParseError> {
        guard let n = Int(value), Constants.workspaceRange.contains(n) else {
            return .failure(ParseError("workspace must be 1–10, not \(value)"))
        }
        return .success(n)
    }

    static func parseDelta(_ value: String) -> Result<Int, ParseError> {
        switch value {
        case "1", "+1": return .success(1)
        case "-1": return .success(-1)
        default: return .failure(ParseError("step must be 1 or -1, not \(value)"))
        }
    }

    static func parseScratchpad(_ value: String, _ scratchpads: [ScratchpadDefinition]) -> Result<Int, ParseError> {
        if let match = scratchpads.first(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) {
            return .success(match.id)
        }
        if let n = Int(value), scratchpads.indices.contains(n - 1) { return .success(scratchpads[n - 1].id) }
        let names = scratchpads.map(\.name).joined(separator: ", ")
        return .failure(ParseError("no scratchpad \(value)" + (names.isEmpty ? "; the config defines none" : ". Have: \(names)")))
    }
}
