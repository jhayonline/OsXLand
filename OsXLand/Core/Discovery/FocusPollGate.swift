import CoreGraphics

enum FocusPollGate {
    static func needsPoll(focusedID: CGWindowID?,
                          scratchpadUp: Bool,
                          known: Set<CGWindowID>,
                          hidden: Set<CGWindowID>,
                          onVisibleWorkspace: (CGWindowID) -> Bool) -> Bool {
        guard !scratchpadUp, let id = focusedID else { return true }
        return !known.contains(id) || hidden.contains(id) || !onVisibleWorkspace(id)
    }
}
