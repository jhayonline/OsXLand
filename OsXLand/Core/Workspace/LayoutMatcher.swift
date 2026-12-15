import Foundation

enum LayoutMatcher {
    struct Candidate: Equatable {
        let windowID: CGWindowID
        let bundleID: String
        let title: String
        let workspace: Int
    }

    struct Plan: Equatable {
        var workspaceByWindow: [CGWindowID: Int] = [:]
        var windowsByRef: [Int: [SavedWindowRef: [CGWindowID]]] = [:]
        var unmatchedRefs: [SavedWindowRef] = []
    }

    static func plan(_ snapshot: LayoutSnapshot, candidates: [Candidate], exactOnly: Bool = false) -> Plan {
        let leaves: [(workspace: Int, ref: SavedWindowRef)] = snapshot.workspaces.flatMap { layout in
            layout.refs.map { (layout.workspace, $0) }
        }
        var pick = [CGWindowID?](repeating: nil, count: leaves.count)
        var claimed = Set<CGWindowID>()

        func claim(_ i: Int, exactOnly: Bool) {
            let (workspace, ref) = leaves[i]
            var best: (id: CGWindowID, score: Int)?
            for c in candidates where !claimed.contains(c.windowID) && c.bundleID == ref.bundleID {
                let exact = !ref.title.isEmpty && c.title == ref.title
                if exactOnly && !exact { continue }
                let score = (exact ? 10 : 0) + (c.workspace == workspace ? 5 : 0)
                if let b = best, !(score > b.score || (score == b.score && c.windowID < b.id)) { continue }
                best = (c.windowID, score)
            }
            guard let id = best?.id else { return }
            claimed.insert(id)
            pick[i] = id
        }

        for i in leaves.indices where !leaves[i].ref.title.isEmpty { claim(i, exactOnly: true) }
        if !exactOnly {
            for i in leaves.indices where pick[i] == nil { claim(i, exactOnly: false) }
        }

        var plan = Plan()
        for (i, leaf) in leaves.enumerated() {
            guard let id = pick[i] else {
                plan.unmatchedRefs.append(leaf.ref)
                continue
            }
            plan.workspaceByWindow[id] = leaf.workspace
            plan.windowsByRef[leaf.workspace, default: [:]][leaf.ref, default: []].append(id)
        }
        return plan
    }
}
