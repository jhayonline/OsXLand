import Foundation

struct XenithConfigDocument: Decodable, Equatable {
    struct Input: Decodable, Equatable {
        var superKey: String
        var doubleTapSuperTogglesCapsLock: Bool
        var focusFollowsMouse: Bool
        var hoverRateHz: Int
        var swipeBetweenWorkspaces: Bool
        var naturalSwipe: Bool
    }

    struct General: Decodable, Equatable {
        var gapsIn: Double
        var gapsOut: Double
        var keepCursorOnWorkspaceSwitch: Bool
        var keepFloatingInFront: Bool
        var restoreLayoutOnLaunch: Bool
        var launchAtLogin: Bool?
        var acceptLinks: Bool
        var betaUpdates: Bool?
    }

    struct Decoration: Decodable, Equatable {
        var focus: String
        var focusColor: String
        var floatingColor: String?
        var rounding: Double?
        var border: Bool
        var borderColor: String?
        var flashOnFocus: Bool
        var animate: Bool
        var dimInactive: Bool
        var dimStrength: Double
        var fadeSeconds: Double
        var cornerRadius: Double?
        var cornerThickness: Double?
        var cornerLength: Double?
    }

    struct Notch: Decodable, Equatable {
        var enabled: Bool
        var openOnHover: Bool
        var screenshots: Bool
        var airdrop: Bool
        var features: NotchFeatures

        private enum Keys: String, CodingKey {
            case enabled, openOnHover, screenshots, airdrop, media, calendar, volume, brightness, battery, recording, calls, camera, microphone
            case timer, downloads, tray, lock, haptics
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            enabled = try c.decode(Bool.self, forKey: .enabled)
            openOnHover = try c.decode(Bool.self, forKey: .openOnHover)
            screenshots = try c.decode(Bool.self, forKey: .screenshots)
            airdrop = try c.decodeIfPresent(Bool.self, forKey: .airdrop) ?? true
            features = NotchFeatures(
                media: try c.decodeIfPresent(Bool.self, forKey: .media) ?? true,
                calendar: try c.decodeIfPresent(Bool.self, forKey: .calendar) ?? true,
                volume: try c.decodeIfPresent(Bool.self, forKey: .volume) ?? true,
                brightness: try c.decodeIfPresent(Bool.self, forKey: .brightness) ?? true,
                battery: try c.decodeIfPresent(Bool.self, forKey: .battery) ?? true,
                recording: try c.decodeIfPresent(Bool.self, forKey: .recording) ?? true,
                calls: try c.decodeIfPresent(Bool.self, forKey: .calls) ?? true,
                camera: try c.decodeIfPresent(Bool.self, forKey: .camera) ?? true,
                microphone: try c.decodeIfPresent(Bool.self, forKey: .microphone) ?? true,
                timer: try c.decodeIfPresent(Bool.self, forKey: .timer) ?? true,
                downloads: try c.decodeIfPresent(Bool.self, forKey: .downloads) ?? true,
                tray: try c.decodeIfPresent(Bool.self, forKey: .tray) ?? true,
                lock: try c.decodeIfPresent(Bool.self, forKey: .lock) ?? true,
                haptics: try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? true)
        }
    }

    struct Home: Decodable, Equatable {
        var app: String
        var workspace: Int
        var scratchpad: Int?
    }

    struct Scratchpads: Decodable, Equatable {
        var tile: Bool
        var inset: Double
        var names: [String: String]
    }

    struct Monitor: Decodable, Equatable {
        var name: String
        var workspaces: [Int]
        var gapsOut: Double?
        var maxSplits: Int?
        var tile: Bool
    }

    struct Overlay: Decodable, Equatable {
        var appearance: String
        var accent: String?
    }

    struct Status: Decodable, Equatable {
        var exportState: Bool
        var onChange: String?
    }

    struct Animations: Decodable, Equatable {
        var workspaceSwitch: String = "Cut"
        var workspaceSwitchMs: Int = 220
    }

    struct Floating: Decodable, Equatable {
        var app: String
        var float: Bool
        var titleIs: String?
        var titleContains: String?
    }

    struct Rules: Decodable, Equatable {
        var homes: [Home]
        var floating: [Floating]
        var neverTile: [String]
    }

    struct Bind: Equatable {
        var mods: [String]
        var key: String
        var action: XenithAction
    }

    var schema: Int
    var input: Input
    var general: General
    var decoration: Decoration
    var notch: Notch
    var binds: [Bind]
    var unreadBinds: [Int]
    var rules: Rules
    var workspaceNames: [String: String]
    var scratchpads: Scratchpads
    var monitors: [Monitor]
    var overlay: Overlay
    var status: Status
    var animations: Animations

