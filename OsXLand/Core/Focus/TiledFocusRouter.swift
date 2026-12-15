import Cocoa

final class TiledFocusRouter {
    enum Fallback: String {
        case activate
        case activateAndClick = "activate+click"
    }

    var usualFocus: (HyprWindow, Fallback) -> Void = { window, fallback in
        window.focusWithoutRaise()
        if fallback == .activateAndClick { window.focusViaSyntheticClick() }
    }
    var noteActivation: (pid_t) -> Void = { _ in }
    var raiseFloatersBeforeFocus: (HyprWindow) -> Void = { _ in }
    var liftOverFloaters: (HyprWindow) -> Void = { _ in }

    func focus(_ target: HyprWindow, reason: String, fallback: Fallback) {
        hyprLog(.debug, .focus, "router focus: wid=\(target.windowID) reason=\(reason)")
        noteActivation(target.ownerPID)
        raiseFloatersBeforeFocus(target)
        usualFocus(target, fallback)
        liftOverFloaters(target)
    }
}
