import Cocoa

final class MinimaRevalidation {
    enum Decision: Equatable {
        case admit
        case revalidateHere
        case parkForReveal
        case refuse
    }

    struct Pending: Equatable {
        let workspace: Int
        let screen: NSScreen
        let sourceWorkspace: Int?
        let sourceScreen: NSScreen
    }

    var workspaceFor: (CGWindowID) -> Int? = { _ in nil }
    var isFloating: (CGWindowID) -> Bool = { _ in false }

    private var pending: [CGWindowID: Pending] = [:]

    var pendingWindowIDs: Set<CGWindowID> { Set(pending.keys) }

    func marker(for windowID: CGWindowID) -> Pending? { pending[windowID] }

    static func decide(_ outlook: TilingEngine.AdmissionOutlook,
                       destinationVisible: Bool) -> Decision {
        switch outlook {
        case .fits: return .admit
        case .refused: return .refuse
        case .revalidatable: return destinationVisible ? .revalidateHere : .parkForReveal
        }
    }

    func park(_ windowID: CGWindowID, toWorkspace workspace: Int, screen: NSScreen,
              sourceWorkspace: Int?, sourceScreen: NSScreen) {
        pending[windowID] = Pending(workspace: workspace, screen: screen,
                                    sourceWorkspace: sourceWorkspace, sourceScreen: sourceScreen)
        hyprLog(.notice, .tiling, "minima revalidation parked: \(windowID) → ws\(workspace)"
                + " from ws\(sourceWorkspace.map(String.init) ?? "none")"
                + " — verified when that workspace is shown")
    }

    func incomingIDs(forWorkspace workspace: Int, screen: NSScreen) -> Set<CGWindowID> {
        var due: Set<CGWindowID> = []
        for (id, record) in pending where record.workspace == workspace && record.screen == screen {
            if workspaceFor(id) != workspace {
                cancel(id, reason: "moved again")
            } else if isFloating(id) {
                cancel(id, reason: "user floated it")
            } else {
                due.insert(id)
            }
        }
        return due
    }

    func noteReveal(_ consumed: Set<CGWindowID>, accepted: Set<CGWindowID>) {
        guard !consumed.isEmpty else { return }
        for id in consumed { pending.removeValue(forKey: id) }
        hyprLog(.notice, .tiling, "minima revalidation revealed:"
                + " spent=\(Self.list(consumed)) tiled=\(Self.list(consumed.intersection(accepted)))")
    }

    func cancel(_ windowID: CGWindowID, reason: String) {
        guard pending.removeValue(forKey: windowID) != nil else { return }
        hyprLog(.notice, .tiling, "minima revalidation cancelled: \(windowID) reason=\(reason)")
    }

    func cancelAll(reason: String) {
        guard !pending.isEmpty else { return }
        let ids = Set(pending.keys)
        pending.removeAll()
        hyprLog(.notice, .tiling, "minima revalidation cancelled: ids=\(Self.list(ids)) reason=\(reason)")
    }

    func forget(_ windowID: CGWindowID) {
        pending.removeValue(forKey: windowID)
    }

    private static func list(_ ids: Set<CGWindowID>) -> String {
        "[" + ids.sorted().map(String.init).joined(separator: ", ") + "]"
    }
}
