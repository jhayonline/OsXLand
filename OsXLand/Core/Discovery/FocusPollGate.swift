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

    static func delay(focusedID: CGWindowID?, known: Set<CGWindowID>, filtered: Set<CGWindowID>,
                      onScreen: () -> Set<CGWindowID>, usual: TimeInterval) -> TimeInterval {
        guard let id = focusedID, !known.contains(id), !filtered.contains(id), onScreen().contains(id) else {
            return usual
        }
        return 0
    }
}
