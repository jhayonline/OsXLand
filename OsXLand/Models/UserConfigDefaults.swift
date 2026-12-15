import Cocoa

enum FocusBracketStyle: String, Codable {
    case lens
    case rounded
    case off
}

enum OverlayAppearance: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: Self { self }

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum UserConfigDefaults {
    static let gapSize: CGFloat = 8
    static let outerPadding: CGFloat = 8
    static let enabled: Bool = true
    static let focusFollowsMouse: Bool = true
    static let keepCursorOnWorkspaceSwitch: Bool = false
    static let swipeBetweenWorkspaces: Bool = true
    static let swipeDirection: SwipeDirection = .inverted
    static let keepFloatingWindowsInFront: Bool = false
    static let doubleTapSuperTogglesCapsLock: Bool = false
    static let freshInstallDoubleTapSuperTogglesCapsLock: Bool = true
    static let animateFocusIndicator: Bool = true
    static let mouseHoverPollHz: Int = 120
    static let superKey: SuperKey = .capsLock
    static let showMenuBarIndicator: Bool = true
    static let overlayAppearance: OverlayAppearance = .system
    static let showFocusBorder: Bool = false
    static let focusBorderFlash: Bool = true
    static let showNotch: Bool = true
    static let notchOpensOnHover: Bool = true
    static let notchShowsScreenshots: Bool = true
    static let focusBracketStyle: FocusBracketStyle = .lens
    static let focusBracketColor: NSColor = .black
    static let focusBracketRadius: CGFloat = 20
    static let focusBracketThickness: CGFloat = 4.5
    static let focusBracketLength: CGFloat = 15
    static let dimInactiveWindows: Bool = true
    static let dimIntensity: Double = 0.135
    static let chromeFadeDurationSec: Double = 0.13
    static func windowCornerRadius(forOSMajorVersion majorVersion: Int) -> CGFloat {
        majorVersion >= 26 ? 16 : 10
    }
    static func resolvedWindowCornerRadius(
        override: CGFloat?,
        forOSMajorVersion majorVersion: Int
    ) -> CGFloat {
        override ?? windowCornerRadius(forOSMajorVersion: majorVersion)
    }
    static let scratchpadTileByDefault: Bool = true
    static let scratchpadRegionInset: CGFloat = 0.06
    static let restoreLayoutOnLaunch: Bool = false
}