    private enum Keys: String, CodingKey {
        case schema, input, general, decoration, notch, binds, rules, workspaceNames
        case scratchpads, monitors, overlay, status, animations
    }

    static let supportedSchema = 1

    static func decode(_ data: Data) throws -> XenithConfigDocument {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(XenithConfigDocument.self, from: data)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        schema = try c.decode(Int.self, forKey: .schema)
        guard schema <= Self.supportedSchema else {
            throw DecodingError.dataCorruptedError(
                forKey: .schema, in: c,
                debugDescription: "schema \(schema) is newer than this OsXLand understands (\(Self.supportedSchema))")
        }
        input = try c.decode(Input.self, forKey: .input)
        general = try c.decode(General.self, forKey: .general)
        decoration = try c.decode(Decoration.self, forKey: .decoration)
        notch = try c.decode(Notch.self, forKey: .notch)
        rules = try c.decode(Rules.self, forKey: .rules)
        workspaceNames = try c.decode([String: String].self, forKey: .workspaceNames)
        scratchpads = try c.decode(Scratchpads.self, forKey: .scratchpads)
        monitors = try c.decode([Monitor].self, forKey: .monitors)
        overlay = try c.decode(Overlay.self, forKey: .overlay)
        status = try c.decode(Status.self, forKey: .status)
        animations = try c.decodeIfPresent(Animations.self, forKey: .animations) ?? Animations()
        let raw = try c.decode([RawBind].self, forKey: .binds)
        var binds: [Bind] = []
        var unread: [Int] = []
        for (index, bind) in raw.enumerated() {
            if let action = bind.action { binds.append(Bind(mods: bind.mods, key: bind.key, action: action)) }
            else { unread.append(index) }
        }
        self.binds = binds
        self.unreadBinds = unread
    }

    private struct RawBind: Decodable {
        var mods: [String]
        var key: String
        var action: XenithAction?

        private enum Keys: String, CodingKey { case mods, key, action }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            mods = try c.decode([String].self, forKey: .mods)
            key = try c.decode(String.self, forKey: .key)
            action = try? c.decode(XenithAction.self, forKey: .action)
        }
    }
}

enum XenithAction: Equatable, Decodable {
    case moveFocus(String)
    case swapWindow(String)
    case resize(String)
    case moveToMonitor(String)
    case cycleFocus(Int)
    case workspace(Int)
    case moveToWorkspace(Int)
    case moveToWorkspaceAndFollow(Int)
    case cycleWorkspace(Int)
    case customScratchpad(Int)
    case app(String)
    case exec(run: String, label: String)
    case plain(String)

    static let plainNames: Set<String> = [
        "MoveToEmptyWorkspace", "ToggleFloating", "ToggleSplit", "Maximize", "Close", "FocusFloating",
        "FocusMenuBar", "Scratchpad", "MoveToScratchpad", "ShowKeybinds", "Overview", "ToggleNotch",
        "PauseTiling", "SaveLayout", "RestoreLayout", "RetileAll",
    ]

    private struct Name: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct Command: Decodable {
        var run: String
        var label: String?
    }

    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            guard Self.plainNames.contains(name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "unknown action \(name)"))
            }
            self = .plain(name)
            return
        }
        let c = try decoder.container(keyedBy: Name.self)
        guard c.allKeys.count == 1, let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "an action has one name"))
        }
        func text() throws -> String { try c.decode(String.self, forKey: key) }
        func number() throws -> Int { try c.decode(Int.self, forKey: key) }
        switch key.stringValue {
        case "MoveFocus": self = .moveFocus(try text())
        case "SwapWindow": self = .swapWindow(try text())
        case "Resize": self = .resize(try text())
        case "MoveToMonitor": self = .moveToMonitor(try text())
        case "CycleFocus": self = .cycleFocus(try number())
        case "Workspace": self = .workspace(try number())
        case "MoveToWorkspace": self = .moveToWorkspace(try number())
        case "MoveToWorkspaceAndFollow": self = .moveToWorkspaceAndFollow(try number())
        case "CycleWorkspace": self = .cycleWorkspace(try number())
        case "CustomScratchpad": self = .customScratchpad(try number())
        case "App": self = .app(try text())
        case "Exec":
            let command = try c.decode(Command.self, forKey: key)
            self = .exec(run: command.run, label: command.label ?? "")
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unknown action \(key.stringValue)"))
        }
    }
}
