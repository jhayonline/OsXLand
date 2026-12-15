import Foundation

enum BSPTargetEdge: CaseIterable, Equatable {
    case left
    case right
    case top
    case bottom
}

class BSPTree {
    struct StructuralFingerprint: Equatable {
        struct Node: Equatable {
            let path: String
            let windowID: CGWindowID?
            let splitRatio: CGFloat
            let userSetRatio: Bool
            let splitOverride: SplitDirection?
            let savedSplitRatio: CGFloat?
            let savedChildWasLeft: Bool?
            let savedSplitOverride: SplitDirection?
            let pendingSplitRatio: CGFloat?
            let pendingSplitOverride: SplitDirection?
        }

        let nodes: [Node]
    }

    var root: BSPNode = BSPNode()

    var lastLayoutRect: CGRect?

    func structuralFingerprint() -> StructuralFingerprint {
        var nodes: [StructuralFingerprint.Node] = []
        func walk(_ node: BSPNode, path: String) {
            nodes.append(StructuralFingerprint.Node(
                path: path,
                windowID: node.window?.windowID,
                splitRatio: node.splitRatio,
                userSetRatio: node.userSetRatio,
                splitOverride: node.splitOverride,
                savedSplitRatio: node.savedSplitRatio,
                savedChildWasLeft: node.savedChildWasLeft,
                savedSplitOverride: node.savedSplitOverride,
                pendingSplitRatio: node.pendingSplitRatio,
                pendingSplitOverride: node.pendingSplitOverride
            ))
            if let left = node.left { walk(left, path: path + "L") }
            if let right = node.right { walk(right, path: path + "R") }
        }
        walk(root, path: "")
        return StructuralFingerprint(nodes: nodes)
    }

    func deepClone() -> BSPTree {
        func clone(_ source: BSPNode, parent: BSPNode?) -> BSPNode {
            let copy = BSPNode(window: source.window)
            copy.parent = parent
            copy.splitRatio = source.splitRatio
            copy.userSetRatio = source.userSetRatio
            copy.splitOverride = source.splitOverride
            copy.splitOverrideIsAutomatic = source.splitOverrideIsAutomatic
            copy.savedSplitRatio = source.savedSplitRatio
            copy.savedChildWasLeft = source.savedChildWasLeft
            copy.savedSplitOverride = source.savedSplitOverride
            copy.savedSplitOverrideIsAutomatic = source.savedSplitOverrideIsAutomatic
            copy.pendingSplitRatio = source.pendingSplitRatio
            copy.pendingSplitOverride = source.pendingSplitOverride
            copy.pendingSplitOverrideIsAutomatic = source.pendingSplitOverrideIsAutomatic
            if let left = source.left { copy.left = clone(left, parent: copy) }
            if let right = source.right { copy.right = clone(right, parent: copy) }
            return copy
        }
        let tree = BSPTree()
        tree.root = clone(root, parent: nil)
        tree.lastLayoutRect = lastLayoutRect
        return tree
    }

    func adopt(_ other: BSPTree) {
        root = other.root
        lastLayoutRect = other.lastLayoutRect
    }

    func candidateTree(draggedID: CGWindowID, targetID: CGWindowID,
                       edge: BSPTargetEdge, maxDepth: Int) -> BSPTree? {
        guard draggedID != targetID,
              let dragged = allWindows.first(where: { $0.windowID == draggedID }),
              allWindows.contains(where: { $0.windowID == targetID }) else { return nil }
        let originalIDs = allWindows.map(\.windowID)
        let candidate = deepClone()
        candidate.remove(dragged)
        guard let targetWindow = candidate.allWindows.first(where: { $0.windowID == targetID }),
              let target = candidate.root.find(targetWindow), target.isLeaf,
              target.depth < maxDepth else { return nil }

        Self.split(target, adding: dragged, edge: edge)

        let candidateIDs = candidate.allWindows.map(\.windowID)
        guard candidate.root.allLeavesRightToLeft().allSatisfy({ $0.depth <= maxDepth }),
              candidateIDs.count == originalIDs.count,
              Set(candidateIDs) == Set(originalIDs),
              candidateIDs.count == Set(candidateIDs).count else { return nil }
        return candidate
    }

