import Foundation

enum LayoutFit {
    struct Floor: Equatable {
        var size: CGSize
        var provenance: MinSizeProvenance?

        static let none = Floor(size: .zero, provenance: nil)

        var isEvidence: Bool {
            (provenance == .observed || provenance == .appHint) && (size.width > 0 || size.height > 0)
        }
    }

    enum Policy: String {
        case user
        case automatic
    }

    struct Request {
        var tree: BSPTree
        var rect: CGRect
        var gap: CGFloat
        var padding: CGFloat
        var policy: Policy
        var floor: (HyprWindow) -> Floor
        var maxDepth: Int = TilingConfig.defaultMaxDepth
        var minSlotDimension: CGFloat = TilingConfig.minSlotDimension
        var protectedIDs: Set<CGWindowID> = []
        var newcomerIDs: Set<CGWindowID> = []
    }

    enum Reshape: String {
        case flippedAxes, droppedUserPins, rebuilt
    }

    enum Verdict {
        case fits(BSPTree)
        case reshaped(BSPTree, how: Reshape)
        case cannotFit(drop: [CGWindowID], rest: BSPTree)
        case refused(conflict: CGWindowID)

        var tree: BSPTree? {
            switch self {
            case .fits(let tree), .reshaped(let tree, _): return tree
            case .cannotFit(_, let rest): return rest
            case .refused: return nil
            }
        }
    }

    static let slack = TilingConfig.minSizeConflictSlackPx
    static let tolerance: CGFloat = 0.001

    static func judge(_ request: Request) -> Verdict {
        let fit = Context(rect: request.rect, gap: request.gap, padding: request.padding,
                          maxDepth: request.maxDepth, minSlotDimension: request.minSlotDimension,
                          floors: Dictionary(request.tree.allWindows.map { ($0.windowID, request.floor($0)) },
                                             uniquingKeysWith: { first, _ in first }))
        return fit.judge(request.tree, policy: request.policy,
                         newcomers: request.newcomerIDs, protected: request.protectedIDs)
    }

    static let exactDropLimit = 8

