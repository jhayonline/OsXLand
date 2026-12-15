import Carbon

enum KeyConflict: Equatable {
    case needsModifier
    case osXLand(Keybind)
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

    static func hasTypingSafeModifier(keyCode: UInt16, modifiers: ModifierFlags) -> Bool {
        if isFunctionKey(keyCode) { return true }
        return !modifiers.intersection([.superKey, .control, .option, .command]).isEmpty
    }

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
