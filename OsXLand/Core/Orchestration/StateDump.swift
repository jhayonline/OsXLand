import CoreGraphics
import Foundation

struct StateDumpFormatter {
    struct ScreenState {
        let name: String
        let visibleWorkspace: Int
    }

    let screens: [ScreenState]
    let homeScreenNames: [Int: String]
    let visibleWorkspaces: Set<Int>
    let assignments: [CGWindowID: Int]
    let hidden: Set<CGWindowID>
    let reserved: Set<CGWindowID>
    let floating: Set<CGWindowID>
    let trees: [Int: [CGWindowID]]
    let scratchpad: Set<CGWindowID>
    var customScratchpads: [Int] = []
    var visibleScratchpad: Int? = nil
    let knownCount: Int
    var minima: [CGWindowID: MinSizeMemory.Entry] = [:]
    var fixedSizes: [FixedSize] = []
    var pendingRecovery: Set<CGWindowID> = []
    var unverifiedGeometry: Set<CGWindowID> = []

    private static let workspaceRange = Constants.workspaceRange

    func lines() -> [String] {
        var out = screens.map { "screen=\($0.name) visible=ws\($0.visibleWorkspace)" }

        var members: [Int: [CGWindowID]] = [:]
        for (id, workspace) in assignments where Self.workspaceRange.contains(workspace) {
            members[workspace, default: []].append(id)
        }

        for workspace in members.keys.sorted() {
            let assigned = members[workspace]!.sorted()
            let home = homeScreenNames[workspace] ?? "?"
            out.append("ws\(workspace) home=\(home)"
                + " visible=\(visibleWorkspaces.contains(workspace))"
                + " assigned=\(Self.list(assigned))"
                + " hidden=\(Self.list(assigned.filter(hidden.contains)))"
                + " reserved=\(Self.list(assigned.filter(reserved.contains)))"
                + " floating=\(Self.list(assigned.filter(floating.contains)))"
                + " tree(\(home))=\(Self.list(trees[workspace] ?? []))")
        }

        out.append("scratchpad=\(Self.list(scratchpad.sorted()))")
        var custom: [Int: [CGWindowID]] = Dictionary(uniqueKeysWithValues: customScratchpads.map { ($0, []) })
        for (id, workspace) in assignments where workspace >= ScratchpadID.firstCustom {
            custom[workspace, default: []].append(id)
        }
        for id in custom.keys.sorted() {
            let assigned = custom[id]!.sorted()
            out.append("scratchpad\(id)=\(Self.list(assigned))"
                + " visible=\(visibleScratchpad == id)"
                + " hidden=\(Self.list(assigned.filter(hidden.contains)))"
                + " floating=\(Self.list(assigned.filter(floating.contains)))")
        }
        out.append("minima=" + "[" + minima.keys.sorted().map {
            let entry = minima[$0]!
            return "\($0):" + Self.size(entry.size) + "(\(entry.provenance.rawValue))"
        }.joined(separator: ", ") + "]")
        if !fixedSizes.isEmpty {
            out.append("fixed=[" + fixedSizes.map {
                "\($0.bundleID ?? "none"):\($0.axis.rawValue)=\(String(format: "%g", Double($0.length)))"
            }.joined(separator: ", ") + "]")
        }
        out.append("recovery pending=\(Self.list(pendingRecovery.sorted()))"
            + " unverified=\(Self.list(unverifiedGeometry.sorted()))")
        out.append("known=\(knownCount) hidden=\(hidden.count)"
            + " reserved=\(reserved.count) floating=\(floating.count)")
        return out
    }

    private static func list(_ ids: [CGWindowID]) -> String {
        "[" + ids.map(String.init).joined(separator: ", ") + "]"
    }

    private static func size(_ size: CGSize) -> String {
        String(format: "%gx%g", Double(size.width), Double(size.height))
    }
}
