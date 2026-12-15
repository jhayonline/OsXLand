// Default keybind table that ships with OsXLand. Any new default
// action goes here. `UserConfig.mergeNewDefaults` offers each one to an
// existing config once, at load time, so users who upgrade pick up new
// defaults without resetting their customizations, and a default they
// delete stays deleted.

import Carbon

extension Keybind {
    /// Built-in keybind set seeded into a fresh user config and
    /// merged into existing configs on upgrade. Mirrored by hand in
    /// the README's default keybinds table.
    static let defaults: [Keybind] = {
        var binds: [Keybind] = []

        // super (caps lock) + arrow: focus direction
        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: .superKey,
                             action: .focusDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: .superKey,
                             action: .focusDirection(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: .superKey,
                             action: .focusDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: .superKey,
                             action: .focusDirection(.down)))

        // super + h j k l: focus direction, the vim way
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_H), modifiers: .superKey,
                             action: .focusDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_J), modifiers: .superKey,
                             action: .focusDirection(.down)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_K), modifiers: .superKey,
                             action: .focusDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_L), modifiers: .superKey,
                             action: .focusDirection(.right)))

        // super + ] / super + [: focus the next or previous tile, clockwise
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: .superKey,
                             action: .cycleWindowFocus(1)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: .superKey,
                             action: .cycleWindowFocus(-1)))

        // super + shift + arrow: swap direction
        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.down)))

        // super + shift + h j k l: swap direction, the vim way
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_H), modifiers: [.superKey, .shift],
                             action: .swapDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_J), modifiers: [.superKey, .shift],
                             action: .swapDirection(.down)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_K), modifiers: [.superKey, .shift],
                             action: .swapDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_L), modifiers: [.superKey, .shift],
                             action: .swapDirection(.right)))

        // super + 1-9,0: switch workspace N / shifted: move window to workspace N
        let numKeys: [UInt16] = [
            UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2), UInt16(kVK_ANSI_3),
            UInt16(kVK_ANSI_4), UInt16(kVK_ANSI_5), UInt16(kVK_ANSI_6),
            UInt16(kVK_ANSI_7), UInt16(kVK_ANSI_8), UInt16(kVK_ANSI_9)
        ]
        for (i, key) in numKeys.enumerated() {
            binds.append(Keybind(keyCode: key, modifiers: .superKey,
                                 action: .switchWorkspace(i + 1)))
            binds.append(Keybind(keyCode: key, modifiers: [.superKey, .shift],
                                 action: .moveToWorkspace(i + 1)))
        }
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_0), modifiers: .superKey,
                             action: .switchWorkspace(10)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_0), modifiers: [.superKey, .shift],
                             action: .moveToWorkspace(10)))

        // super + ctrl + shift + 1-9,0: move window to workspace N and follow it there
        for (i, key) in numKeys.enumerated() {
            binds.append(Keybind(keyCode: key, modifiers: [.superKey, .control, .shift],
                                 action: .moveToWorkspaceAndFollow(i + 1)))
        }
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_0), modifiers: [.superKey, .control, .shift],
                             action: .moveToWorkspaceAndFollow(10)))

        // super + ctrl + arrow: move focused window to the adjacent monitor in
        // that direction (left/right for side-by-side, up/down for stacked)
        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.down)))

        // super + ctrl + shift + arrow: resize focused window in direction
        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.down)))

        // super + ctrl + s: save layout for current display config
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: [.superKey, .control],
                             action: .saveLayout))

        // super + ctrl + r: restore layout for current display config
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_R), modifiers: [.superKey, .control],
                             action: .restoreLayout))

        // super + r: retile all spaces (also re-applies workspace pins)
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_R), modifiers: .superKey,
                             action: .retileAll))

        // super + t: toggle floating
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: .superKey,
                             action: .toggleFloating))

        // super + e: toggle split direction (transpose); j is focus down
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_E), modifiers: .superKey,
                             action: .toggleSplit))

        // super + /: show keybinds, the ? key; k is focus up
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_Slash), modifiers: .superKey,
                             action: .showKeybinds))

        // super + i: window rules for the focused window
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_I), modifiers: .superKey,
                             action: .showWindowRules))

        // super + o: show workspace overview
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_O), modifiers: .superKey,
                             action: .showWorkspaceOverview))

        // super + p: pause or resume tiling
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_P), modifiers: .superKey,
                             action: .toggleTiling))

        // super + f: fill the display with the focused window, or put it back
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_F), modifiers: .superKey,
                             action: .toggleMaximize))

        // super + shift + t: focus/raise floating windows
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: [.superKey, .shift],
                             action: .focusFloating))

        // super + s: toggle scratchpad layer
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: .superKey,
                             action: .toggleScratchpad))

        // super + shift + s: send focused window to scratchpad
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: [.superKey, .shift],
                             action: .moveToScratchpad))

        // super + w: close window
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_W), modifiers: .superKey,
                             action: .closeWindow))

        // super + tab / super + shift + tab: cycle occupied workspaces on current monitor
        binds.append(Keybind(keyCode: UInt16(kVK_Tab), modifiers: .superKey,
                             action: .cycleWorkspace(1)))
        binds.append(Keybind(keyCode: UInt16(kVK_Tab), modifiers: [.superKey, .shift],
                             action: .cycleWorkspace(-1)))

        // super + ` (backtick): focus menu bar
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_Grave), modifiers: .superKey,
                             action: .focusMenuBar))

        // super + enter: launch terminal
        binds.append(Keybind(keyCode: UInt16(kVK_Return), modifiers: .superKey,
                             action: .launchApp(bundleID: "com.apple.Terminal")))

        return binds
    }()
}

extension Keybind {
    /// Every default's name, see `defaultName(of:)`.
    static let defaultKeyNames: Set<String> = Set(defaults.map(defaultName(of:)))

    /// Whether `bind` is the first default for its action. Later ones are
    /// alternate chords for the same action, like SUPER+H next to SUPER+←.
    static func isPrimaryDefault(_ bind: Keybind) -> Bool {
        defaults.first { "\($0.action)" == "\(bind.action)" } == bind
    }

    /// A default's name in config.json's `offeredDefaultKeys`. The first
    /// default for an action goes by `Action.defaultKeyName`; an alternate
    /// chord adds its key code, as in "focusDirection(left)@4", so it is
    /// offered on its own.
    static func defaultName(of bind: Keybind) -> String {
        isPrimaryDefault(bind) ? bind.action.defaultKeyName : "\(bind.action.defaultKeyName)@\(bind.keyCode)"
    }
}

extension Action {
    /// A default's name in config.json's `offeredDefaultKeys`: the frozen wire
    /// key plus any payload values, like "switchWorkspace(1)" or
    /// "launchApp(com.apple.Terminal)". Built from the wire format, so a Swift
    /// rename never changes it.
    var defaultKeyName: String {
        guard let data = try? JSONEncoder().encode(self),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let (key, payload) = object.first else { return "\(self)" }
        let values = ((payload as? [String: Any]) ?? [:])
            .sorted { $0.key < $1.key }
            .map { "\($0.value)" }
        return values.isEmpty ? key : "\(key)(\(values.joined(separator: ",")))"
    }
}
