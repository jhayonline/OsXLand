import Foundation

enum XenithStarter {
    static func manifest(libraryPath: String) -> String {
        """
        [package]
        name = "osxland-config"
        version = "0.1.0"
        edition = "2027"

        [dependencies]
        osxland = { path = "\(libraryPath)" }

        """
    }

    struct Source {
        var keybinds: [Keybind]
        var superKey: SuperKey
        var doubleTapSuperTogglesCapsLock: Bool
        var focusFollowsMouse: Bool
        var mouseHoverPollHz: Int
        var swipeBetweenWorkspaces: Bool
        var swipeDirection: SwipeDirection
        var gapSize: CGFloat
        var outerPadding: CGFloat
        var keepCursorOnWorkspaceSwitch: Bool
        var keepFloatingWindowsInFront: Bool
        var restoreLayoutOnLaunch: Bool
        var focusBracketStyle: FocusBracketStyle
        var focusBracketColorHex: String?
        var floatingBorderColorHex: String?
        var windowCornerRadius: CGFloat?
        var showFocusBorder: Bool
        var focusBorderColorHex: String?
        var focusBorderFlash: Bool
        var animateFocusIndicator: Bool
        var dimInactiveWindows: Bool
        var dimIntensity: Double
        var chromeFadeDurationSec: Double
        var showNotch: Bool
        var notchOpensOnHover: Bool
        var notchShowsScreenshots: Bool
        var windowRules: [WindowRule]
        var floatingRules: [FloatingRule]
        var excludedBundleIDs: Set<String>
        var workspaceNames: [String: String]
    }

    static func source(of c: UserConfig) -> Source {
        Source(keybinds: c.keybinds, superKey: c.superKey,
               doubleTapSuperTogglesCapsLock: c.doubleTapSuperTogglesCapsLock,
               focusFollowsMouse: c.focusFollowsMouse, mouseHoverPollHz: c.mouseHoverPollHz,
               swipeBetweenWorkspaces: c.swipeBetweenWorkspaces, swipeDirection: c.swipeDirection,
               gapSize: c.gapSize, outerPadding: c.outerPadding,
               keepCursorOnWorkspaceSwitch: c.keepCursorOnWorkspaceSwitch,
               keepFloatingWindowsInFront: c.keepFloatingWindowsInFront,
               restoreLayoutOnLaunch: c.restoreLayoutOnLaunch, focusBracketStyle: c.focusBracketStyle,
               focusBracketColorHex: c.focusBracketColorHex, floatingBorderColorHex: c.floatingBorderColorHex,
               windowCornerRadius: c.windowCornerRadiusOverride, showFocusBorder: c.showFocusBorder,
               focusBorderColorHex: c.focusBorderColorHex, focusBorderFlash: c.focusBorderFlash,
               animateFocusIndicator: c.animateFocusIndicator, dimInactiveWindows: c.dimInactiveWindows,
               dimIntensity: c.dimIntensity, chromeFadeDurationSec: c.chromeFadeDurationSec,
               showNotch: c.showNotch, notchOpensOnHover: c.notchOpensOnHover,
               notchShowsScreenshots: c.notchShowsScreenshots, windowRules: c.windowRules,
               floatingRules: c.floatingRules, excludedBundleIDs: c.excludedBundleIDs,
               workspaceNames: c.workspaceNames)
    }

