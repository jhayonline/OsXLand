import Foundation

enum Direction: String, Codable {
    case left, right, up, down
}

enum Action: Equatable {
    case focusDirection(Direction)
    case swapDirection(Direction)
    case switchWorkspace(Int)
    case moveToWorkspace(Int)
    case moveToWorkspaceAndFollow(Int)
    case moveWindowToMonitor(Direction)
    case toggleFloating
    case toggleSplit
    case showKeybinds
    case showWorkspaceOverview
    case launchApp(bundleID: String)
    case focusMenuBar
    case focusFloating
    case moveToNextEmptyWorkspace
    case toggleMaximize
    case closeWindow
    case cycleWorkspace(Int)
    case cycleWindowFocus(Int)
    case toggleScratchpad
    case moveToScratchpad
    case toggleCustomScratchpad(Int)
    case resizeDirection(Direction)
    case toggleTiling
    case runCommand(label: String, command: String)
    case saveLayout
    case restoreLayout
    case retileAll
    case showWindowRules
    case toggleNotch
}

extension Action: Codable {
    private enum CaseKey: String, CodingKey {
        case focusDirection
        case swapDirection
        case switchWorkspace        = "switchDesktop"
        case moveToWorkspace        = "moveToDesktop"
        case moveToWorkspaceAndFollow
        case moveWindowToMonitor    = "moveWorkspaceToMonitor"
        case toggleFloating
        case toggleSplit
        case showKeybinds
        case showWorkspaceOverview
        case toggleNotch
        case launchApp
        case focusMenuBar
        case focusFloating
        case moveToNextEmptyWorkspace
        case toggleMaximize
        case closeWindow
        case cycleWorkspace
        case cycleWindowFocus
        case toggleScratchpad
        case moveToScratchpad
        case toggleCustomScratchpad
        case resizeDirection
        case toggleTiling
        case runCommand
        case saveLayout
        case restoreLayout
        case retileAll
        case showWindowRules
    }

    private static let aliases: [String: CaseKey] = [
        "switchWorkspace": .switchWorkspace,
        "moveToWorkspace": .moveToWorkspace,
        "moveWindowToMonitor": .moveWindowToMonitor,
    ]

    private enum PayloadKey: String, CodingKey {
        case _0
        case bundleID
        case label
        case command
    }