    func candidateTree(removing windowID: CGWindowID) -> BSPTree? {
        guard let window = allWindows.first(where: { $0.windowID == windowID }) else { return nil }
        let candidate = deepClone()
        candidate.remove(window)
        candidate.root.pruneEmptyNodes()
        return candidate
    }

    func candidateTree(inserting window: HyprWindow, beside targetID: CGWindowID,
                       edge: BSPTargetEdge, maxDepth: Int) -> BSPTree? {
        let originalIDs = allWindows.map(\.windowID)
        guard !originalIDs.contains(window.windowID),
              let targetWindow = allWindows.first(where: { $0.windowID == targetID }) else { return nil }
        let candidate = deepClone()
        guard let target = candidate.root.find(targetWindow), target.isLeaf,
              target.depth < maxDepth else { return nil }

        Self.split(target, adding: window, edge: edge)

        let candidateIDs = candidate.allWindows.map(\.windowID)
        guard candidate.root.allLeavesRightToLeft().allSatisfy({ $0.depth <= maxDepth }),
              candidateIDs.count == originalIDs.count + 1,
              Set(candidateIDs) == Set(originalIDs + [window.windowID]) else { return nil }
        return candidate
    }

    func candidateTree(rootedAt window: HyprWindow) -> BSPTree? {
        guard allWindows.isEmpty else { return nil }
        let candidate = BSPTree()
        candidate.root.window = window
        return candidate
    }

    @discardableResult
    func replaceWindowObject(with replacement: HyprWindow) -> Bool {
        guard let leaf = root.find(replacement) else { return false }
        leaf.window = replacement
        return true
    }

    func candidateTree(replacing windowID: CGWindowID, with replacement: HyprWindow) -> BSPTree? {
        guard !allWindows.contains(where: { $0.windowID == replacement.windowID }),
              let window = allWindows.first(where: { $0.windowID == windowID }) else { return nil }
        let candidate = deepClone()
        guard let leaf = candidate.root.find(window) else { return nil }
        leaf.window = replacement
        return candidate
    }

    private static func split(_ target: BSPNode, adding window: HyprWindow, edge: BSPTargetEdge) {
        let existing = target.window
        let addedNode = BSPNode(window: window)
        let targetNode = BSPNode(window: existing)
        let addedFirst = edge == .left || edge == .top
        target.window = nil
        target.left = addedFirst ? addedNode : targetNode
        target.right = addedFirst ? targetNode : addedNode
        target.left?.parent = target
        target.right?.parent = target
        target.splitRatio = TilingConfig.defaultRatio
        target.userSetRatio = false
        target.splitOverride = (edge == .left || edge == .right) ? .horizontal : .vertical
        target.splitOverrideIsAutomatic = false
        target.savedSplitRatio = nil
        target.savedChildWasLeft = nil
        target.savedSplitOverride = nil
        target.savedSplitOverrideIsAutomatic = false
        target.pendingSplitRatio = nil
        target.pendingSplitOverride = nil
        target.pendingSplitOverrideIsAutomatic = false
    }

    func insert(_ window: HyprWindow, beside target: BSPNode, onLeft: Bool,
                direction: SplitDirection, automatic: Bool = true, ratio: CGFloat, userSet: Bool) {
        let tenant = BSPNode(window: target.window)
        tenant.left = target.left
        tenant.right = target.right
        tenant.left?.parent = tenant
        tenant.right?.parent = tenant
        tenant.splitRatio = target.splitRatio
        tenant.userSetRatio = target.userSetRatio
        tenant.splitOverride = target.splitOverride
        tenant.splitOverrideIsAutomatic = target.splitOverrideIsAutomatic
        tenant.pendingSplitRatio = target.pendingSplitRatio
        tenant.pendingSplitOverride = target.pendingSplitOverride
        tenant.pendingSplitOverrideIsAutomatic = target.pendingSplitOverrideIsAutomatic

        let added = BSPNode(window: window)
        target.window = nil
        target.left = onLeft ? added : tenant
        target.right = onLeft ? tenant : added
        target.left?.parent = target
        target.right?.parent = target
        target.splitRatio = ratio
        target.userSetRatio = userSet
        target.splitOverride = direction
        target.splitOverrideIsAutomatic = automatic
        target.savedSplitRatio = nil
        target.savedChildWasLeft = nil
        target.savedSplitOverride = nil
        target.savedSplitOverrideIsAutomatic = false
        target.pendingSplitRatio = nil
        target.pendingSplitOverride = nil
        target.pendingSplitOverrideIsAutomatic = false
    }

