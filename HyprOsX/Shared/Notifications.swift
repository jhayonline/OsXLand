import Foundation

extension Notification.Name {
    static let hyprOsXRetileAll = Notification.Name("hyprOsXRetileAll")
    static let hyprOsXWorkspaceChanged = Notification.Name("hyprOsXWorkspaceChanged")
    // posted once per dispatched hotkey action; Tour's try-it hint observes it
    static let hyprOsXActionDispatched = Notification.Name("hyprOsXActionDispatched")
    // the Hypr key went down or up; userInfo["down"] is a Bool. the tutorial's
    // Hypr key lesson observes it
    static let hyprOsXHyprKeyChanged = Notification.Name("hyprOsXHyprKeyChanged")
    // the Show in Dock setting changed; AppDelegate applies the activation policy
    static let hyprOsXDockIconChanged = Notification.Name("hyprOsXDockIconChanged")
}
