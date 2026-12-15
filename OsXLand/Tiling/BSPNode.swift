import Foundation

enum SplitDirection: String, Codable, Equatable {
    case horizontal
    case vertical
}

class BSPNode {
    weak var parent: BSPNode?

    private var _splitRatio: CGFloat = TilingConfig.defaultRatio

    var splitRatio: CGFloat {
        get { _splitRatio }
        set { _splitRatio = max(TilingConfig.minRatio, min(TilingConfig.maxRatio, newValue)) }
    }

    var userSetRatio: Bool = false

    var splitOverride: SplitDirection? {
        didSet { splitOverrideIsAutomatic = false }
    }

    var splitOverrideIsAutomatic = false

    var window: HyprWindow?
    var left: BSPNode?
    var right: BSPNode?

    var savedSplitRatio: CGFloat?

    var savedChildWasLeft: Bool?

    var savedSplitOverride: SplitDirection?

    var savedSplitOverrideIsAutomatic = false

    var pendingSplitRatio: CGFloat?

    var pendingSplitOverride: SplitDirection?

    var pendingSplitOverrideIsAutomatic = false

    var isLeaf: Bool { window != nil || (left == nil && right == nil) }

    var isEmpty: Bool { window == nil && left == nil && right == nil }

    var depth: Int {
        var d = 0
        var node = parent
        while node != nil { d += 1; node = node?.parent }
        return d
    }

    init(window: HyprWindow? = nil) {
        self.window = window
    }

    func insert(_ newWindow: HyprWindow) {
        guard isLeaf else { return }

        let existing = self.window

        let restoredRatio = self.savedSplitRatio
        let restoredOverride = self.savedSplitOverride
        let restoredOverrideIsAutomatic = self.savedSplitOverrideIsAutomatic
        let newWindowGoesLeft = restoredRatio != nil && self.savedChildWasLeft == true

        self.window = nil
        self.splitRatio = TilingConfig.defaultRatio
        self.userSetRatio = false
        self.splitOverride = nil
        self.splitOverrideIsAutomatic = false
        self.savedSplitRatio = nil
        self.savedChildWasLeft = nil
        self.savedSplitOverride = nil
        self.savedSplitOverrideIsAutomatic = false
        self.pendingSplitRatio = nil
        self.pendingSplitOverride = nil
        self.pendingSplitOverrideIsAutomatic = false

        if newWindowGoesLeft {
            self.left = BSPNode(window: newWindow)
            self.right = BSPNode(window: existing)
        } else {
            self.left = BSPNode(window: existing)
            self.right = BSPNode(window: newWindow)
        }
        self.left?.parent = self
        self.right?.parent = self

        if let ratio = restoredRatio {
            self.pendingSplitRatio = ratio
            self.pendingSplitOverride = restoredOverride
            self.pendingSplitOverrideIsAutomatic = restoredOverrideIsAutomatic
        }
    }

    func remove() {
        guard let parent = parent else { return }

        let wasLeft = parent.left === self
        let sibling = wasLeft ? parent.right : parent.left

        let remembers = parent.userSetRatio && sibling?.isLeaf == true
        let lostRatio = parent.splitRatio
        let lostOverride = parent.splitOverride
        let lostOverrideIsAutomatic = parent.splitOverrideIsAutomatic

        parent.window = sibling?.window
        parent.left = sibling?.left
        parent.right = sibling?.right
        parent.splitRatio = sibling?.splitRatio ?? TilingConfig.defaultRatio
        parent.userSetRatio = sibling?.userSetRatio ?? false
        parent.splitOverride = sibling?.splitOverride
        parent.splitOverrideIsAutomatic = sibling?.splitOverrideIsAutomatic ?? false
        parent.pendingSplitRatio = sibling?.pendingSplitRatio
        parent.pendingSplitOverride = sibling?.pendingSplitOverride
        parent.pendingSplitOverrideIsAutomatic = sibling?.pendingSplitOverrideIsAutomatic ?? false

        if remembers {
            parent.savedSplitRatio = lostRatio
            parent.savedChildWasLeft = wasLeft
            parent.savedSplitOverride = lostOverride
            parent.savedSplitOverrideIsAutomatic = lostOverrideIsAutomatic
        } else {
            parent.savedSplitRatio = sibling?.savedSplitRatio
            parent.savedChildWasLeft = sibling?.savedChildWasLeft
            parent.savedSplitOverride = sibling?.savedSplitOverride
            parent.savedSplitOverrideIsAutomatic = sibling?.savedSplitOverrideIsAutomatic ?? false
        }

        parent.left?.parent = parent
        parent.right?.parent = parent
    }

