import Foundation

struct WindowRule: Codable, Equatable, Identifiable {
    var id: String { bundleID }

    let bundleID: String
    var workspace: Int
}

enum AppHome: Equatable {
    case workspace(Int)
    case scratchpad(ScratchpadID)
}

extension WindowRule {
    var home: AppHome? {
        if Constants.workspaceRange.contains(workspace) { return .workspace(workspace) }
        return ScratchpadID(workspace: workspace).map(AppHome.scratchpad)
    }

    static func home(forBundleID bundleID: String?, in rules: [WindowRule]) -> AppHome? {
        guard let bundleID else { return nil }
        return rules.first(where: { $0.bundleID == bundleID })?.home
    }

    static func pinnedWorkspace(forBundleID bundleID: String?, in rules: [WindowRule]) -> Int? {
        guard case .workspace(let workspace) = home(forBundleID: bundleID, in: rules) else { return nil }
        return workspace
    }

    static func newRules(forBundleIDs bundleIDs: [String], existing rules: [WindowRule]) -> [WindowRule] {
        var seen = Set(rules.map(\.bundleID))
        return bundleIDs.filter { seen.insert($0).inserted }
            .map { WindowRule(bundleID: $0, workspace: 1) }
    }
}
