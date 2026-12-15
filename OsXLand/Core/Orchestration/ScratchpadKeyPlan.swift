import Foundation

enum ScratchpadAppState: Equatable {
    case onScreen
    case notRunning
    case appHidden
    case minimized
    case windowless

    static func classify(isRunning: Bool, isHidden: Bool, hasTrackedWindow: Bool,
                         minimizedWindowCount: Int) -> ScratchpadAppState {
        guard isRunning else { return .notRunning }
        if isHidden { return .appHidden }
        if hasTrackedWindow { return .onScreen }
        return minimizedWindowCount > 0 ? .minimized : .windowless
    }
}

enum ScratchpadKeyPlan: Equatable {
    case putAway
    case noApps
    case summonNow(revive: [String])
    case reviveAndWait(revive: [String])

    static func plan(isUp: Bool, apps: [(bundleID: String, state: ScratchpadAppState)]) -> ScratchpadKeyPlan {
        if isUp { return .putAway }
        guard !apps.isEmpty else { return .noApps }
        let revive = apps.filter { $0.state != .onScreen }.map(\.bundleID)
        return apps.contains { $0.state == .onScreen } ? .summonNow(revive: revive) : .reviveAndWait(revive: revive)
    }
}

enum ScratchpadSend: Equatable {
    case enter(ScratchpadID)
    case eject
    case goHome(ScratchpadID)
    case refuse

    enum Location: Equatable {
        case workspace
        case scratchpad(ScratchpadID)
    }

    static func plan(location: Location, isSummoned: Bool, home: AppHome?) -> ScratchpadSend {
        let ownHome: ScratchpadID? = {
            guard case .scratchpad(let id)? = home, id.ownsWholeApps else { return nil }
            return id
        }()
        switch location {
        case .workspace:
            return .enter(ownHome ?? .main)
        case .scratchpad(let current):
            guard isSummoned else { return .refuse }
            if case .scratchpad(let home)? = home, home != current { return .goHome(home) }
            return .eject
        }
    }
}

enum ScratchpadActivation {
    static func keepsLayer(ownsMember: Bool, bundleID: String?, active: ScratchpadID,
                           activeApps: Set<String>) -> Bool {
        if ownsMember { return true }
        guard active.ownsWholeApps, let bundleID else { return false }
        return activeApps.contains(bundleID)
    }
}

enum ScratchpadPress {
    static func predatesShow(pressedAt: TimeInterval, shownAt: TimeInterval) -> Bool {
        pressedAt > 0 && pressedAt < shownAt
    }
}