    func find(_ target: HyprWindow) -> BSPNode? {
        if window == target { return self }
        return left?.find(target) ?? right?.find(target)
    }

    func applySavedRatios() {
        if !isLeaf, let ratio = pendingSplitRatio {
            self.splitRatio = ratio
            self.userSetRatio = true
            if let restored = pendingSplitOverride {
                self.splitOverride = restored
                self.splitOverrideIsAutomatic = pendingSplitOverrideIsAutomatic
            }
            self.pendingSplitRatio = nil
            self.pendingSplitOverride = nil
            self.pendingSplitOverrideIsAutomatic = false
        }
        left?.applySavedRatios()
        right?.applySavedRatios()
    }

    func forgetSavedBoundaries() {
        savedSplitRatio = nil
        savedChildWasLeft = nil
        savedSplitOverride = nil
        savedSplitOverrideIsAutomatic = false
        pendingSplitRatio = nil
        pendingSplitOverride = nil
        pendingSplitOverrideIsAutomatic = false
        left?.forgetSavedBoundaries()
        right?.forgetSavedBoundaries()
    }

    func clearAutomaticSplitOverrides() {
        if splitOverrideIsAutomatic {
            splitOverride = nil
            splitOverrideIsAutomatic = false
        }
        left?.clearAutomaticSplitOverrides()
        right?.clearAutomaticSplitOverrides()
    }

    func resetSplitRatios() {
        if !isLeaf && !userSetRatio {
            splitRatio = TilingConfig.defaultRatio
        }
        left?.resetSplitRatios()
        right?.resetSplitRatios()
    }

    func clearUserSetRatios() {
        userSetRatio = false
        left?.clearUserSetRatios()
        right?.clearUserSetRatios()
    }

    func allWindows() -> [HyprWindow] {
        var result: [HyprWindow] = []
        collectWindows(into: &result)
        return result
    }

    private func collectWindows(into result: inout [HyprWindow]) {
        if let w = window { result.append(w); return }
        left?.collectWindows(into: &result)
        right?.collectWindows(into: &result)
    }

    func allLeavesRightToLeft() -> [BSPNode] {
        var result: [BSPNode] = []
        collectLeavesRightToLeft(into: &result)
        return result
    }

    private func collectLeavesRightToLeft(into result: inout [BSPNode]) {
        if isLeaf && window != nil { result.append(self); return }
        right?.collectLeavesRightToLeft(into: &result)
        left?.collectLeavesRightToLeft(into: &result)
    }

    @discardableResult
    func pruneEmptyNodes() -> Bool {
        left?.pruneEmptyNodes() == true ? (left = nil) : ()
        right?.pruneEmptyNodes() == true ? (right = nil) : ()

        if !isLeaf {
            if left == nil, let r = right {
                window = r.window; left = r.left; right = r.right
                left?.parent = self; right?.parent = self
                return pruneEmptyNodes()
            }
            if right == nil, let l = left {
                window = l.window; left = l.left; right = l.right
                left?.parent = self; right?.parent = self
                return pruneEmptyNodes()
            }
        }

        return isEmpty
    }

    func direction(for rect: CGRect) -> SplitDirection {
        if let forced = splitOverride { return forced }
        return rect.width >= rect.height ? .horizontal : .vertical
    }

    func layout(in rect: CGRect, gap: CGFloat) -> [(HyprWindow, CGRect)] {
        if let w = window {
            return [(w, rect)]
        }

        guard let l = left, let r = right else {
            return []
        }

        let halfGap = gap / 2
        let dir = direction(for: rect)

        switch dir {
        case .horizontal:
            let mid = rect.origin.x + rect.width * splitRatio
            let leftRect = CGRect(
                x: rect.origin.x,
                y: rect.origin.y,
                width: mid - rect.origin.x - halfGap,
                height: rect.height
            )
            let rightRect = CGRect(
                x: mid + halfGap,
                y: rect.origin.y,
                width: rect.maxX - mid - halfGap,
                height: rect.height
            )
            return l.layout(in: leftRect, gap: gap) + r.layout(in: rightRect, gap: gap)

        case .vertical:
            let mid = rect.origin.y + rect.height * splitRatio
            let topRect = CGRect(
                x: rect.origin.x,
                y: rect.origin.y,
                width: rect.width,
                height: mid - rect.origin.y - halfGap
            )
            let bottomRect = CGRect(
                x: rect.origin.x,
                y: mid + halfGap,
                width: rect.width,
                height: rect.maxY - mid - halfGap
            )
            return l.layout(in: topRect, gap: gap) + r.layout(in: bottomRect, gap: gap)
        }
    }
}
