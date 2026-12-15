import Carbon
import CoreGraphics

enum SuperKey: String, Codable, CaseIterable, Identifiable {
    case capsLock
    case tab
    case grave
    case backslash
    case f13
    case f14
    case f15
    case f16
    case f17
    case f18
    case f19
    case f20
    case leftShift
    case rightShift
    case leftControl
    case rightControl
    case leftOption
    case rightOption
    case leftCommand
    case rightCommand

    var id: String { rawValue }

    var keyCode: UInt16 {
        switch self {
        case .capsLock: return UInt16(kVK_F18)
        case .tab: return UInt16(kVK_Tab)
        case .grave: return UInt16(kVK_ANSI_Grave)
        case .backslash: return UInt16(kVK_ANSI_Backslash)
        case .f13: return UInt16(kVK_F13)
        case .f14: return UInt16(kVK_F14)
        case .f15: return UInt16(kVK_F15)
        case .f16: return UInt16(kVK_F16)
        case .f17: return UInt16(kVK_F17)
        case .f18: return UInt16(kVK_F18)
        case .f19: return UInt16(kVK_F19)
        case .f20: return UInt16(kVK_F20)
        case .leftShift: return UInt16(kVK_Shift)
        case .rightShift: return UInt16(kVK_RightShift)
        case .leftControl: return UInt16(kVK_Control)
        case .rightControl: return UInt16(kVK_RightControl)
        case .leftOption: return UInt16(kVK_Option)
        case .rightOption: return UInt16(kVK_RightOption)
        case .leftCommand: return UInt16(kVK_Command)
        case .rightCommand: return UInt16(kVK_RightCommand)
        }
    }

    var displayName: String {
        switch self {
        case .capsLock: return "Caps Lock"
        case .tab: return "Tab"
        case .grave: return "`"
        case .backslash: return "\\"
        case .f13: return "F13"
        case .f14: return "F14"
        case .f15: return "F15"
        case .f16: return "F16"
        case .f17: return "F17"
        case .f18: return "F18"
        case .f19: return "F19"
        case .f20: return "F20"
        case .leftShift: return "Left Shift"
        case .rightShift: return "Right Shift"
        case .leftControl: return "Left Control"
        case .rightControl: return "Right Control"
        case .leftOption: return "Left Option"
        case .rightOption: return "Right Option"
        case .leftCommand: return "Left Command"
        case .rightCommand: return "Right Command"
        }
    }

    var badgeLabel: String {
        switch self {
        case .capsLock: return "⇪"
        case .tab: return "Tab"
        case .grave: return "`"
        case .backslash: return "\\"
        case .leftShift: return "L⇧"
        case .rightShift: return "R⇧"
        case .leftControl: return "L⌃"
        case .rightControl: return "R⌃"
        case .leftOption: return "L⌥"
        case .rightOption: return "R⌥"
        case .leftCommand: return "L⌘"
        case .rightCommand: return "R⌘"
        default: return displayName
        }
    }

    var pickerIcon: String {
        switch self {
        case .capsLock: return "capslock.fill"
        case .tab: return "arrow.right.to.line"
        case .grave, .backslash: return "keyboard"
        case .leftShift, .rightShift: return "shift"
        case .leftControl, .rightControl, .leftOption, .rightOption, .leftCommand, .rightCommand:
            return "command"
        default: return "keyboard"
        }
    }

    var usesCapsLockRemap: Bool {
        self == .capsLock
    }

    static let doubleTapCapsLockNote =
        "Tap the SUPER key twice quickly, with no other key, to turn Caps Lock on or off. "
        + "It does not work in password fields, where macOS hides keys from OsXLand."

    var keepsShortcutsWhilePaused: Bool {
        switch self {
        case .capsLock, .tab, .grave, .backslash: return false
        default: return true
        }
    }

    var nativeModifierFlag: CGEventFlags? {
        switch self {
        case .leftShift, .rightShift: return .maskShift
        case .leftControl, .rightControl: return .maskControl
        case .leftOption, .rightOption: return .maskAlternate
        case .leftCommand, .rightCommand: return .maskCommand
        default: return nil
        }
    }

