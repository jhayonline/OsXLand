import Foundation

extension Notification.Name {
    static let osXLandRetileAll = Notification.Name("osXLandRetileAll")
    static let osXLandWorkspaceChanged = Notification.Name("osXLandWorkspaceChanged")
    // posted once per dispatched hotkey action; Tour's try-it hint observes it
    static let osXLandActionDispatched = Notification.Name("osXLandActionDispatched")
    // the SUPER key went down or up; userInfo["down"] is a Bool. the tutorial's
    // SUPER key lesson observes it
    static let osXLandSuperKeyChanged = Notification.Name("osXLandSuperKeyChanged")
    // the Show in Dock setting changed; AppDelegate applies the activation policy
    static let osXLandDockIconChanged = Notification.Name("osXLandDockIconChanged")
}
