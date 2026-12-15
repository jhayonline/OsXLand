import CoreGraphics
import Foundation

enum DockAffordance: Equatable {
    case none
    case showScratchpad(ScratchpadID)
    case switchWorkspace(Int)

    static func decide(appWorkspaces: [Int],
                       keyWorkspace: Int? = nil,
                       keyIsNewOnScreen: Bool = false,
                       visibleWorkspaces: Set<Int>,
                       visibleScratchpad: ScratchpadID?) -> DockAffordance {
        guard !keyIsNewOnScreen, !anyVisible(appWorkspaces, visibleWorkspaces: visibleWorkspaces,
                                             visibleScratchpad: visibleScratchpad) else { return .none }
        if let key = keyWorkspace, appWorkspaces.contains(key), !visibleWorkspaces.contains(key) {
            if let scratchpad = ScratchpadID(workspace: key) {
                if scratchpad != visibleScratchpad { return .showScratchpad(scratchpad) }
            } else {
                return .switchWorkspace(key)
            }
        }
        let hidden = appWorkspaces.filter { !visibleWorkspaces.contains($0) }
        if let scratchpad = hidden.compactMap({ ScratchpadID(workspace: $0) })
            .filter({ $0 != visibleScratchpad }).min() {
            return .showScratchpad(scratchpad)
        }
        if let target = hidden.filter({ !ScratchpadID.isScratchpad($0) }).min() { return .switchWorkspace(target) }
        return .none
    }

    static func returnTarget(returnedWorkspaces: [Int],
                             appWorkspaces: [Int],
                             visibleWorkspaces: Set<Int>,
                             visibleScratchpad: ScratchpadID?) -> Int? {
        guard !anyVisible(appWorkspaces, visibleWorkspaces: visibleWorkspaces,
                          visibleScratchpad: visibleScratchpad) else { return nil }
        return returnedWorkspaces
            .filter { !visibleWorkspaces.contains($0) && !ScratchpadID.isScratchpad($0) }
            .min()
    }

    private static func anyVisible(_ workspaces: [Int], visibleWorkspaces: Set<Int>,
                                   visibleScratchpad: ScratchpadID?) -> Bool {
        workspaces.contains {
            visibleWorkspaces.contains($0) || (visibleScratchpad != nil && ScratchpadID(workspace: $0) == visibleScratchpad)
        }
    }
}

enum UserActivationFocus {
    static func switchPick(workspace: Int, keyWindowID: CGWindowID?,
                           appWindows: [CGWindowID: Int]) -> CGWindowID? {
        if let key = keyWindowID, appWindows[key] == workspace { return key }
        return appWindows.filter { $0.value == workspace }.keys.min()
    }

    enum SwitchKey: Equatable {
        case focusPick
        case pickAlreadyKey
        case keep(CGWindowID)
    }

    static func switchKey(pick: CGWindowID, best: CGWindowID, keyWindowID: CGWindowID?,
                          workspaceOf: (CGWindowID) -> Int?,
                          isWorkspaceVisible: (Int) -> Bool,
                          isOnScreen: (CGWindowID) -> Bool) -> SwitchKey {
        guard let key = keyWindowID else { return .focusPick }
        if key == best { return .pickAlreadyKey }
        if key == pick { return .focusPick }
        guard let workspace = workspaceOf(key) else { return .keep(key) }
        return isWorkspaceVisible(workspace) && isOnScreen(key) ? .keep(key) : .focusPick
    }

    enum SwitchWarp: Equatable {
        case follow(CGWindowID)
        case center(CGWindowID)
        case screenOnly

        var windowID: CGWindowID? {
            switch self {
            case .follow(let id), .center(let id): return id
            case .screenOnly: return nil
            }
        }
    }

    static func switchWarp(_ decision: SwitchKey, best: CGWindowID, preferredWindowID: CGWindowID?,
                           keptAdmitted: Bool, keepsCursor: Bool) -> SwitchWarp {
        var target = best
        if case .keep(let kept) = decision, keptAdmitted { target = kept }
        if best == preferredWindowID { return .follow(target) }
        return keepsCursor ? .screenOnly : .center(target)
    }

    struct CursorClaim: Equatable {
        let pid: pid_t
        let windowID: CGWindowID
        let point: CGPoint
    }

    enum NewKeyCursor: Equatable {
        case warp(CGPoint)
        case leave(String)
    }

    static func newKeyCursor(claim: CursorClaim?, windowID: CGWindowID, pid: pid_t,
                             cursor: CGPoint?, frame: CGRect?) -> NewKeyCursor {
        guard let claim else { return .leave("no switch warp") }
        guard claim.pid == pid else { return .leave("another app") }
        guard let cursor, abs(cursor.x - claim.point.x) <= 1, abs(cursor.y - claim.point.y) <= 1
        else { return .leave("cursor moved since the switch") }
        guard let frame, frame.width > 1, frame.height > 1 else { return .leave("no frame") }
        if frame.contains(cursor) { return .leave("cursor already on it") }
        return .warp(CGPoint(x: frame.midX, y: frame.midY))
    }

    static func adopt(keyWindowID: CGWindowID?, appWindowIDs: Set<CGWindowID>,
                      focusedID: CGWindowID, borderID: CGWindowID?,
                      isOnScreen: (CGWindowID) -> Bool) -> CGWindowID? {
        guard let key = keyWindowID, appWindowIDs.contains(key), isOnScreen(key) else { return nil }
        if key == focusedID && key == borderID { return nil }
        return key
    }
}
