import CoreGraphics

enum RollbackPlan: Equatable {
    case refused(invalidOriginalID: CGWindowID)
    case restore(leavingInPlace: Set<CGWindowID>)

    static func make(originalFrames: [CGWindowID: CGRect], newcomerIDs: Set<CGWindowID>,
                     restorationFrame: CGRect, slack: CGFloat) -> RollbackPlan {
        let reach = restorationFrame.insetBy(dx: -slack, dy: -slack)
        let leftInPlace = newcomerIDs.filter { id in
            originalFrames[id].map { !reach.contains($0) } ?? false
        }
        if let invalidOriginalID = originalFrames.keys.sorted().first(where: { windowID in
            !leftInPlace.contains(windowID)
                && (originalFrames[windowID].map { !reach.contains($0) } ?? true)
        }) {
            return .refused(invalidOriginalID: invalidOriginalID)
        }
        return .restore(leavingInPlace: leftInPlace)
    }

    static func parkedIncumbents(originalFrames: [CGWindowID: CGRect], newcomerIDs: Set<CGWindowID>,
                                 restorationFrame: CGRect, slack: CGFloat) -> [CGWindowID] {
        let reach = restorationFrame.insetBy(dx: -slack, dy: -slack)
        return originalFrames.filter { !newcomerIDs.contains($0.key) && !reach.contains($0.value) }
            .keys.sorted()
    }
}