    static func render(_ s: Source) -> String {
        var binds = s.keybinds
        var sections: [(name: String, body: String)] = []
        for (name, keys) in directionKeySets {
            if let section = directionSection(name: name, keys: keys, binds: &binds) { sections.append(section) }
        }
        if let section = workspaceSection(binds: &binds) { sections.append(section) }
        var leftovers: [String] = []
        for bind in binds {
            if let line = literal(bind) { leftovers.append("        \(line),") }
        }
        if !leftovers.isEmpty {
            sections.append(("other", """
            function other() -> list<Bind> {
                return [
            \(leftovers.joined(separator: "\n"))
                ]
            }
            """))
        }

        var fields: [String] = []
        func section(_ name: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            fields.append("        \(name): { \(items.joined(separator: ", ")) },")
        }
        var input: [String] = []
        if s.superKey != .capsLock, let name = XenithTranslation.superKeys.first(where: { $0.value == s.superKey })?.key {
            input.append("super_key: \(name)")
        }
        if s.doubleTapSuperTogglesCapsLock { input.append("double_tap_super_toggles_caps_lock: true") }
        if !s.focusFollowsMouse { input.append("focus_follows_mouse: false") }
        if s.mouseHoverPollHz != 120 { input.append("hover_rate_hz: \(s.mouseHoverPollHz)") }
        if !s.swipeBetweenWorkspaces { input.append("swipe_between_workspaces: false") }
        if s.swipeDirection == .natural { input.append("natural_swipe: true") }
        section("input", input)

        var general = ["gaps_in: \(Int(s.gapSize))", "gaps_out: \(Int(s.outerPadding))"]
        if s.keepCursorOnWorkspaceSwitch { general.append("keep_cursor_on_workspace_switch: true") }
        if s.keepFloatingWindowsInFront { general.append("keep_floating_in_front: true") }
        if s.restoreLayoutOnLaunch { general.append("restore_layout_on_launch: true") }
        section("general", general)

        var decoration: [String] = []
        switch s.focusBracketStyle {
        case .lens: decoration.append("focus: Lens")
        case .rounded: decoration.append("focus: Corners")
        case .off: decoration.append("focus: Off")
        }
        if let hex = s.focusBracketColorHex, hex.uppercased() != "000000" { decoration.append("focus_color: \"#\(hex)\"") }
        if let hex = s.floatingBorderColorHex { decoration.append("floating_color: Some(\"#\(hex)\")") }
        if let r = s.windowCornerRadius { decoration.append("rounding: Some(\(Int(r)))") }
        if s.showFocusBorder { decoration.append("border: true") }
        if let hex = s.focusBorderColorHex { decoration.append("border_color: Some(\"#\(hex)\")") }
        if !s.focusBorderFlash { decoration.append("flash_on_focus: false") }
        if !s.animateFocusIndicator { decoration.append("animate: false") }
        if !s.dimInactiveWindows { decoration.append("dim_inactive: false") }
        if abs(s.dimIntensity - 0.135) > 0.0001 { decoration.append("dim_strength: \(s.dimIntensity)") }
        if abs(s.chromeFadeDurationSec - 0.13) > 0.0001 { decoration.append("fade_seconds: \(s.chromeFadeDurationSec)") }
        section("decoration", decoration)

        var notch: [String] = []
        if !s.showNotch { notch.append("enabled: false") }
        if !s.notchOpensOnHover { notch.append("open_on_hover: false") }
        if !s.notchShowsScreenshots { notch.append("screenshots: false") }
        section("notch", notch)

        fields.append("        binds: \(sections.map { "\($0.name)()" }.joined(separator: " + ")),")

        var rules: [String] = []
        if !s.windowRules.isEmpty {
            let homes = s.windowRules.map { "{ app: \(quote($0.bundleID)), workspace: \($0.workspace) }" }
            rules.append("homes: [\(homes.joined(separator: ", "))]")
        }
        if !s.floatingRules.isEmpty {
            let floating = s.floatingRules.map { rule -> String in
                var parts = ["app: \(quote(rule.bundleID))"]
                if rule.action == .tile { parts.append("float: false") }
                switch rule.match {
                case .titleIs(let t)?: parts.append("title_is: Some(\(quote(t)))")
                case .titleContains(let t)?: parts.append("title_contains: Some(\(quote(t)))")
                case nil: break
                }
                return "{ \(parts.joined(separator: ", ")) }"
            }
            rules.append("floating: [\(floating.joined(separator: ", "))]")
        }
        let defaultNeverTile: Set<String> = ["com.apple.FaceTime", "com.apple.systempreferences"]
        if s.excludedBundleIDs != defaultNeverTile {
            rules.append("never_tile: [\(s.excludedBundleIDs.sorted().map(quote).joined(separator: ", "))]")
        }
        section("rules", rules)

        if !s.workspaceNames.isEmpty {
            let names = s.workspaceNames.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }
                .map { "\(quote($0.key)): \(quote($0.value))" }
            fields.append("        workspace_names: { \(names.joined(separator: ", ")) },")
        }

