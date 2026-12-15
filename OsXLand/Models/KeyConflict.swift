// One conflict check for every chord recorder: the Keys tab editor, the app
// launcher sheet and the scratchpad key sheet. A recorder may not save a
// chord that OsXLand or macOS already holds. Saved binds are never checked
// again: only a new chord, or one the user changed, goes through here.

import Carbon

/// Why a recorded chord can't be saved.
enum KeyConflict: Equatable {
    /// a key on its own would stop typing it
    case needsModifier
    /// another OsXLand bind holds the chord
    case osXLand(Keybind)
    /// a macOS shortcut holds the chord. nil name when we can't say which
    case macOS(name: String?)

    var message: String {
        switch self {
        case .needsModifier:
            return "Add a modifier. On its own, this key would stop typing."
        case .osXLand(let bind):
            return "Taken by \(bind.chordText): \(bind.actionDescription)"
        case .macOS(let name?):
            return "Taken by macOS: \(name)"
        case .macOS(nil):
            return "Taken by a macOS shortcut"
        }
    }

    /// The conflict for a recorded chord, or nil when it is free.
    ///
    /// Order: the modifier rule, then OsXLand binds, then macOS. `editing` is
    /// the saved bind being edited, nil for a new one. Keeping its chord is
    /// never a conflict. `system` is nil when macOS shortcuts could not be
    /// read; then only OsXLand binds are checked.
    static func check(keyCode: UInt16,
                      modifiers: ModifierFlags,
                      editing original: Keybind?,
                      binds: [Keybind],
                      system: [SystemShortcut]?,
                      superKey: SuperKey) -> KeyConflict? {
        if let original, original.keyCode == keyCode, original.modifiers == modifiers {
            return nil
        }
        if !hasTypingSafeModifier(keyCode: keyCode, modifiers: modifiers) {
            return .needsModifier
        }
        // the action never matters to the chord match
        let probe = Keybind(keyCode: keyCode, modifiers: modifiers, action: .toggleFloating)
        if let taken = binds.conflict(with: probe, editing: original) {
            return .osXLand(taken)
        }
        guard let system,
              let macModifiers = macOSModifiers(for: modifiers, superKey: superKey) else { return nil }
        let matches = system.filter { $0.keyCode == keyCode && $0.modifiers == macModifiers }
        guard !matches.isEmpty else { return nil }
        return .macOS(name: matches.lazy.compactMap(\.name).first)
    }

    /// F-keys may stand alone. Anything else needs SUPER, Control, Option or
    /// Command; Shift alone still types.
    static func hasTypingSafeModifier(keyCode: UInt16, modifiers: ModifierFlags) -> Bool {
        if isFunctionKey(keyCode) { return true }
        return !modifiers.intersection([.superKey, .control, .option, .command]).isEmpty
    }

    /// The chord as macOS sees it. SUPER is F18 by default, and macOS binds
    /// nothing to it, so a SUPER chord can't clash (nil). When the SUPER key is
    /// a real modifier, it stands in for that modifier.
    static func macOSModifiers(for modifiers: ModifierFlags, superKey: SuperKey) -> ModifierFlags? {
        guard modifiers.contains(.superKey) else { return modifiers }
        guard let native = superKey.nativeModifierFlag else { return nil }
        var result = modifiers
        result.remove(.superKey)
        switch native {
        case .maskShift:     result.insert(.shift)
        case .maskControl:   result.insert(.control)
        case .maskAlternate: result.insert(.option)
        case .maskCommand:   result.insert(.command)
        default:             return nil
        }
        return result
    }

    static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        functionKeyCodes.contains(Int(keyCode))
    }

    private static let functionKeyCodes: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]
}