    static func chooseDrops(_ request: Request, frames: [CGWindowID: CGRect]) -> [CGWindowID] {
        let fit = Context(rect: request.rect, gap: request.gap, padding: request.padding,
                          maxDepth: request.maxDepth, minSlotDimension: request.minSlotDimension,
                          floors: Dictionary(request.tree.allWindows.map { ($0.windowID, request.floor($0)) },
                                             uniquingKeysWith: { first, _ in first }))
        let rank = Dictionary(fit.ordered(request.tree.allWindows).enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
        var left = frames.compactMapValues { frame -> CGRect? in
            let clipped = frame.intersection(request.rect)
            return clipped.isNull || clipped.isEmpty ? nil : clipped
        }
        func tier(_ id: CGWindowID) -> Int {
            request.newcomerIDs.contains(id) ? 0 : request.protectedIDs.contains(id) ? 2 : 1
        }
        if left.count <= exactDropLimit {
            return exactDrops(left, tier: tier, rank: { rank[$0] ?? Int.max })
        }
        var drop: [CGWindowID] = []
        while true {
            let counts = left.mapValues { frame in left.values.filter { overlaps(frame, $0) }.count - 1 }
            let candidates = counts.filter { $0.value > 0 }.map(\.key)
            guard let next = candidates.min(by: { a, b in
                if tier(a) != tier(b) { return tier(a) < tier(b) }
                if counts[a]! != counts[b]! { return counts[a]! > counts[b]! }
                return (rank[a] ?? Int.max, a) < (rank[b] ?? Int.max, b)
            }) else { return drop }
            drop.append(next)
            left.removeValue(forKey: next)
        }
    }

    private static func exactDrops(_ frames: [CGWindowID: CGRect], tier: (CGWindowID) -> Int,
                                   rank: (CGWindowID) -> Int) -> [CGWindowID] {
        let ids = frames.keys.sorted()
        var pairs: [(Int, Int)] = []
        for i in ids.indices {
            for j in ids.indices where j > i && overlaps(frames[ids[i]]!, frames[ids[j]]!) { pairs.append((i, j)) }
        }
        guard !pairs.isEmpty else { return [] }
        func cost(_ set: [CGWindowID]) -> [Int] {
            let protected = set.filter { tier($0) == 2 }.count
            let incumbents = set.filter { tier($0) == 1 }.count
            let ranks: [Int] = set.map(rank).sorted()
            let order: [Int] = set.map { Int($0) }
            return [set.count, protected, incumbents] + ranks + order
        }
        var best: (cost: [Int], set: [CGWindowID])?
        for mask in 1..<(1 << ids.count) {
            guard pairs.allSatisfy({ mask & (1 << $0.0) != 0 || mask & (1 << $0.1) != 0 }) else { continue }
            let set = ids.indices.filter { mask & (1 << $0) != 0 }.map { ids[$0] }
            let c = cost(set)
            if best == nil || c.lexicographicallyPrecedes(best!.cost) { best = (c, set) }
        }
        return (best?.set ?? []).sorted { (tier($0), rank($0), $0) < (tier($1), rank($1), $1) }
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.width > 1 && shared.height > 1
    }

    static func minimumExtent(_ node: BSPNode, direction: (BSPNode) -> SplitDirection,
                              gap: CGFloat, floor: (HyprWindow) -> CGSize) -> CGSize {
        extent(of: node, direction: direction, gap: gap, floor: floor, slack: slack)
    }

    static func solveRatios(_ tree: BSPTree, in rect: CGRect, gap: CGFloat, padding: CGFloat,
                            floor: (HyprWindow) -> CGSize) -> BSPTree? {
        let fit = Context(rect: rect, gap: gap, padding: padding, maxDepth: TilingConfig.defaultMaxDepth,
                          minSlotDimension: TilingConfig.minSlotDimension,
                          floors: Dictionary(tree.allWindows.map {
                              ($0.windowID, Floor(size: floor($0), provenance: .observed))
                          }, uniquingKeysWith: { first, _ in first }))
        if fit.holdsInFull(tree) { return tree }
        let axes = fit.currentAxes(tree)
        guard fit.fits(tree, on: axes) else { return nil }
        return fit.checked(fit.settleRatios(tree, axes: axes))
    }

    static func meetsEvidenceFloors(_ tree: BSPTree, in rect: CGRect, gap: CGFloat, padding: CGFloat,
                                    floor: (HyprWindow) -> Floor) -> Bool {
        tree.layout(in: rect, gap: gap, padding: padding).allSatisfy { window, slot in
            let floor = floor(window)
            guard floor.isEvidence else { return true }
            return floor.size.width <= slot.width + slack + 2 * tolerance
                && floor.size.height <= slot.height + slack + 2 * tolerance
        }
    }

    static func standsOn(_ layouts: [(HyprWindow, CGRect)], originals: [CGWindowID: CGRect],
                         tolerance: CGFloat) -> Bool {
        guard !layouts.isEmpty else { return false }
        return layouts.allSatisfy { window, target in
            guard let original = originals[window.windowID] else { return false }
            return abs(original.minX - target.minX) <= tolerance
                && abs(original.minY - target.minY) <= tolerance
                && abs(original.width - target.width) <= tolerance
                && abs(original.height - target.height) <= tolerance
        }
    }

    private static func children(of rect: CGRect, direction: SplitDirection, ratio: CGFloat,
                                 gap: CGFloat) -> (CGRect, CGRect) {
        let halfGap = gap / 2
        switch direction {
        case .horizontal:
            let mid = rect.origin.x + rect.width * ratio
            return (CGRect(x: rect.origin.x, y: rect.origin.y,
                           width: mid - rect.origin.x - halfGap, height: rect.height),
                    CGRect(x: mid + halfGap, y: rect.origin.y,
                           width: rect.maxX - mid - halfGap, height: rect.height))
        case .vertical:
            let mid = rect.origin.y + rect.height * ratio
            return (CGRect(x: rect.origin.x, y: rect.origin.y,
                           width: rect.width, height: mid - rect.origin.y - halfGap),
                    CGRect(x: rect.origin.x, y: mid + halfGap,
                           width: rect.width, height: rect.maxY - mid - halfGap))
        }
    }

    private static func combined(_ a: CGFloat, _ b: CGFloat, gap: CGFloat) -> CGFloat {
        max(a + b + gap,
            (a + gap / 2) / TilingConfig.maxRatio,
            (b + gap / 2) / (1 - TilingConfig.minRatio))
    }

    private static func isUserPin(_ node: BSPNode) -> Bool {
        node.splitOverride != nil && !node.splitOverrideIsAutomatic
    }

    private static func splits(_ node: BSPNode) -> [BSPNode] {
        guard node.window == nil, let left = node.left, let right = node.right else { return [] }
        return [node] + splits(left) + splits(right)
    }

    private static func extent(of node: BSPNode, direction: (BSPNode) -> SplitDirection, gap: CGFloat,
                               floor: (HyprWindow) -> CGSize, slack: CGFloat) -> CGSize {
        if let window = node.window {
            let raw = floor(window)
            return CGSize(width: max(0, raw.width - slack), height: max(0, raw.height - slack))
        }
        guard let left = node.left, let right = node.right else { return .zero }
        let a = extent(of: left, direction: direction, gap: gap, floor: floor, slack: slack)
        let b = extent(of: right, direction: direction, gap: gap, floor: floor, slack: slack)
        switch direction(node) {
        case .horizontal:
            return CGSize(width: combined(a.width, b.width, gap: gap), height: max(a.height, b.height))
        case .vertical:
            return CGSize(width: max(a.width, b.width), height: combined(a.height, b.height, gap: gap))
        }
    }

    private static func curve(_ node: BSPNode, gap: CGFloat, floor: (HyprWindow) -> CGSize,
                              axes: (BSPNode) -> [SplitDirection]) -> [CGSize] {
        if let window = node.window {
            let raw = floor(window)
            return [CGSize(width: max(0, raw.width - slack), height: max(0, raw.height - slack))]
        }
        guard let left = node.left, let right = node.right else { return [] }
        let a = curve(left, gap: gap, floor: floor, axes: axes)
        let b = curve(right, gap: gap, floor: floor, axes: axes)
        var front: [CGSize] = []
        for axis in axes(node) {
            let swapped = axis == .vertical
            let joined = sideBySide(swapped ? transposed(a) : a, swapped ? transposed(b) : b, gap: gap)
            front = merged(front, swapped ? transposed(joined) : joined)
        }
        return front
    }

    private static func sideBySide(_ a: [CGSize], _ b: [CGSize], gap: CGFloat) -> [CGSize] {
        var i = a.count - 1, j = b.count - 1
        var widthA = CGFloat.infinity, widthB = CGFloat.infinity
        var widestFirst: [CGSize] = []
        while i >= 0 || j >= 0 {
            let height = min(i >= 0 ? a[i].height : .infinity, j >= 0 ? b[j].height : .infinity)
            while i >= 0, a[i].height <= height { widthA = min(widthA, a[i].width); i -= 1 }
            while j >= 0, b[j].height <= height { widthB = min(widthB, b[j].width); j -= 1 }
            guard widthA.isFinite, widthB.isFinite else { continue }
            let width = combined(widthA, widthB, gap: gap)
            if let last = widestFirst.last, last.width <= width { continue }
            widestFirst.append(CGSize(width: width, height: height))
        }
        return widestFirst.reversed()
    }

    private static func transposed(_ front: [CGSize]) -> [CGSize] {
        front.reversed().map { CGSize(width: $0.height, height: $0.width) }
    }

    private static func merged(_ a: [CGSize], _ b: [CGSize]) -> [CGSize] {
        var i = 0, j = 0
        var front: [CGSize] = []
        while i < a.count || j < b.count {
            let takeA = j >= b.count || (i < a.count && (a[i].width, a[i].height) <= (b[j].width, b[j].height))
            let point = takeA ? a[i] : b[j]
            if takeA { i += 1 } else { j += 1 }
            if let last = front.last, last.height <= point.height { continue }
            front.append(point)
        }
        return front
    }

    private static func without(_ ids: [CGWindowID], from tree: BSPTree) -> BSPTree {
        guard !ids.isEmpty else { return tree }
        let result = tree.deepClone()
        for window in result.allWindows where ids.contains(window.windowID) { result.remove(window) }
        result.root.pruneEmptyNodes()
        return result
    }

    private struct Shape {
        var tree: BSPTree
        var how: Reshape?
        var dropped: [CGWindowID] = []
    }

    private struct Context {
        let rect: CGRect
        let gap: CGFloat
        let padding: CGFloat
        let maxDepth: Int
        let minSlotDimension: CGFloat
        let floors: [CGWindowID: Floor]

        var inner: CGRect { rect.insetBy(dx: padding, dy: padding) }

        func evidence(_ window: HyprWindow) -> CGSize {
            guard let floor = floors[window.windowID], floor.isEvidence else { return .zero }
            return floor.size
        }

        func fits(_ size: CGSize, in frame: CGRect, slack: CGFloat) -> Bool {
            size.width <= frame.width + slack + LayoutFit.tolerance
                && size.height <= frame.height + slack + LayoutFit.tolerance
        }

        func holdsInFull(_ tree: BSPTree) -> Bool {
            tree.layout(in: rect, gap: gap, padding: padding).allSatisfy { window, slot in
                fits(evidence(window), in: slot, slack: 0)
            }
        }

        func currentAxes(_ tree: BSPTree) -> [ObjectIdentifier: SplitDirection] {
            var result: [ObjectIdentifier: SplitDirection] = [:]
            func walk(_ node: BSPNode, _ frame: CGRect) {
                guard node.window == nil, let left = node.left, let right = node.right else { return }
                let axis = node.direction(for: frame)
                result[ObjectIdentifier(node)] = axis
                let (first, second) = LayoutFit.children(of: frame, direction: axis, ratio: node.splitRatio, gap: gap)
                walk(left, first)
                walk(right, second)
            }
            walk(tree.root, inner)
            return result
        }

        func fits(_ tree: BSPTree, on axes: [ObjectIdentifier: SplitDirection]) -> Bool {
            let need = LayoutFit.extent(of: tree.root, direction: { axes[ObjectIdentifier($0)] ?? .horizontal },
                                        gap: gap, floor: evidence, slack: LayoutFit.slack)
            return fits(need, in: inner, slack: 0)
        }

        func chosenAxes(_ tree: BSPTree, freeingUserPins: Bool) -> [ObjectIdentifier: SplitDirection]? {
            var axes = currentAxes(tree)
            let nodes = LayoutFit.splits(tree.root)
            let free = nodes.filter { freeingUserPins || !LayoutFit.isUserPin($0) }
            var open = Set(free.map(ObjectIdentifier.init))
            func fitsSomehow() -> Bool {
                let points = LayoutFit.curve(tree.root, gap: gap, floor: evidence) { node in
                    let id = ObjectIdentifier(node)
                    return open.contains(id) ? [.horizontal, .vertical] : [axes[id] ?? .horizontal]
                }
                return points.isEmpty || points.contains { fits($0, in: inner, slack: 0) }
            }
            guard fitsSomehow() else { return nil }
            for node in free.filter(LayoutFit.isUserPin) + free.filter({ !LayoutFit.isUserPin($0) }) {
                let id = ObjectIdentifier(node)
                open.remove(id)
                if !fitsSomehow(), let now = axes[id] { axes[id] = now == .horizontal ? .vertical : .horizontal }
            }
            return axes
        }

        func how(_ tree: BSPTree, _ axes: [ObjectIdentifier: SplitDirection]) -> Reshape? {
            let current = currentAxes(tree)
            let flipped = LayoutFit.splits(tree.root).filter { axes[ObjectIdentifier($0)] != current[ObjectIdentifier($0)] }
            if flipped.isEmpty { return nil }
            return flipped.contains(where: LayoutFit.isUserPin) ? .droppedUserPins : .flippedAxes
        }

        func ordered(_ windows: [HyprWindow]) -> [CGWindowID] {
            windows.sorted { lhs, rhs in
                let left = evidence(lhs), right = evidence(rhs)
                if left.width * left.height != right.width * right.height {
                    return left.width * left.height > right.width * right.height
                }
                if left.width + left.height != right.width + right.height {
                    return left.width + left.height > right.width + right.height
                }
                return lhs.windowID > rhs.windowID
            }.map(\.windowID)
        }

        func judge(_ tree: BSPTree, policy: Policy, newcomers: Set<CGWindowID>,
                   protected: Set<CGWindowID>) -> Verdict {
            if holdsInFull(tree) { return .fits(tree) }
            let (unplaceable, rest) = policy == .automatic ? dropUnplaceable(tree) : ([], tree)
            if rest.allWindows.isEmpty {
                let windows = tree.allWindows
                let order = ordered(windows.filter { newcomers.contains($0.windowID) })
                    + ordered(windows.filter { !newcomers.contains($0.windowID) && !protected.contains($0.windowID) })
                    + ordered(windows.filter { !newcomers.contains($0.windowID) && protected.contains($0.windowID) })
                let leaving = Array(order.dropLast())
                return .cannotFit(drop: leaving, rest: LayoutFit.without(leaving, from: tree))
            }
            let settle = { (tree: BSPTree, axes: [ObjectIdentifier: SplitDirection]) in
                checked(settleRatios(tree, axes: axes))
            }
            guard let shape = shape(rest, policy: policy, newcomers: newcomers, protected: protected,
                                    settle: settle) else {
                return .refused(conflict: biggestOverflow(tree))
            }
            let drop = unplaceable + shape.dropped
            if !drop.isEmpty { return .cannotFit(drop: drop, rest: shape.tree) }
            guard let how = shape.how else { return .fits(shape.tree) }
            return .reshaped(shape.tree, how: how)
        }

        func dropUnplaceable(_ tree: BSPTree) -> (drop: [CGWindowID], rest: BSPTree) {
            let drop = ordered(tree.allWindows.filter { !fits(evidence($0), in: inner, slack: LayoutFit.slack) })
            return (drop, LayoutFit.without(drop, from: tree))
        }

        func shape(_ tree: BSPTree, policy: Policy, newcomers: Set<CGWindowID>,
                   protected: Set<CGWindowID>,
                   settle: (BSPTree, [ObjectIdentifier: SplitDirection]) -> BSPTree?) -> Shape? {
            if let axes = chosenAxes(tree, freeingUserPins: false), let settled = settle(tree, axes) {
                return Shape(tree: settled, how: how(tree, axes))
            }
            guard policy == .automatic else { return nil }
            let windows = tree.allWindows
            let arriving = windows.filter { newcomers.contains($0.windowID) }
            let dropped = arriving.count < windows.count ? ordered(arriving) : []
            let incumbents = LayoutFit.without(dropped, from: tree)
            if let axes = chosenAxes(incumbents, freeingUserPins: true), let settled = settle(incumbents, axes) {
                return Shape(tree: settled, how: how(incumbents, axes), dropped: dropped)
            }
            if let fresh = rebuilt(incumbents), let axes = chosenAxes(fresh, freeingUserPins: false),
               let settled = settle(fresh, axes) {
                return Shape(tree: settled, how: .rebuilt, dropped: dropped)
            }
            let staying = incumbents.allWindows
            let order = ordered(staying.filter { !protected.contains($0.windowID) })
                + ordered(staying.filter { protected.contains($0.windowID) })
            for count in 1...order.count {
                let rest = LayoutFit.without(Array(order.prefix(count)), from: incumbents)
                if let axes = chosenAxes(rest, freeingUserPins: true), let settled = settle(rest, axes) {
                    return Shape(tree: settled, how: nil, dropped: dropped + order.prefix(count))
                }
            }
            return Shape(tree: BSPTree(), how: nil, dropped: dropped + order)
        }

        func rebuilt(_ tree: BSPTree) -> BSPTree? {
            let windows = tree.allWindows
            guard windows.count > 1 else { return nil }
            let ordered = windows.enumerated().sorted { lhs, rhs in
                let left = evidence(lhs.element), right = evidence(rhs.element)
                if left.width != right.width { return left.width > right.width }
                if left.height != right.height { return left.height > right.height }
                return lhs.offset < rhs.offset
            }.map(\.element)
            let engine = LayoutEngine(gapSize: gap, outerPadding: padding, minSlotDimension: minSlotDimension)
            let fresh = BSPTree()
            for window in ordered {
                guard engine.smartInsertFitting(window, into: fresh, maxDepth: maxDepth, rect: rect, logging: false,
                                                minimumSize: { $0.map(evidence) ?? .zero })
                else { return nil }
            }
            return fresh
        }

        func settleRatios(_ tree: BSPTree, axes: [ObjectIdentifier: SplitDirection]) -> BSPTree {
            let plain = settled(tree, axes: axes, guessing: false)
            guard floors.values.contains(where: { !$0.isEvidence && $0.size != .zero }) else { return plain }
            let aimed = settled(tree, axes: axes, guessing: true)
            let pins = { (tree: BSPTree) in
                LayoutFit.splits(tree.root).map { "\(String(describing: $0.splitOverride)) \($0.splitOverrideIsAutomatic)" }
            }
            return pins(aimed) == pins(plain) ? aimed : plain
        }

        func guess(_ window: HyprWindow) -> CGSize { floors[window.windowID]?.size ?? .zero }

        func settled(_ tree: BSPTree, axes: [ObjectIdentifier: SplitDirection], guessing: Bool) -> BSPTree {
            let axis: (BSPNode) -> SplitDirection = { axes[ObjectIdentifier($0)] ?? .horizontal }
            let result = tree.deepClone()
            result.lastLayoutRect = rect
            func walk(_ original: BSPNode, _ copy: BSPNode, _ frame: CGRect) {
                guard original.window == nil, let left = original.left, let right = original.right,
                      let copyLeft = copy.left, let copyRight = copy.right else { return }
                let along = axis(original)
                let span = along == .horizontal ? frame.width : frame.height
                let noise = span > 0 ? LayoutFit.tolerance / span : 0
                func bounds(_ floor: (HyprWindow) -> CGSize, slack: CGFloat) -> (lo: CGFloat, hi: CGFloat)? {
                    let a = LayoutFit.extent(of: left, direction: axis, gap: gap, floor: floor, slack: slack)
                    let b = LayoutFit.extent(of: right, direction: axis, gap: gap, floor: floor, slack: slack)
                    let lo = max(TilingConfig.minRatio, ((along == .horizontal ? a.width : a.height) + gap / 2) / span)
                    let hi = min(TilingConfig.maxRatio, 1 - ((along == .horizontal ? b.width : b.height) + gap / 2) / span)
                    return span > 0 && lo <= hi + 2 * noise ? (lo, hi) : nil
                }
                func range(_ floor: (HyprWindow) -> CGSize, slack: CGFloat) -> ClosedRange<CGFloat>? {
                    bounds(floor, slack: slack).map { $0.lo...max($0.lo, $0.hi) }
                }
                var ratio = original.splitRatio
                let holds = { (bounds: (lo: CGFloat, hi: CGFloat)?) in
                    bounds.map { ratio >= $0.lo - noise && ratio <= $0.hi + noise } ?? false
                }
                let full = range(evidence, slack: 0), tight = range(evidence, slack: LayoutFit.slack)
                if holds(bounds(evidence, slack: 0)) {
                } else if holds(bounds(evidence, slack: LayoutFit.slack)) {
                    if let full { ratio = ratio.clamped(to: full) }
                } else if let target = (guessing ? range(guess, slack: 0) : nil) ?? full ?? tight {
                    ratio = ratio.clamped(to: target)
                }
                copy.splitRatio = ratio
                if copy.direction(for: frame) != along {
                    copy.splitOverride = along
                    copy.splitOverrideIsAutomatic = true
                }
                let (first, second) = LayoutFit.children(of: frame, direction: along, ratio: ratio, gap: gap)
                walk(left, copyLeft, first)
                walk(right, copyRight, second)
            }
            walk(tree.root, result.root, inner)
            return result
        }

        func checked(_ tree: BSPTree) -> BSPTree? {
            if LayoutFit.meetsEvidenceFloors(tree, in: rect, gap: gap, padding: padding,
                                             floor: { Floor(size: self.evidence($0), provenance: .observed) }) {
                return tree
            }
            let ids = tree.allWindows.map(\.windowID)
            hyprLog(.fault, .tiling, "layout fit: a tree judged to fit breaks an evidence floor, windows \(ids)")
            assertionFailure("layout fit: a tree judged to fit breaks an evidence floor")
            return nil
        }

        func biggestOverflow(_ tree: BSPTree) -> CGWindowID {
            var worst: (id: CGWindowID, by: CGFloat)?
            for (window, slot) in tree.layout(in: rect, gap: gap, padding: padding) {
                let floor = evidence(window)
                let by = max(floor.width - LayoutFit.slack - slot.width,
                             floor.height - LayoutFit.slack - slot.height)
                if by > 0, by > (worst?.by ?? 0) { worst = (window.windowID, by) }
            }
            return worst?.id ?? tree.allWindows.first?.windowID ?? 0
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}
