import Carbon
import Cocoa

struct Keybind: Codable, Equatable, Identifiable {
    var id: String { "\(modifiers.rawValue)-\(keyCode)" }

    let keyCode: UInt16
    let modifiers: ModifierFlags
    let action: Action
}

struct ModifierFlags: OptionSet, Codable, Equatable, Hashable {
    let rawValue: UInt

    static let superKey    = ModifierFlags(rawValue: 1 << 0)
    static let shift   = ModifierFlags(rawValue: 1 << 1)
    static let option  = ModifierFlags(rawValue: 1 << 2)
    static let control = ModifierFlags(rawValue: 1 << 3)
    static let command = ModifierFlags(rawValue: 1 << 4)

    static func from(superKey: Bool = false, shift: Bool = false, control: Bool = false, option: Bool = false, command: Bool = false) -> ModifierFlags {
        var flags = ModifierFlags()
        if superKey {  flags.insert(.superKey) }
        if shift   { flags.insert(.shift) }
        if control { flags.insert(.control) }
        if option  { flags.insert(.option) }
        if command { flags.insert(.command) }
        return flags
    }

    static func from(_ flags: CGEventFlags, superDown: Bool) -> ModifierFlags {
        var result = ModifierFlags()
        if superDown { result.insert(.superKey) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }

    static func fromNS(_ flags: NSEvent.ModifierFlags, superDown: Bool = false) -> ModifierFlags {
        var result = ModifierFlags()
        if superDown { result.insert(.superKey) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }
}

extension Array where Element == Keybind {
    func conflict(with bind: Keybind, editing original: Keybind?) -> Keybind? {
        first { $0.id == bind.id && $0 != original }
    }

    func replacingBind(_ original: Keybind, with updated: Keybind) -> [Keybind] {
        guard let index = firstIndex(of: original) else { return self }
        var result = self
        result[index] = updated
        return result
    }

    func removingBind(_ bind: Keybind) -> [Keybind] {
        filter { $0 != bind }
    }
}
