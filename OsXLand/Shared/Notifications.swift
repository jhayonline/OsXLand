import Foundation

extension Notification.Name {
    static let osXLandRetileAll = Notification.Name("osXLandRetileAll")
    static let osXLandWorkspaceChanged = Notification.Name("osXLandWorkspaceChanged")
    // posted once per dispatched hotkey action; Tour's try-it hint observes it
    static let osXLandActionDispatched = Notification.Name("osXLandActionDispatched")
    // the Hypr key went down or up; userInfo["down"] is a Bool. the tutorial's
    // Hypr key lesson observes it
    static let osXLandHyprKeyChanged = Notification.Name("osXLandHyprKeyChanged")
    // the Show in Dock setting changed; AppDelegate applies the activation policy
    static let osXLandDockIconChanged = Notification.Name("osXLandDockIconChanged")
}