    func node(holdingExactly ids: Set<CGWindowID>) -> BSPNode? {
        guard let first = ids.first,
              let start = allWindows.first(where: { $0.windowID == first }),
              var node = root.find(start) else { return nil }
        while true {
            let held = Set(node.allWindows().map(\.windowID))
            if held == ids { return node }
            guard held.isStrictSubset(of: ids), let parent = node.parent else { return nil }
            node = parent
        }
    }

    func dropAutomaticSplitOverrides(ifTurnedTo rect: CGRect) {
        defer { lastLayoutRect = rect }
        guard let last = lastLayoutRect,
              (last.width >= last.height) != (rect.width >= rect.height) else { return }
        root.clearAutomaticSplitOverrides()
    }

    @discardableResult
    func insert(_ window: HyprWindow, maxDepth: Int = Int.max) -> Bool {
        if root.isEmpty {
            root.window = window
            return true
        }

        guard let target = deepestRightLeaf(root) else { return false }

        if target.depth >= maxDepth {
            return false
        }

        target.insert(window)
        return true
    }

    @discardableResult
    func smartInsert(_ window: HyprWindow, maxDepth: Int, in rect: CGRect,
                     gap: CGFloat, padding: CGFloat, minSlotDimension: CGFloat) -> Bool {
        if root.isEmpty {
            root.window = window
            return true
        }

        let padded = rect.insetBy(dx: padding, dy: padding)
        let leaves = root.allLeavesRightToLeft()

        for leaf in leaves {
            guard leaf.depth < maxDepth else { continue }
            guard let leafRect = rectForNodeHelper(node: root, target: leaf, rect: padded, gap: gap) else { continue }

            let dir = leaf.direction(for: leafRect)
            let childMin: CGFloat
            switch dir {
            case .horizontal:
                childMin = min((leafRect.width - gap) / 2, leafRect.height)
            case .vertical:
                childMin = min(leafRect.width, (leafRect.height - gap) / 2)
            }

            if childMin >= minSlotDimension {
                leaf.insert(window)
                hyprLog(.debug, .lifecycle, "smart insert at depth \(leaf.depth) (\(Int(leafRect.width))x\(Int(leafRect.height)))")
                return true
            }
        }

        if let fallback = leaves.first(where: { $0.depth < maxDepth }) {
            fallback.insert(window)
            hyprLog(.debug, .lifecycle, "smart insert fallback — no slot met \(Int(minSlotDimension))px minimum")
            return true
        }

        return false
    }

    func remove(_ window: HyprWindow) {
        guard let node = root.find(window) else { return }

        if node === root {
            root = BSPNode()
            return
        }

        node.remove()
    }

    func compact(maxDepth: Int, in rect: CGRect, gap: CGFloat, padding: CGFloat, minSlotDimension: CGFloat) {
        let windows = allWindows
        guard windows.count > 1 else { return }

        root = BSPNode()
        for w in windows {
            smartInsert(w, maxDepth: maxDepth, in: rect, gap: gap,
                        padding: padding, minSlotDimension: minSlotDimension)
        }
    }

    func contains(_ window: HyprWindow) -> Bool {
        root.find(window) != nil
    }

    func swap(_ a: HyprWindow, _ b: HyprWindow) {
        guard let nodeA = root.find(a), let nodeB = root.find(b) else { return }
        nodeA.window = b
        nodeB.window = a
    }

