import Carbon
@testable import OsXLand

extension Keybind {
    static let sample: [Keybind] = {
        var binds: [Keybind] = []

        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: .superKey,
                             action: .focusDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: .superKey,
                             action: .focusDirection(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: .superKey,
                             action: .focusDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: .superKey,
                             action: .focusDirection(.down)))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_H), modifiers: .superKey,
                             action: .focusDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_J), modifiers: .superKey,
                             action: .focusDirection(.down)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_K), modifiers: .superKey,
                             action: .focusDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_L), modifiers: .superKey,
                             action: .focusDirection(.right)))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: .superKey,
                             action: .cycleWindowFocus(1)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: .superKey,
                             action: .cycleWindowFocus(-1)))

        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: [.superKey, .shift],
                             action: .swapDirection(.down)))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_H), modifiers: [.superKey, .shift],
                             action: .swapDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_J), modifiers: [.superKey, .shift],
                             action: .swapDirection(.down)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_K), modifiers: [.superKey, .shift],
                             action: .swapDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_L), modifiers: [.superKey, .shift],
                             action: .swapDirection(.right)))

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

        for (i, key) in numKeys.enumerated() {
            binds.append(Keybind(keyCode: key, modifiers: [.superKey, .control, .shift],
                                 action: .moveToWorkspaceAndFollow(i + 1)))
        }
        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_0), modifiers: [.superKey, .control, .shift],
                             action: .moveToWorkspaceAndFollow(10)))

        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: [.superKey, .control],
                             action: .moveWindowToMonitor(.down)))

        binds.append(Keybind(keyCode: UInt16(kVK_LeftArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.left)))
        binds.append(Keybind(keyCode: UInt16(kVK_RightArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.right)))
        binds.append(Keybind(keyCode: UInt16(kVK_UpArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.up)))
        binds.append(Keybind(keyCode: UInt16(kVK_DownArrow), modifiers: [.superKey, .control, .shift],
                             action: .resizeDirection(.down)))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: [.superKey, .control],
                             action: .saveLayout))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_R), modifiers: [.superKey, .control],
                             action: .restoreLayout))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_R), modifiers: .superKey,
                             action: .retileAll))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: .superKey,
                             action: .toggleFloating))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_E), modifiers: .superKey,
                             action: .toggleSplit))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_Slash), modifiers: .superKey,
                             action: .showKeybinds))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_I), modifiers: .superKey,
                             action: .showWindowRules))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_O), modifiers: .superKey,
                             action: .showWorkspaceOverview))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_P), modifiers: .superKey,
                             action: .toggleTiling))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_F), modifiers: .superKey,
                             action: .toggleMaximize))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: [.superKey, .shift],
                             action: .focusFloating))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: .superKey,
                             action: .toggleScratchpad))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_S), modifiers: [.superKey, .shift],
                             action: .moveToScratchpad))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_W), modifiers: .superKey,
                             action: .closeWindow))

        binds.append(Keybind(keyCode: UInt16(kVK_Tab), modifiers: .superKey,
                             action: .cycleWorkspace(1)))
        binds.append(Keybind(keyCode: UInt16(kVK_Tab), modifiers: [.superKey, .shift],
                             action: .cycleWorkspace(-1)))

        binds.append(Keybind(keyCode: UInt16(kVK_ANSI_Grave), modifiers: .superKey,
                             action: .focusMenuBar))

        binds.append(Keybind(keyCode: UInt16(kVK_Return), modifiers: .superKey,
                             action: .launchApp(bundleID: "com.apple.Terminal")))

        return binds
    }()
}

extension Keybind {
    static let defaultKeyNames: Set<String> = Set(sample.map(defaultName(of:)))

    static func isPrimaryDefault(_ bind: Keybind) -> Bool {
        sample.first { "\($0.action)" == "\(bind.action)" } == bind
    }

    static func defaultName(of bind: Keybind) -> String {
        isPrimaryDefault(bind) ? bind.action.defaultKeyName : "\(bind.action.defaultKeyName)@\(bind.keyCode)"
    }
}

extension Action {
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