    init(from decoder: Decoder) throws {
        let outer = try decoder.container(keyedBy: AnyKey.self)
        guard let raw = outer.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Action: empty container, no case key"))
        }
        let resolved: CaseKey
        if let direct = CaseKey(stringValue: raw.stringValue) {
            resolved = direct
        } else if let aliased = Self.aliases[raw.stringValue] {
            resolved = aliased
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: raw, in: outer,
                debugDescription: "Action: unknown case key '\(raw.stringValue)'")
        }
        let inner = try outer.nestedContainer(keyedBy: PayloadKey.self, forKey: raw)

        switch resolved {
        case .focusDirection:
            self = .focusDirection(try Self.decodeDirection(inner, field: "focusDirection"))
        case .swapDirection:
            self = .swapDirection(try Self.decodeDirection(inner, field: "swapDirection"))
        case .moveWindowToMonitor:
            self = .moveWindowToMonitor(try Self.decodeDirection(inner, field: "moveWindowToMonitor"))
        case .switchWorkspace:
            self = .switchWorkspace(try inner.decode(Int.self, forKey: ._0))
        case .moveToWorkspace:
            self = .moveToWorkspace(try inner.decode(Int.self, forKey: ._0))
        case .moveToWorkspaceAndFollow:
            self = .moveToWorkspaceAndFollow(try inner.decode(Int.self, forKey: ._0))
        case .cycleWorkspace:
            self = .cycleWorkspace(try inner.decode(Int.self, forKey: ._0))
        case .cycleWindowFocus:
            let step = try inner.decode(Int.self, forKey: ._0)
            self = .cycleWindowFocus(step < 0 ? -1 : 1)
        case .launchApp:
            self = .launchApp(bundleID: try inner.decode(String.self, forKey: .bundleID))
        case .toggleFloating: self = .toggleFloating
        case .toggleSplit:    self = .toggleSplit
        case .showKeybinds:   self = .showKeybinds
        case .showWorkspaceOverview: self = .showWorkspaceOverview
        case .toggleNotch: self = .toggleNotch
        case .focusMenuBar:   self = .focusMenuBar
        case .focusFloating:  self = .focusFloating
        case .moveToNextEmptyWorkspace: self = .moveToNextEmptyWorkspace
        case .toggleMaximize: self = .toggleMaximize
        case .closeWindow:    self = .closeWindow
        case .toggleScratchpad: self = .toggleScratchpad
        case .moveToScratchpad: self = .moveToScratchpad
        case .toggleCustomScratchpad:
            let id = try inner.decode(Int.self, forKey: ._0)
            guard id >= ScratchpadID.firstCustom else {
                throw DecodingError.dataCorruptedError(
                    forKey: ._0, in: inner,
                    debugDescription: "toggleCustomScratchpad: \(id) is not a custom scratchpad")
            }
            self = .toggleCustomScratchpad(id)
        case .toggleTiling: self = .toggleTiling
        case .runCommand:
            self = .runCommand(
                label: try inner.decodeIfPresent(String.self, forKey: .label) ?? "",
                command: try inner.decode(String.self, forKey: .command))
        case .resizeDirection:
            self = .resizeDirection(try Self.decodeDirection(inner, field: "resizeDirection"))
        case .saveLayout:    self = .saveLayout
        case .restoreLayout: self = .restoreLayout
        case .retileAll:     self = .retileAll
        case .showWindowRules: self = .showWindowRules
        }
    }

    private static func decodeDirection(_ c: KeyedDecodingContainer<PayloadKey>,
                                        field: String) throws -> Direction {
        let raw = try c.decode(String.self, forKey: ._0)
        if let d = Direction(rawValue: raw) { return d }
        hyprLog(.warning, .config,
                "malformed direction '\(raw)' in \(field); falling back to .right")
        return .right
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CaseKey.self)
        switch self {
        case .focusDirection(let d):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .focusDirection)
            try p.encode(d.rawValue, forKey: ._0)
        case .swapDirection(let d):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .swapDirection)
            try p.encode(d.rawValue, forKey: ._0)
        case .moveWindowToMonitor(let d):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .moveWindowToMonitor)
            try p.encode(d.rawValue, forKey: ._0)
        case .switchWorkspace(let n):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .switchWorkspace)
            try p.encode(n, forKey: ._0)
        case .moveToWorkspace(let n):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .moveToWorkspace)
            try p.encode(n, forKey: ._0)
        case .moveToWorkspaceAndFollow(let n):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .moveToWorkspaceAndFollow)
            try p.encode(n, forKey: ._0)
        case .cycleWorkspace(let n):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .cycleWorkspace)
            try p.encode(n, forKey: ._0)
        case .cycleWindowFocus(let n):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .cycleWindowFocus)
            try p.encode(n, forKey: ._0)
        case .launchApp(let b):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .launchApp)
            try p.encode(b, forKey: .bundleID)
        case .toggleFloating:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleFloating)
        case .toggleSplit:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleSplit)
        case .showKeybinds:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .showKeybinds)
        case .showWorkspaceOverview:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .showWorkspaceOverview)
        case .toggleNotch:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleNotch)
        case .focusMenuBar:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .focusMenuBar)
        case .focusFloating:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .focusFloating)
        case .moveToNextEmptyWorkspace:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .moveToNextEmptyWorkspace)
        case .toggleMaximize:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleMaximize)
        case .closeWindow:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .closeWindow)
        case .toggleScratchpad:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleScratchpad)
        case .moveToScratchpad:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .moveToScratchpad)
        case .toggleCustomScratchpad(let id):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleCustomScratchpad)
            try p.encode(id, forKey: ._0)
        case .resizeDirection(let d):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .resizeDirection)
            try p.encode(d.rawValue, forKey: ._0)
        case .toggleTiling:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .toggleTiling)
        case .runCommand(let label, let command):
            var p = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .runCommand)
            try p.encode(label, forKey: .label)
            try p.encode(command, forKey: .command)
        case .saveLayout:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .saveLayout)
        case .restoreLayout:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .restoreLayout)
        case .retileAll:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .retileAll)
        case .showWindowRules:
            _ = c.nestedContainer(keyedBy: PayloadKey.self, forKey: .showWindowRules)
        }
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