    func toggleSplit(for window: HyprWindow, in rect: CGRect, gap: CGFloat, padding: CGFloat) {
        guard let leaf = root.find(window), let parent = leaf.parent else { return }

        let paddedRect = rect.insetBy(dx: padding, dy: padding)
        let currentDir = resolveDirection(of: parent, in: paddedRect, gap: gap)

        let newDir: SplitDirection = (currentDir == .horizontal) ? .vertical : .horizontal
        parent.splitOverride = newDir
        parent.splitOverrideIsAutomatic = false
    }

    private func resolveDirection(of target: BSPNode, in rect: CGRect, gap: CGFloat) -> SplitDirection {
        return resolveDirectionHelper(node: root, target: target, rect: rect, gap: gap) ?? .horizontal
    }

    private func resolveDirectionHelper(node: BSPNode, target: BSPNode, rect: CGRect, gap: CGFloat) -> SplitDirection? {
        if node === target {
            if let forced = node.splitOverride { return forced }
            return rect.width >= rect.height ? .horizontal : .vertical
        }

        guard let l = node.left, let r = node.right else { return nil }

        let dir: SplitDirection
        if let forced = node.splitOverride { dir = forced }
        else { dir = rect.width >= rect.height ? .horizontal : .vertical }

        let halfGap = gap / 2

        switch dir {
        case .horizontal:
            let mid = rect.origin.x + rect.width * node.splitRatio
            let leftRect = CGRect(x: rect.origin.x, y: rect.origin.y,
                                  width: mid - rect.origin.x - halfGap, height: rect.height)
            let rightRect = CGRect(x: mid + halfGap, y: rect.origin.y,
                                   width: rect.maxX - mid - halfGap, height: rect.height)
            return resolveDirectionHelper(node: l, target: target, rect: leftRect, gap: gap)
                ?? resolveDirectionHelper(node: r, target: target, rect: rightRect, gap: gap)

        case .vertical:
            let mid = rect.origin.y + rect.height * node.splitRatio
            let topRect = CGRect(x: rect.origin.x, y: rect.origin.y,
                                 width: rect.width, height: mid - rect.origin.y - halfGap)
            let bottomRect = CGRect(x: rect.origin.x, y: mid + halfGap,
                                    width: rect.width, height: rect.maxY - mid - halfGap)
            return resolveDirectionHelper(node: l, target: target, rect: topRect, gap: gap)
                ?? resolveDirectionHelper(node: r, target: target, rect: bottomRect, gap: gap)
        }
    }

    func rectForNode(_ target: BSPNode, in rect: CGRect, gap: CGFloat, padding: CGFloat) -> CGRect? {
        let padded = rect.insetBy(dx: padding, dy: padding)
        return rectForNodeHelper(node: root, target: target, rect: padded, gap: gap)
    }

    private func rectForNodeHelper(node top: BSPNode, target: BSPNode, rect: CGRect, gap: CGFloat) -> CGRect? {
        var path: [BSPNode] = [target]
        while path[path.count - 1] !== top, let parent = path[path.count - 1].parent { path.append(parent) }
        guard path[path.count - 1] === top else { return nil }

        var current = rect
        let halfGap = gap / 2
        for index in stride(from: path.count - 1, to: 0, by: -1) {
            let node = path[index], next = path[index - 1]
            guard let l = node.left, let r = node.right, l === next || r === next else { return nil }
            switch node.direction(for: current) {
            case .horizontal:
                let mid = current.origin.x + current.width * node.splitRatio
                current = l === next
                    ? CGRect(x: current.origin.x, y: current.origin.y,
                             width: mid - current.origin.x - halfGap, height: current.height)
                    : CGRect(x: mid + halfGap, y: current.origin.y,
                             width: current.maxX - mid - halfGap, height: current.height)
            case .vertical:
                let mid = current.origin.y + current.height * node.splitRatio
                current = l === next
                    ? CGRect(x: current.origin.x, y: current.origin.y,
                             width: current.width, height: mid - current.origin.y - halfGap)
                    : CGRect(x: current.origin.x, y: mid + halfGap,
                             width: current.width, height: current.maxY - mid - halfGap)
            }
        }
        return current
    }

