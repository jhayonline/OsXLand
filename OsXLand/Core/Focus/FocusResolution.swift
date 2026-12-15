import CoreGraphics

enum FocusResolution {
    enum Source: Equatable {
        case border, lastFocused, accessibility, scratchpadMember
    }

    struct Resolved {
        let source: Source
        let window: HyprWindow
    }

    static func resolve(borderID: CGWindowID?,
                        lastFocusedID: CGWindowID,
                        isSelectable: (CGWindowID) -> Bool,
                        cachedWindow: (CGWindowID) -> HyprWindow?,
                        axFocused: () -> HyprWindow?,
                        scratchpadMember: () -> HyprWindow?) -> Resolved? {
        if let borderID, isSelectable(borderID), let window = cachedWindow(borderID) {
            return Resolved(source: .border, window: window)
        }
        if lastFocusedID != 0, isSelectable(lastFocusedID), let window = cachedWindow(lastFocusedID) {
            return Resolved(source: .lastFocused, window: window)
        }
        if let focused = axFocused(), isSelectable(focused.windowID) {
            return Resolved(source: .accessibility, window: focused)
        }
        if let member = scratchpadMember() {
            return Resolved(source: .scratchpadMember, window: member)
        }
        return nil
    }

    static func isSelectable(_ windowID: CGWindowID,
                             scratchpadVisible: Bool,
                             isSummoned: (CGWindowID) -> Bool,
                             workspaceWindows: Set<CGWindowID>,
                             floatingWindowIDs: Set<CGWindowID>,
                             isWindowVisible: (CGWindowID) -> Bool,
                             heldActivationID: CGWindowID? = nil) -> Bool {
        if scratchpadVisible { return isSummoned(windowID) }
        if workspaceWindows.contains(windowID) { return true }
        if windowID == heldActivationID { return true }
        return floatingWindowIDs.contains(windowID) && isWindowVisible(windowID)
    }

    static func heldUserActivation(activatedID: CGWindowID?,
                                   rememberedID: CGWindowID,
                                   ownerPID: (CGWindowID) -> pid_t?,
                                   frontmostPID: pid_t?,
                                   isOnScreen: (CGWindowID) -> Bool) -> CGWindowID? {
        guard let id = activatedID, id != 0, id == rememberedID,
              let owner = ownerPID(id), owner == frontmostPID,
              isOnScreen(id) else { return nil }
        return id
    }
}
