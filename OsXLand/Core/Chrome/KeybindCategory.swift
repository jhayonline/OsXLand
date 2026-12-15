import Foundation

enum KeybindCategory: String, CaseIterable {
    case focusNav         = "Focus & Navigation"
    case windowManagement = "Window Management"
    case workspaces       = "Workspaces"
    case apps             = "Apps"
    case system           = "System"

    static func from(_ action: Action) -> KeybindCategory {
        switch action {
        case .focusDirection, .cycleWindowFocus, .focusFloating, .focusMenuBar:
            return .focusNav
        case .swapDirection, .toggleFloating, .toggleSplit, .toggleMaximize, .closeWindow,
             .toggleScratchpad, .moveToScratchpad, .toggleCustomScratchpad, .resizeDirection,
             .showWindowRules:
            return .windowManagement
        case .switchWorkspace, .moveToWorkspace, .moveToWorkspaceAndFollow, .moveWindowToMonitor,
             .cycleWorkspace, .moveToNextEmptyWorkspace:
            return .workspaces
        case .launchApp, .runCommand:
            return .apps
        case .showKeybinds, .showWorkspaceOverview, .toggleNotch, .toggleTiling, .saveLayout, .restoreLayout,
             .retileAll:
            return .system
        }
    }
}
