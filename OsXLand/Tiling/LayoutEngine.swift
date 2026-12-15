import Cocoa

struct LayoutEngine {
    let gapSize: CGFloat
    let outerPadding: CGFloat
    let minSlotDimension: CGFloat

    func splitRects(_ rect: CGRect, dir: SplitDirection) -> (CGRect, CGRect) {
        let halfGap = gapSize / 2
        switch dir {
        case .horizontal:
            let mid = rect.origin.x + rect.width * 0.5
            return (
                CGRect(x: rect.origin.x, y: rect.origin.y,
                       width: mid - rect.origin.x - halfGap, height: rect.height),
                CGRect(x: mid + halfGap, y: rect.origin.y,
                       width: rect.maxX - mid - halfGap, height: rect.height)
            )
        case .vertical:
            let mid = rect.origin.y + rect.height * 0.5
            return (
                CGRect(x: rect.origin.x, y: rect.origin.y,
                       width: rect.width, height: mid - rect.origin.y - halfGap),
                CGRect(x: rect.origin.x, y: mid + halfGap,
                       width: rect.width, height: rect.maxY - mid - halfGap)
            )
        }
    }

    struct PairFit: Equatable {
        let sumOk: Bool
        let aCross: Bool
        let bCross: Bool
        let aInd: Bool
        let bInd: Bool
        let direction: SplitDirection

        var fits: Bool { sumOk && aCross && bCross && aInd && bInd }

        var refusedAxis: String {
            let split = !sumOk || !aInd || !bInd
            let cross = !aCross || !bCross
            switch direction {
            case .horizontal: return FrameReadbackPoller.axis(width: split, height: cross)
            case .vertical: return FrameReadbackPoller.axis(width: cross, height: split)
            }
        }
    }

    func pairFits(_ aMin: CGSize, _ bMin: CGSize,
                  in parentRect: CGRect, dir: SplitDirection) -> Bool {
        pairFit(aMin, bMin, in: parentRect, dir: dir).fits
    }

    func pairFit(_ aMin: CGSize, _ bMin: CGSize,
                 in parentRect: CGRect, dir: SplitDirection) -> PairFit {
        let slack = TilingConfig.rectComparisonSlackPx
        let indCap = TilingConfig.maxRatio
        switch dir {
        case .horizontal:
            return PairFit(
                sumOk: aMin.width + bMin.width + gapSize <= parentRect.width + slack,
                aCross: aMin.height <= parentRect.height + slack,
                bCross: bMin.height <= parentRect.height + slack,
                aInd: aMin.width <= parentRect.width * indCap + slack,
                bInd: bMin.width <= parentRect.width * indCap + slack,
                direction: dir)
        case .vertical:
            return PairFit(
                sumOk: aMin.height + bMin.height + gapSize <= parentRect.height + slack,
                aCross: aMin.width <= parentRect.width + slack,
                bCross: bMin.width <= parentRect.width + slack,
                aInd: aMin.height <= parentRect.height * indCap + slack,
                bInd: bMin.height <= parentRect.height * indCap + slack,
                direction: dir)
        }
    }

    struct SlotRefusal: Equatable {
        let tenantID: CGWindowID?
        let slot: CGSize
        let direction: SplitDirection
        let depthExhausted: Bool
        let axis: String
        let incomingMinimum: CGSize
        let tenantMinimum: CGSize
    }

    func fittingLeaf(for window: HyprWindow?,
                     in tree: BSPTree,
                     maxDepth: Int,
                     rect: CGRect,
                     minimumSize: (HyprWindow?) -> CGSize,
                     noting: ((SlotRefusal) -> Void)? = nil) -> BSPNode? {
        fittingPlacement(for: window, in: tree, maxDepth: maxDepth, rect: rect,
                         minimumSize: minimumSize, noting: noting)?.leaf
    }