    func adjustForMinSizes(_ conflicts: [(window: HyprWindow, actual: CGSize)],
                           in rect: CGRect, gap: CGFloat, padding: CGFloat,
                           givingWayOnUserSet: Bool = false) {
        let padded = rect.insetBy(dx: padding, dy: padding)

        for (window, actualSize) in conflicts {
            guard let leaf = root.find(window) else { continue }
            guard let leafRect = rectForNodeHelper(node: root, target: leaf, rect: padded, gap: gap) else { continue }

            if actualSize.width > leafRect.width + TilingConfig.minSizeConflictSlackPx,
               !adjustAxisRatio(from: leaf, needed: actualSize.width,
                                axis: .horizontal, rect: padded, gap: gap,
                                windowTitle: window.title, allowUserSet: false),
               givingWayOnUserSet {
                _ = adjustAxisRatio(from: leaf, needed: actualSize.width,
                                    axis: .horizontal, rect: padded, gap: gap,
                                    windowTitle: window.title, allowUserSet: true)
            }

            if actualSize.height > leafRect.height + TilingConfig.minSizeConflictSlackPx,
               !adjustAxisRatio(from: leaf, needed: actualSize.height,
                                axis: .vertical, rect: padded, gap: gap,
                                windowTitle: window.title, allowUserSet: false),
               givingWayOnUserSet {
                _ = adjustAxisRatio(from: leaf, needed: actualSize.height,
                                    axis: .vertical, rect: padded, gap: gap,
                                    windowTitle: window.title, allowUserSet: true)
            }
        }
    }

    @discardableResult
    private func adjustAxisRatio(from leaf: BSPNode, needed: CGFloat,
                                 axis: SplitDirection, rect: CGRect, gap: CGFloat,
                                 windowTitle: String?, allowUserSet: Bool) -> Bool {
        let halfGap = gap / 2
        var node: BSPNode = leaf

        while let parent = node.parent {
            defer { node = parent }
            if parent.userSetRatio && !allowUserSet { continue }
            guard let parentRect = rectForNodeHelper(node: root, target: parent, rect: rect, gap: gap) else { continue }
            guard parent.direction(for: parentRect) == axis else { continue }

            let isLeft = parent.left === node
            let extent = axis == .horizontal ? parentRect.width : parentRect.height
            guard extent > 0 else { continue }

            let raw = (needed + halfGap) / extent
            let clamped: CGFloat
            if isLeft {
                clamped = min(raw, TilingConfig.maxRatio)
                if clamped > parent.splitRatio {
                    parent.splitRatio = clamped
                    hyprLog(.debug, .lifecycle, "adjusted \(axis == .horizontal ? "H" : "V") ratio → \(String(format: "%.2f", clamped)) for '\(windowTitle ?? "?")'")
                }
            } else {
                clamped = max(1.0 - raw, TilingConfig.minRatio)
                if clamped < parent.splitRatio {
                    parent.splitRatio = clamped
                    hyprLog(.debug, .lifecycle, "adjusted \(axis == .horizontal ? "H" : "V") ratio → \(String(format: "%.2f", clamped)) for '\(windowTitle ?? "?")'")
                }
            }

            return true
        }
        return false
    }

    func applyResizeDelta(for window: HyprWindow, newFrame: CGRect,
                          in rect: CGRect, gap: CGFloat, padding: CGFloat) {
        let padded = rect.insetBy(dx: padding, dy: padding)
        guard let leaf = root.find(window) else { return }

        var node = leaf
        while let parent = node.parent {
            guard let parentRect = rectForNodeHelper(node: root, target: parent, rect: padded, gap: gap) else {
                node = parent
                continue
            }

            let isLeft = parent.left === node
            let dir = parent.direction(for: parentRect)

            switch dir {
            case .horizontal:
                let splitX: CGFloat
                if isLeft {
                    splitX = newFrame.maxX + gap / 2
                } else {
                    splitX = newFrame.origin.x - gap / 2
                }
                let newRatio = (splitX - parentRect.origin.x) / parentRect.width
                let clamped = min(max(newRatio, TilingConfig.minRatio), TilingConfig.maxRatio)
                if abs(clamped - parent.splitRatio) > TilingConfig.manualResizeRatioTolerance {
                    parent.splitRatio = clamped
                    parent.userSetRatio = true
                    hyprLog(.debug, .lifecycle, "manual resize: horizontal ratio → \(String(format: "%.2f", clamped))")
                }

            case .vertical:
                let splitY: CGFloat
                if isLeft {
                    splitY = newFrame.maxY + gap / 2
                } else {
                    splitY = newFrame.origin.y - gap / 2
                }
                let newRatio = (splitY - parentRect.origin.y) / parentRect.height
                let clamped = min(max(newRatio, TilingConfig.minRatio), TilingConfig.maxRatio)
                if abs(clamped - parent.splitRatio) > TilingConfig.manualResizeRatioTolerance {
                    parent.splitRatio = clamped
                    parent.userSetRatio = true
                    hyprLog(.debug, .lifecycle, "manual resize: vertical ratio → \(String(format: "%.2f", clamped))")
                }
            }

            node = parent
        }
    }