        return """
        grab { Config, Bind, Key, Direction, digit, emit } from "osxland"

        # OsXLand reads this file. Save it and OsXLand reloads within a second.
        # Mods are Super, Shift, Ctrl, Alt and Cmd. Apps go by name ("Ghostty") or bundle id.

        function main() -> i32 {
            return emit(Config {
        \(fields.joined(separator: "\n"))
            })
        }

        \(sections.map(\.body).joined(separator: "\n\n"))

        """
    }

    private static let directionKeySets: [(String, [(Direction, String)])] = [
        ("arrows", [(.left, "ArrowLeft"), (.down, "ArrowDown"), (.up, "ArrowUp"), (.right, "ArrowRight")]),
        ("vim_keys", [(.left, "H"), (.down, "J"), (.up, "K"), (.right, "L")]),
    ]

    private static func directionAction(_ action: Action) -> (String, Direction)? {
        switch action {
        case .focusDirection(let d): return ("MoveFocus", d)
        case .swapDirection(let d): return ("SwapWindow", d)
        case .resizeDirection(let d): return ("Resize", d)
        case .moveWindowToMonitor(let d): return ("MoveToMonitor", d)
        default: return nil
        }
    }

    private static func directionSection(name: String, keys: [(Direction, String)],
                                         binds: inout [Keybind]) -> (name: String, body: String)? {
        let codes = keys.map { ($0.0, XenithTranslation.keyCodes[$0.1]!) }
        var combos: [(ModifierFlags, String)] = []
        var used = Set<Int>()
        for (index, bind) in binds.enumerated() where !used.contains(index) {
            guard let (verb, _) = directionAction(bind.action),
                  !combos.contains(where: { $0.0 == bind.modifiers && $0.1 == verb }) else { continue }
            var members: [Int] = []
            for (direction, code) in codes {
                if let i = binds.firstIndex(where: { b in
                    b.modifiers == bind.modifiers && b.keyCode == code
                        && directionAction(b.action).map { $0.0 == verb && $0.1 == direction } == true
                }) { members.append(i) }
            }
            guard members.count == 4 else { continue }
            combos.append((bind.modifiers, verb))
            used.formUnion(members)
        }
        guard !combos.isEmpty else { return nil }
        binds = binds.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        let pairs = keys.map { "(\($0.1), \(directionName($0.0)))" }.joined(separator: ", ")
        let lines = combos.map { "        { mods: \(mods($0.0)), key: pair[0], action: \($0.1)(pair[1]) }," }
        return (name, """
        function \(name)() -> list<Bind> {
            let keys: list<tuple<Key, Direction>> = [\(pairs)]
            return keys.flat_map(fn(pair: tuple<Key, Direction>) -> list<Bind> => [
        \(lines.joined(separator: "\n"))
            ])
        }
        """)
    }

    private static func workspaceAction(_ action: Action) -> (String, Int)? {
        switch action {
        case .switchWorkspace(let n): return ("Workspace", n)
        case .moveToWorkspace(let n): return ("MoveToWorkspace", n)
        case .moveToWorkspaceAndFollow(let n): return ("MoveToWorkspaceAndFollow", n)
        default: return nil
        }
    }

    private static func digitCode(_ n: Int) -> UInt16 {
        XenithTranslation.keyCodes["Digit\(n % 10)"]!
    }

    private static func workspaceSection(binds: inout [Keybind]) -> (name: String, body: String)? {
        var combos: [(ModifierFlags, String)] = []
        var used = Set<Int>()
        for bind in binds {
            guard let (verb, _) = workspaceAction(bind.action),
                  !combos.contains(where: { $0.0 == bind.modifiers && $0.1 == verb }) else { continue }
            var members: [Int] = []
            for n in Constants.workspaceRange {
                if let i = binds.firstIndex(where: { b in
                    b.modifiers == bind.modifiers && b.keyCode == digitCode(n)
                        && workspaceAction(b.action).map { $0.0 == verb && $0.1 == n } == true
                }) { members.append(i) }
            }
            guard members.count == Constants.workspaceRange.count else { continue }
            combos.append((bind.modifiers, verb))
            used.formUnion(members)
        }
        guard !combos.isEmpty else { return nil }
        binds = binds.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        let lines = combos.map { "        { mods: \(mods($0.0)), key: digit(i), action: \($0.1)(i) }," }
        return ("workspaces", """
        function workspaces() -> list<Bind> {
            return range(1, 11).flat_map(fn(i: i32) -> list<Bind> => [
        \(lines.joined(separator: "\n"))
            ])
        }
        """)
    }

    static func literal(_ bind: Keybind) -> String? {
        guard let key = XenithTranslation.keyCodes.first(where: { $0.value == bind.keyCode })?.key,
              let action = expression(bind.action) else { return nil }
        return "{ mods: \(mods(bind.modifiers)), key: \(key), action: \(action) }"
    }

    static func expression(_ action: Action) -> String? {
        switch action {
        case .focusDirection(let d): return "MoveFocus(\(directionName(d)))"
        case .swapDirection(let d): return "SwapWindow(\(directionName(d)))"
        case .resizeDirection(let d): return "Resize(\(directionName(d)))"
        case .moveWindowToMonitor(let d): return "MoveToMonitor(\(directionName(d)))"
        case .cycleWindowFocus(let n): return "CycleFocus(\(n))"
        case .switchWorkspace(let n): return "Workspace(\(n))"
        case .moveToWorkspace(let n): return "MoveToWorkspace(\(n))"
        case .moveToWorkspaceAndFollow(let n): return "MoveToWorkspaceAndFollow(\(n))"
        case .cycleWorkspace(let n): return "CycleWorkspace(\(n))"
        case .toggleCustomScratchpad(let n): return "CustomScratchpad(\(n))"
        case .launchApp(let id): return "App(\(quote(id)))"
        case .runCommand(let label, let command):
            return label == command || label.isEmpty
                ? "Exec({ run: \(quote(command)) })"
                : "Exec({ run: \(quote(command)), label: \(quote(label)) })"
        case .moveToNextEmptyWorkspace: return "MoveToEmptyWorkspace"
        case .toggleFloating: return "ToggleFloating"
        case .toggleSplit: return "ToggleSplit"
        case .toggleMaximize: return "Maximize"
        case .closeWindow: return "Close"
        case .focusFloating: return "FocusFloating"
        case .focusMenuBar: return "FocusMenuBar"
        case .toggleScratchpad: return "Scratchpad"
        case .moveToScratchpad: return "MoveToScratchpad"
        case .showKeybinds: return "ShowKeybinds"
        case .showWorkspaceOverview: return "Overview"
        case .showWindowRules: return "WindowRules"
        case .toggleTiling: return "PauseTiling"
        case .saveLayout: return "SaveLayout"
        case .restoreLayout: return "RestoreLayout"
        case .retileAll: return "RetileAll"
        }
    }

    static func mods(_ flags: ModifierFlags) -> String {
        var names: [String] = []
        if flags.contains(.superKey) { names.append("Super") }
        if flags.contains(.shift) { names.append("Shift") }
        if flags.contains(.control) { names.append("Ctrl") }
        if flags.contains(.option) { names.append("Alt") }
        if flags.contains(.command) { names.append("Cmd") }
        return "[\(names.joined(separator: ", "))]"
    }

    static func directionName(_ d: Direction) -> String {
        switch d {
        case .left: return "Left"
        case .right: return "Right"
        case .up: return "Up"
        case .down: return "Down"
        }
    }

    static func quote(_ text: String) -> String {
        var out = "\""
        for ch in text {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "\n": out += "\\n"
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    enum CreateError: Error { case exists }

    static func create(from config: UserConfig, loader: XenithConfigLoader) throws {
        let fm = FileManager.default
        let dir = loader.configDirectory
        guard !fm.fileExists(atPath: dir.appendingPathComponent("xenith.toml").path) else { throw CreateError.exists }
        loader.installLibrary()
        try fm.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        let main = dir.appendingPathComponent("src/main.xen")
        if !fm.fileExists(atPath: main.path) {
            try render(source(of: config)).write(to: main, atomically: true, encoding: .utf8)
        }
        try manifest(libraryPath: loader.libraryDirectory.path)
            .write(to: dir.appendingPathComponent("xenith.toml"), atomically: true, encoding: .utf8)
    }
}