    private func fittingPlacement(for window: HyprWindow?,
                                  in tree: BSPTree,
                                  maxDepth: Int,
                                  rect: CGRect,
                                  minimumSize: (HyprWindow?) -> CGSize,
                                  skippingTenants: Set<CGWindowID> = [],
                                  preferringTenant preferred: CGWindowID? = nil,
                                  noting: ((SlotRefusal) -> Void)? = nil)
        -> (leaf: BSPNode, direction: SplitDirection)? {
        var leaves = tree.root.allLeavesRightToLeft()
        if let preferred, let index = leaves.firstIndex(where: { $0.window?.windowID == preferred }) {
            leaves.insert(leaves.remove(at: index), at: 0)
        }
        for pass in 0...1 {
            for leaf in leaves {
                if let tenant = leaf.window?.windowID, skippingTenants.contains(tenant) { continue }
                guard leaf.depth < maxDepth else {
                    if pass == 1, let noting {
                        let leafRect = tree.rectForNode(leaf, in: rect, gap: gapSize, padding: outerPadding) ?? .zero
                        noting(SlotRefusal(tenantID: leaf.window?.windowID,
                                           slot: leafRect.size,
                                           direction: leaf.direction(for: leafRect),
                                           depthExhausted: true,
                                           axis: "depth",
                                           incomingMinimum: minimumSize(window),
                                           tenantMinimum: minimumSize(leaf.window)))
                    }
                    continue
                }
                guard let leafRect = tree.rectForNode(leaf, in: rect, gap: gapSize, padding: outerPadding) else { continue }
                let existingMin = minimumSize(leaf.window)
                let incomingMin = minimumSize(window)
                let preferred = leaf.savedSplitRatio == nil
                    ? leaf.direction(for: leafRect)
                    : (leaf.savedSplitOverride ?? leaf.direction(for: leafRect))
                let alternate: SplitDirection = preferred == .horizontal ? .vertical : .horizontal
                let canChooseAxis = leaf.splitOverride == nil && leaf.savedSplitRatio == nil
                let directions = canChooseAxis ? [preferred, alternate] : [preferred]
                var preferredFit: PairFit?

                for dir in directions {
                    if pass == 0 {
                        let (a, b) = splitRects(leafRect, dir: dir)
                        let childMin = min(min(a.width, a.height), min(b.width, b.height))
                        if childMin < minSlotDimension { continue }
                    }

                    let fit = pairFit(existingMin, incomingMin, in: leafRect, dir: dir)
                    if dir == preferred { preferredFit = fit }
                    if fit.fits { return (leaf, dir) }
                }

                if pass == 1, let noting {
                    let fit = preferredFit ?? pairFit(existingMin, incomingMin,
                                                      in: leafRect, dir: preferred)
                    noting(SlotRefusal(tenantID: leaf.window?.windowID,
                                       slot: leafRect.size,
                                       direction: preferred,
                                       depthExhausted: false,
                                       axis: fit.refusedAxis,
                                       incomingMinimum: incomingMin,
                                       tenantMinimum: existingMin))
                }
            }
        }
        return nil
    }

    @discardableResult
    func smartInsertFitting(_ window: HyprWindow,
                            into tree: BSPTree,
                            maxDepth: Int,
                            rect: CGRect,
                            skippingTenants: Set<CGWindowID> = [],
                            preferringTenant: CGWindowID? = nil,
                            logging: Bool = true,
                            minimumSize: (HyprWindow?) -> CGSize) -> Bool {
        if tree.root.isEmpty {
            tree.root.window = window
            return true
        }

        guard let placement = fittingPlacement(for: window, in: tree, maxDepth: maxDepth,
                                               rect: rect, minimumSize: minimumSize,
                                               skippingTenants: skippingTenants,
                                               preferringTenant: preferringTenant) else {
            return false
        }

        let leaf = placement.leaf
        leaf.insert(window)
        if leaf.splitOverride == nil {
            leaf.splitOverride = placement.direction
            leaf.splitOverrideIsAutomatic = true
        }
        if logging, let leafRect = tree.rectForNode(leaf, in: rect, gap: gapSize, padding: outerPadding) {
            hyprLog(.debug, .lifecycle, "smart insert fit at depth \(leaf.depth) (\(Int(leafRect.width))x\(Int(leafRect.height)))")
        }
        return true
    }
}
