import Cocoa

struct TiledDragSnapshot {
    let draggedID: CGWindowID
    let sourceTree: BSPTree
    let originalTree: BSPTree
    let context: TiledDragContext
    let originalFrames: [CGWindowID: CGRect]
    let generation: UInt64
    var pressPoint: CGPoint? = nil

    static let resizeBorderBand: CGFloat = 8
    static let resizeTopBorderBand: CGFloat = 4
    static let resizeOutsideBand: CGFloat = 5
    static let heldEdgeTolerance: CGFloat = 3
    static let resizeMinimumChange: CGFloat = 4

    static func outsideBand(gap: CGFloat) -> CGFloat {
        max(0, min(resizeOutsideBand, gap / 2))
    }

    var pressedEdges: Set<BSPTargetEdge>? {
        guard let pressPoint else { return nil }
        let band = Self.outsideBand(gap: context.gap)
        guard let frame = originalFrames[draggedID],
              pressPoint.x >= frame.minX - band, pressPoint.x <= frame.maxX + band,
              pressPoint.y >= frame.minY - band, pressPoint.y <= frame.maxY + band else { return [] }
        var edges = Set<BSPTargetEdge>()
        if pressPoint.x - frame.minX < Self.resizeBorderBand { edges.insert(.left) }
        if frame.maxX - pressPoint.x < Self.resizeBorderBand { edges.insert(.right) }
        if pressPoint.y - frame.minY < Self.resizeTopBorderBand { edges.insert(.top) }
        if frame.maxY - pressPoint.y < Self.resizeBorderBand { edges.insert(.bottom) }
        return edges
    }

    func oppositeEdgeDrift(to frame: CGRect) -> [(edge: BSPTargetEdge, drift: CGFloat)] {
        guard let original = originalFrames[draggedID], let edges = pressedEdges else { return [] }
        return BSPTargetEdge.allCases.filter(edges.contains).map { edge in
            switch edge {
            case .left: return (edge, abs(frame.maxX - original.maxX))
            case .right: return (edge, abs(frame.minX - original.minX))
            case .top: return (edge, abs(frame.maxY - original.maxY))
            case .bottom: return (edge, abs(frame.minY - original.minY))
            }
        }
    }

    func gesture(to frame: CGRect) -> TiledDragGesture {
        guard let original = originalFrames[draggedID] else { return .move }
        let tolerance = FrameSizingConfiguration()
        let widthChange = abs(frame.width - original.width)
        let heightChange = abs(frame.height - original.height)
        if abs(frame.minX - original.minX) <= tolerance.positionTolerance,
           abs(frame.minY - original.minY) <= tolerance.positionTolerance,
           widthChange <= tolerance.sizeTolerance, heightChange <= tolerance.sizeTolerance {
            return .unmoved
        }
        guard let edges = pressedEdges else {
            return widthChange > 20 || heightChange > 20 ? .resize : .move
        }
        guard !edges.isEmpty,
              oppositeEdgeDrift(to: frame).allSatisfy({ $0.drift <= Self.heldEdgeTolerance })
        else { return .move }
        let widthGrabbed = edges.contains(.left) || edges.contains(.right)
        let heightGrabbed = edges.contains(.top) || edges.contains(.bottom)
        let grabbedAxisChanged = (widthGrabbed && widthChange > Self.resizeMinimumChange)
            || (heightGrabbed && heightChange > Self.resizeMinimumChange)
        return grabbedAxisChanged ? .resize : .move
    }
}
