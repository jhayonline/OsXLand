import Foundation

enum ActionPolicy {
    enum Outcome: Equatable {
        case toggleOverview
        case dropMidDisplayTransition
        case scratchpad(ScratchpadActionRoute)
        case dispatch
    }

    struct Decision: Equatable {
        let cancelsRecovery: Bool
        let outcome: Outcome
    }

    static func decide(_ action: Action,
                       displayTransitionPending: Bool,
                       scratchpadVisible: Bool) -> Decision {
        if action == .showWorkspaceOverview {
            return Decision(cancelsRecovery: false, outcome: .toggleOverview)
        }
        let outcome: Outcome
        if displayTransitionPending, isDroppedMidDisplayTransition(action) {
            outcome = .dropMidDisplayTransition
        } else if scratchpadVisible, let route = ScratchpadActionRoute.route(for: action) {
            outcome = .scratchpad(route)
        } else {
            outcome = .dispatch
        }
        return Decision(cancelsRecovery: cancelsPendingRecovery(action), outcome: outcome)
    }

    static func isDroppedMidDisplayTransition(_ action: Action) -> Bool {
        switch action {
        case .switchWorkspace, .moveToWorkspace, .moveToWorkspaceAndFollow, .moveWindowToMonitor,
             .cycleWorkspace, .moveToNextEmptyWorkspace, .toggleMaximize, .saveLayout,
             .restoreLayout, .retileAll, .toggleCustomScratchpad:
            return true
        default:
            return false
        }
    }

    static func cancelsPendingRecovery(_ action: Action) -> Bool {
        switch action {
        case .switchWorkspace, .cycleWorkspace, .focusDirection, .cycleWindowFocus, .focusFloating,
             .focusMenuBar, .showKeybinds, .showWorkspaceOverview, .toggleNotch, .showWindowRules, .launchApp,
             .runCommand, .saveLayout, .resizeDirection, .swapDirection, .toggleSplit,
             .toggleMaximize:
            return false
        default: return true
        }
    }

    static func endsMaximize(_ action: Action) -> Bool {
        switch action {
        case .swapDirection, .resizeDirection, .toggleSplit, .toggleFloating,
             .moveToWorkspace, .moveToWorkspaceAndFollow, .moveWindowToMonitor,
             .moveToNextEmptyWorkspace, .moveToScratchpad, .restoreLayout, .retileAll:
            return true
        default:
            return false
        }
    }
}

enum ScratchpadActionRoute: Equatable {
    case ejectThenDispatch
    case hideThenDispatch
    case refuse
    case toggleMember
    case cycleSummoned
    case focusMemberElseDispatch(bundleID: String)

    static func route(for action: Action) -> ScratchpadActionRoute? {
        switch action {
        case .moveToWorkspace, .moveToWorkspaceAndFollow, .moveWindowToMonitor:
            return .ejectThenDispatch
        case .switchWorkspace, .cycleWorkspace:
            return .hideThenDispatch
        case .moveToNextEmptyWorkspace, .toggleMaximize:
            return .refuse
        case .toggleFloating:
            return .toggleMember
        case .focusFloating:
            return .cycleSummoned
        case .launchApp(let bundleID):
            return .focusMemberElseDispatch(bundleID: bundleID)
        default:
            return nil
        }
    }
}