    var isNativeModifier: Bool {
        nativeModifierFlag != nil
    }

    static func nativeModifierFlag(for keyCode: UInt16) -> CGEventFlags? {
        switch Int(keyCode) {
        case kVK_Shift, kVK_RightShift: return .maskShift
        case kVK_Control, kVK_RightControl: return .maskControl
        case kVK_Option, kVK_RightOption: return .maskAlternate
        case kVK_Command, kVK_RightCommand: return .maskCommand
        default: return nil
        }
    }

    static func deviceModifierMask(for keyCode: UInt16) -> UInt64? {
        switch Int(keyCode) {
        case kVK_Control: return UInt64(NX_DEVICELCTLKEYMASK)
        case kVK_RightControl: return UInt64(NX_DEVICERCTLKEYMASK)
        case kVK_Shift: return UInt64(NX_DEVICELSHIFTKEYMASK)
        case kVK_RightShift: return UInt64(NX_DEVICERSHIFTKEYMASK)
        case kVK_Command: return UInt64(NX_DEVICELCMDKEYMASK)
        case kVK_RightCommand: return UInt64(NX_DEVICERCMDKEYMASK)
        case kVK_Option: return UInt64(NX_DEVICELALTKEYMASK)
        case kVK_RightOption: return UInt64(NX_DEVICERALTKEYMASK)
        default: return nil
        }
    }

    static func siblingModifierKeyCode(for keyCode: UInt16) -> UInt16? {
        switch Int(keyCode) {
        case kVK_Control: return UInt16(kVK_RightControl)
        case kVK_RightControl: return UInt16(kVK_Control)
        case kVK_Shift: return UInt16(kVK_RightShift)
        case kVK_RightShift: return UInt16(kVK_Shift)
        case kVK_Command: return UInt16(kVK_RightCommand)
        case kVK_RightCommand: return UInt16(kVK_Command)
        case kVK_Option: return UInt16(kVK_RightOption)
        case kVK_RightOption: return UInt16(kVK_Option)
        default: return nil
        }
    }

    static func isNativeModifierKeyCode(_ keyCode: UInt16) -> Bool {
        nativeModifierFlag(for: keyCode) != nil
    }

    static func isKeyCode(_ keyCode: UInt16, sameNativeModifierAs flag: CGEventFlags, excluding excludedKeyCode: UInt16) -> Bool {
        keyCode != excludedKeyCode && nativeModifierFlag(for: keyCode) == flag
    }
}

extension SuperKey {
    static let pickerChoices: [SuperKey] = [
        .capsLock, .backslash,
        .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
        .leftOption, .rightOption, .leftCommand, .rightCommand
    ]

    var isOffered: Bool { Self.pickerChoices.contains(self) }

    static func pickerRows(for current: SuperKey) -> [SuperKey] {
        current.isOffered ? pickerChoices : pickerChoices + [current]
    }

    var notRecommendedNote: String? {
        var name = displayName
        let reason: String
        switch self {
        case .leftShift, .rightShift:
            reason = "many default shortcuts add Shift to SUPER"
        case .leftControl, .rightControl:
            reason = "several default shortcuts add Control to SUPER"
        case .tab:
            reason = "it blocks the default SUPER+Tab and SUPER+Shift+Tab shortcuts that cycle workspaces"
        case .grave:
            name = "Backtick (`)"
            reason = "it blocks the default SUPER+` shortcut that focuses the menu bar"
        default:
            return nil
        }
        return "\(name) is no longer recommended as the SUPER key because \(reason)."
    }

    var leftModifierNote: String? {
        switch self {
        case .leftOption:
            return "With the left ⌥ as SUPER, ⌥ shortcuts on keys OsXLand uses, like ⌥← and ⌥→, go to OsXLand. Use the right ⌥ for them."
        case .leftCommand:
            return "With the left ⌘ as SUPER, ⌘ shortcuts on keys OsXLand uses, like ⌘S, ⌘T, ⌘W and ⌘1–9, go to OsXLand. Use the right ⌘ for them."
        default:
            return nil
        }
    }
}
