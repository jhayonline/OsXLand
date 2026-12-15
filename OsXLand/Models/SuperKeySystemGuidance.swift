import AppKit
import Foundation

struct SuperKeySystemGuidance: Equatable {
    let keyName: String
    let requiredAction: String

    static func forKey(_ key: SuperKey) -> SuperKeySystemGuidance? {
        switch key {
        case .capsLock:
            return SuperKeySystemGuidance(keyName: "Caps Lock", requiredAction: "⇪ Caps Lock")
        case .leftControl, .rightControl:
            return SuperKeySystemGuidance(keyName: "Control", requiredAction: "⌃ Control")
        case .leftOption, .rightOption:
            return SuperKeySystemGuidance(keyName: "Option", requiredAction: "⌥ Option")
        case .leftCommand, .rightCommand:
            return SuperKeySystemGuidance(keyName: "Command", requiredAction: "⌘ Command")
        case .tab, .grave, .backslash,
             .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
             .leftShift, .rightShift:
            return nil
        }
    }

    static let settingsPath = "System Settings → Keyboard → Keyboard Shortcuts… → Modifier Keys"

    static let keyboardSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?CustomizeModifierKeys")!

    static let openButtonTitle = "Open Keyboard Settings"

    var title: String {
        "Keep \(keyName) set to \"\(requiredAction)\" in Modifier Keys on each keyboard."
    }

    static let cannotCheckNote = "OsXLand can't check it."

    var detail: String {
        "Check \(Self.settingsPath) for each keyboard you use. \"No Action\" or any other choice hides \(keyName) from OsXLand. OsXLand can't check it for you."
    }

    @discardableResult
    static func openKeyboardSettings(
        using open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        open(keyboardSettingsURL)
    }
}