    func layout(in rect: CGRect, gap: CGFloat, padding: CGFloat) -> [(HyprWindow, CGRect)] {
        let padded = rect.insetBy(dx: padding, dy: padding)
        return root.layout(in: padded, gap: gap)
    }

    var allWindows: [HyprWindow] {
        root.allWindows()
    }

    func deepestRightLeafWindow() -> HyprWindow? {
        return deepestRightLeaf(root)?.window
    }

    private func deepestRightLeaf(_ node: BSPNode) -> BSPNode? {
        if node.isLeaf { return node }
        return deepestRightLeaf(node.right ?? node.left ?? node)
    }

    struct Snapshot {
        fileprivate let states: [NodeState]
        fileprivate struct NodeState {
            let node: BSPNode
            let splitRatio: CGFloat
            let userSetRatio: Bool
            let splitOverride: SplitDirection?
            let splitOverrideIsAutomatic: Bool
            let window: HyprWindow?
            let savedSplitRatio: CGFloat?
            let savedChildWasLeft: Bool?
            let savedSplitOverride: SplitDirection?
            let savedSplitOverrideIsAutomatic: Bool
            let pendingSplitRatio: CGFloat?
            let pendingSplitOverride: SplitDirection?
            let pendingSplitOverrideIsAutomatic: Bool
        }
    }

    func snapshot() -> Snapshot {
        var states: [Snapshot.NodeState] = []
        func walk(_ node: BSPNode) {
            states.append(Snapshot.NodeState(node: node,
                                             splitRatio: node.splitRatio,
                                             userSetRatio: node.userSetRatio,
                                             splitOverride: node.splitOverride,
                                             splitOverrideIsAutomatic: node.splitOverrideIsAutomatic,
                                             window: node.window,
                                             savedSplitRatio: node.savedSplitRatio,
                                             savedChildWasLeft: node.savedChildWasLeft,
                                             savedSplitOverride: node.savedSplitOverride,
                                             savedSplitOverrideIsAutomatic: node.savedSplitOverrideIsAutomatic,
                                             pendingSplitRatio: node.pendingSplitRatio,
                                             pendingSplitOverride: node.pendingSplitOverride,
                                             pendingSplitOverrideIsAutomatic: node.pendingSplitOverrideIsAutomatic))
            if let left = node.left { walk(left) }
            if let right = node.right { walk(right) }
        }
        walk(root)
        return Snapshot(states: states)
    }

    func restore(_ snapshot: Snapshot) {
        for state in snapshot.states {
            state.node.splitRatio = state.splitRatio
            state.node.userSetRatio = state.userSetRatio
            state.node.splitOverride = state.splitOverride
            state.node.splitOverrideIsAutomatic = state.splitOverrideIsAutomatic
            state.node.window = state.window
            state.node.savedSplitRatio = state.savedSplitRatio
            state.node.savedChildWasLeft = state.savedChildWasLeft
            state.node.savedSplitOverride = state.savedSplitOverride
            state.node.savedSplitOverrideIsAutomatic = state.savedSplitOverrideIsAutomatic
            state.node.pendingSplitRatio = state.pendingSplitRatio
            state.node.pendingSplitOverride = state.pendingSplitOverride
            state.node.pendingSplitOverrideIsAutomatic = state.pendingSplitOverrideIsAutomatic
        }
    }
}
