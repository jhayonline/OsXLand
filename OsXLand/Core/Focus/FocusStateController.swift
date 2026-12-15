import Cocoa

final class FocusStateController {
    let focusBorder: FocusBorder

    private(set) var lastFocusedID: CGWindowID = 0
    private(set) var generation: UInt64 = 0

    private(set) var userActivatedID: CGWindowID?

    var borderTrackedID: CGWindowID? { focusBorder.trackedWindowID }

    var onChange: () -> Void = {}
    var onMove: (_ from: CGWindowID, _ to: CGWindowID) -> Void = { _, _ in }

    init(focusBorder: FocusBorder) {
        self.focusBorder = focusBorder
    }

    func recordFocus(_ id: CGWindowID, reason: String) {
        if id != userActivatedID { userActivatedID = nil }
        guard lastFocusedID != id else { return }
        let prev = lastFocusedID
        lastFocusedID = id
        generation &+= 1
        hyprLog(.debug, .focus, "focus \(prev) → \(id) (\(reason))")
        onMove(prev, id)
        onChange()
    }

    func recordUserActivation(_ id: CGWindowID, reason: String) {
        recordFocus(id, reason: reason)
        userActivatedID = id
    }
}
