import Carbon
import Foundation

struct XenithSettings: Equatable {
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
    var notchAirDrop: Bool = true
    var notchFeatures = NotchFeatures()
    var windowRules: [WindowRule]
    var floatingRules: [FloatingRule]
    var excludedBundleIDs: Set<String>
    var workspaceNames: [String: String]
    var launchAtLogin: Bool?
    var betaUpdates: Bool? = nil
    var externalControlEnabled: Bool
    var focusBracketRadius: CGFloat?
    var focusBracketThickness: CGFloat?
    var focusBracketLength: CGFloat?
    var scratchpadTileByDefault: Bool
    var scratchpadRegionInset: CGFloat
    var scratchpads: [ScratchpadDefinition]
    var monitors: Monitors?
    var overlayAppearance: OverlayAppearance
    var overlayAccentHex: String?
    var statusExportEnabled: Bool
    var statusHookCommand: String?
    var workspaceSlideSeconds: TimeInterval?

    struct Monitors: Equatable {
        var workspaces: [String: [Int]]
        var outerPadding: [String: EdgePadding]
        var maxSplits: [String: Int]
        var disabled: Set<String>
    }
}

enum XenithTranslation {
    typealias AppResolver = (String) -> String?

    static func settings(from doc: XenithConfigDocument,
                         resolveApp: AppResolver = InstalledApps.bundleID(for:)) -> (XenithSettings, [String]) {
        var problems: [String] = doc.unreadBinds.map { "bind \($0 + 1): this OsXLand doesn't know its action" }
        var binds: [Keybind] = []
        var taken: [String: Int] = [:]
        for (index, bind) in doc.binds.enumerated() {
            let n = index + 1
            guard let keyCode = keyCodes[bind.key] else {
                problems.append("bind \(n): unknown key \(bind.key)"); continue
            }
            guard let modifiers = modifiers(bind.mods) else {
                problems.append("bind \(n): unknown modifier in \(bind.mods.joined(separator: "+"))"); continue
            }
            let action: Action
            switch self.action(bind.action, resolveApp: resolveApp) {
            case .success(let a): action = a
            case .failure(let reason): problems.append("bind \(n): \(reason)"); continue
            }
            let keybind = Keybind(keyCode: keyCode, modifiers: modifiers, action: action)
            if let first = taken[keybind.id] {
                problems.append("bind \(n): \(chord(bind)) is already bound by bind \(first)"); continue
            }
            taken[keybind.id] = n
            binds.append(keybind)
        }

        var rules: [WindowRule] = []
        for home in doc.rules.homes {
            if let pad = home.scratchpad {
                guard let id = scratchpadID(number: pad) else {
                    problems.append("home for \(home.app): scratchpad \(pad) must be 0 (main) or more"); continue
                }
                guard let bundle = bundleID(home.app, resolveApp: resolveApp) else {
                    problems.append("home for \(home.app): no such app"); continue
                }
                rules.append(WindowRule(bundleID: bundle, workspace: id.workspace))
                continue
            }
            guard Constants.workspaceRange.contains(home.workspace) else {
                problems.append("home for \(home.app): workspace \(home.workspace) is not 1–10"); continue
            }
            guard let id = bundleID(home.app, resolveApp: resolveApp) else {
                problems.append("home for \(home.app): no such app"); continue
            }
            rules.append(WindowRule(bundleID: id, workspace: home.workspace))
        }
        var floating: [FloatingRule] = []
        for rule in doc.rules.floating {
            guard let id = bundleID(rule.app, resolveApp: resolveApp) else {
                problems.append("floating rule for \(rule.app): no such app"); continue
            }
            let match: FloatingRule.Match? = rule.titleIs.map(FloatingRule.Match.titleIs)
                ?? rule.titleContains.map(FloatingRule.Match.titleContains)
            floating.append(FloatingRule(bundleID: id, action: rule.float ? .float : .tile, match: match))
        }
        let neverTile = Set(doc.rules.neverTile.compactMap { bundleID($0, resolveApp: resolveApp) })

        var definitions: [ScratchpadDefinition] = []
        for (key, name) in doc.scratchpads.names.sorted(by: { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }) {
            guard let n = Int(key), let id = scratchpadID(number: n), !id.isMain else {
                problems.append("scratchpad name \(key): use 1 or more"); continue
            }
            definitions.append(ScratchpadDefinition(id: id.workspace, name: ScratchpadDefinition.savedName(name)))
        }
        definitions = ScratchpadConfig.reconcile(definitions: definitions, rules: rules, keybinds: binds)

        var monitors: XenithSettings.Monitors?
        if !doc.monitors.isEmpty {
            var m = XenithSettings.Monitors(workspaces: [:], outerPadding: [:], maxSplits: [:], disabled: [])
            for monitor in doc.monitors {
                let bad = monitor.workspaces.filter { !Constants.workspaceRange.contains($0) }
                if !bad.isEmpty { problems.append("monitor \(monitor.name): workspace \(bad[0]) is not 1–10") }
                let good = monitor.workspaces.filter(Constants.workspaceRange.contains)
                if !good.isEmpty { m.workspaces[monitor.name] = good }
                if let gap = monitor.gapsOut {
                    let g = CGFloat(max(0, gap))
                    m.outerPadding[monitor.name] = EdgePadding(top: g, left: g, bottom: g, right: g)
                }
                if let splits = monitor.maxSplits { m.maxSplits[monitor.name] = max(1, splits) }
                if !monitor.tile { m.disabled.insert(monitor.name) }
            }
            monitors = m
        }

        let d = doc.decoration
        let settings = XenithSettings(
            keybinds: binds,
            superKey: superKeys[doc.input.superKey] ?? {
                problems.append("unknown super_key \(doc.input.superKey); using CapsLock"); return .capsLock
            }(),
            doubleTapSuperTogglesCapsLock: doc.input.doubleTapSuperTogglesCapsLock,
            focusFollowsMouse: doc.input.focusFollowsMouse,
            mouseHoverPollHz: max(1, doc.input.hoverRateHz),
            swipeBetweenWorkspaces: doc.input.swipeBetweenWorkspaces,
            swipeDirection: doc.input.naturalSwipe ? .natural : .inverted,
            gapSize: CGFloat(max(0, doc.general.gapsIn)),
            outerPadding: CGFloat(max(0, doc.general.gapsOut)),
            keepCursorOnWorkspaceSwitch: doc.general.keepCursorOnWorkspaceSwitch,
            keepFloatingWindowsInFront: doc.general.keepFloatingInFront,
            restoreLayoutOnLaunch: doc.general.restoreLayoutOnLaunch,
            focusBracketStyle: ["Lens": .lens, "Corners": .rounded, "Off": .off][d.focus] ?? .lens,
            focusBracketColorHex: hex(d.focusColor, "focus_color", &problems),
            floatingBorderColorHex: d.floatingColor.flatMap { hex($0, "floating_color", &problems) },
            windowCornerRadius: d.rounding.map { CGFloat(max(0, $0)) },
            showFocusBorder: d.border,
            focusBorderColorHex: d.borderColor.flatMap { hex($0, "border_color", &problems) },
            focusBorderFlash: d.flashOnFocus,
            animateFocusIndicator: d.animate,
            dimInactiveWindows: d.dimInactive,
            dimIntensity: min(1, max(0, d.dimStrength)),
            chromeFadeDurationSec: min(2, max(0, d.fadeSeconds)),
            showNotch: doc.notch.enabled,
            notchOpensOnHover: doc.notch.openOnHover,
            notchShowsScreenshots: doc.notch.screenshots,
            notchAirDrop: doc.notch.airdrop,
            notchFeatures: doc.notch.features,
            windowRules: rules,
            floatingRules: floating,
            excludedBundleIDs: neverTile,
            workspaceNames: doc.workspaceNames.filter { Int($0.key).map(Constants.workspaceRange.contains) == true },
            launchAtLogin: doc.general.launchAtLogin,
            betaUpdates: doc.general.betaUpdates,
            externalControlEnabled: doc.general.acceptLinks,
            focusBracketRadius: d.cornerRadius.map { CGFloat(max(0, $0)) },
            focusBracketThickness: d.cornerThickness.map { CGFloat(max(0.5, $0)) },
            focusBracketLength: d.cornerLength.map { CGFloat(max(1, $0)) },
            scratchpadTileByDefault: doc.scratchpads.tile,
            scratchpadRegionInset: CGFloat(min(0.4, max(0, doc.scratchpads.inset))),
            scratchpads: definitions,
            monitors: monitors,
            overlayAppearance: ["System": .system, "Light": .light, "Dark": .dark][doc.overlay.appearance] ?? .system,
            overlayAccentHex: doc.overlay.accent.flatMap { hex($0, "overlay accent", &problems) },
            statusExportEnabled: doc.status.exportState,
            statusHookCommand: doc.status.onChange.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 },
            workspaceSlideSeconds: workspaceSlide(doc.animations, &problems))
        return (settings, problems)
    }

    static let slideMilliseconds = 50...1000

    static func workspaceSlide(_ a: XenithConfigDocument.Animations, _ problems: inout [String]) -> TimeInterval? {
        switch a.workspaceSwitch {
        case "Cut":
            return nil
        case "Slide":
            let ms = min(slideMilliseconds.upperBound, max(slideMilliseconds.lowerBound, a.workspaceSwitchMs))
            if ms != a.workspaceSwitchMs {
                problems.append("workspace_switch_ms: \(a.workspaceSwitchMs) is outside \(slideMilliseconds.lowerBound)–\(slideMilliseconds.upperBound); using \(ms)")
            }
            return TimeInterval(ms) / 1000
        default:
            problems.append("workspace_switch: \(a.workspaceSwitch) is not Cut or Slide; using Cut")
            return nil
        }
    }

    static func scratchpadID(number: Int) -> ScratchpadID? {
        guard number >= 0 else { return nil }
        return number == 0 ? .main : ScratchpadID(workspace: ScratchpadID.firstCustom - 1 + number)
    }

    static func chord(_ bind: XenithConfigDocument.Bind) -> String {
        (bind.mods + [bind.key]).joined(separator: "+")
    }

    private static func hex(_ text: String, _ field: String, _ problems: inout [String]) -> String? {
        let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, UInt32(digits, radix: 16) != nil else {
            problems.append("\(field): \(text) is not a colour like #1A2B3C"); return nil
        }
        return digits.uppercased()
    }

    private static func bundleID(_ app: String, resolveApp: AppResolver) -> String? {
        InstalledApps.looksLikeBundleID(app) ? app : resolveApp(app)
    }

    private static func modifiers(_ names: [String]) -> ModifierFlags? {
        var flags = ModifierFlags()
        for name in names {
            switch name {
            case "Super": flags.insert(.superKey)
            case "Shift": flags.insert(.shift)
            case "Ctrl": flags.insert(.control)
            case "Alt": flags.insert(.option)
            case "Cmd": flags.insert(.command)
            default: return nil
            }
        }
        return flags
    }

    private static func direction(_ name: String) -> Direction? {
        ["Left": .left, "Right": .right, "Up": .up, "Down": .down][name]
    }

    private static func action(_ action: XenithAction, resolveApp: AppResolver) -> Result<Action, ActionProblem> {
        func dir(_ name: String, _ make: (Direction) -> Action) -> Result<Action, ActionProblem> {
            direction(name).map { .success(make($0)) } ?? .failure(ActionProblem("unknown direction \(name)"))
        }
        func workspace(_ n: Int, _ make: (Int) -> Action) -> Result<Action, ActionProblem> {
            Constants.workspaceRange.contains(n) ? .success(make(n)) : .failure(ActionProblem("workspace \(n) is not 1–10"))
        }
        switch action {
        case .moveFocus(let d): return dir(d, Action.focusDirection)
        case .swapWindow(let d): return dir(d, Action.swapDirection)
        case .resize(let d): return dir(d, Action.resizeDirection)
        case .moveToMonitor(let d): return dir(d, Action.moveWindowToMonitor)
        case .cycleFocus(let step): return .success(.cycleWindowFocus(step))
        case .workspace(let n): return workspace(n, Action.switchWorkspace)
        case .moveToWorkspace(let n): return workspace(n, Action.moveToWorkspace)
        case .moveToWorkspaceAndFollow(let n): return workspace(n, Action.moveToWorkspaceAndFollow)
        case .cycleWorkspace(let step): return .success(.cycleWorkspace(step))
        case .customScratchpad(let n):
            guard let id = scratchpadID(number: n), !id.isMain else {
                return .failure(ActionProblem("scratchpad \(n) must be 1 or more"))
            }
            return .success(.toggleCustomScratchpad(id.workspace))
        case .app(let app):
            guard let id = bundleID(app, resolveApp: resolveApp) else { return .failure(ActionProblem("no app named \(app)")) }
            return .success(.launchApp(bundleID: id))
        case .exec(let run, let label):
            guard !run.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure(ActionProblem("Exec needs a command")) }
            return .success(.runCommand(label: label.isEmpty ? run : label, command: run))
        case .plain(let name):
            let plain: [String: Action] = [
                "MoveToEmptyWorkspace": .moveToNextEmptyWorkspace, "ToggleFloating": .toggleFloating,
                "ToggleSplit": .toggleSplit, "Maximize": .toggleMaximize, "Close": .closeWindow,
                "FocusFloating": .focusFloating, "FocusMenuBar": .focusMenuBar, "Scratchpad": .toggleScratchpad,
                "MoveToScratchpad": .moveToScratchpad, "ShowKeybinds": .showKeybinds,
                "Overview": .showWorkspaceOverview, "ToggleNotch": .toggleNotch, "PauseTiling": .toggleTiling,
                "SaveLayout": .saveLayout, "RestoreLayout": .restoreLayout, "RetileAll": .retileAll,
            ]
            return plain[name].map { .success($0) } ?? .failure(ActionProblem("unknown action \(name)"))
        }
    }

    struct ActionProblem: Error, Equatable, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static let superKeys: [String: SuperKey] = [
        "CapsLock": .capsLock, "Tab": .tab, "Grave": .grave, "Backslash": .backslash,
        "F13": .f13, "F14": .f14, "F15": .f15, "F16": .f16, "F17": .f17, "F18": .f18, "F19": .f19, "F20": .f20,
        "LeftShift": .leftShift, "RightShift": .rightShift, "LeftCtrl": .leftControl, "RightCtrl": .rightControl,
        "LeftAlt": .leftOption, "RightAlt": .rightOption, "LeftCmd": .leftCommand, "RightCmd": .rightCommand,
    ]

    static let keyCodes: [String: UInt16] = {
        var codes: [String: Int] = [
            "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E, "F": kVK_ANSI_F,
            "G": kVK_ANSI_G, "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L,
            "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O, "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R,
            "S": kVK_ANSI_S, "T": kVK_ANSI_T, "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
            "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z,
            "Digit0": kVK_ANSI_0, "Digit1": kVK_ANSI_1, "Digit2": kVK_ANSI_2, "Digit3": kVK_ANSI_3,
            "Digit4": kVK_ANSI_4, "Digit5": kVK_ANSI_5, "Digit6": kVK_ANSI_6, "Digit7": kVK_ANSI_7,
            "Digit8": kVK_ANSI_8, "Digit9": kVK_ANSI_9,
            "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5, "F6": kVK_F6, "F7": kVK_F7,
            "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12, "F13": kVK_F13,
            "F14": kVK_F14, "F15": kVK_F15, "F16": kVK_F16, "F17": kVK_F17, "F18": kVK_F18, "F19": kVK_F19,
            "F20": kVK_F20,
            "Return": kVK_Return, "Space": kVK_Space, "Tab": kVK_Tab, "Escape": kVK_Escape, "Backspace": kVK_Delete,
            "ArrowLeft": kVK_LeftArrow, "ArrowRight": kVK_RightArrow, "ArrowUp": kVK_UpArrow, "ArrowDown": kVK_DownArrow,
            "Minus": kVK_ANSI_Minus, "Equal": kVK_ANSI_Equal, "Comma": kVK_ANSI_Comma, "Period": kVK_ANSI_Period,
            "Slash": kVK_ANSI_Slash, "Semicolon": kVK_ANSI_Semicolon, "Quote": kVK_ANSI_Quote, "Grave": kVK_ANSI_Grave,
            "BracketLeft": kVK_ANSI_LeftBracket, "BracketRight": kVK_ANSI_RightBracket, "Backslash": kVK_ANSI_Backslash,
        ]
        return codes.mapValues { UInt16($0) }
    }()
}

enum InstalledApps {
    static func looksLikeBundleID(_ text: String) -> Bool {
        text.contains(".") && !text.contains(" ") && !text.contains("/")
    }

    static func bundleID(for name: String) -> String? {
        let fm = FileManager.default
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       "/Applications/Utilities", "/System/Library/CoreServices",
                       (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
        for folder in folders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).app")
            if fm.fileExists(atPath: url.path), let id = Bundle(url: url)?.bundleIdentifier { return id }
        }
        return nil
    }
}
