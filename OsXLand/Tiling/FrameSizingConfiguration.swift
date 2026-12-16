import Cocoa

struct AspectFitTake: Equatable {
    let target: CGRect
    let actual: CGRect
}

struct FrameSizingConfiguration {
    var restorationStrict: FrameSizingConfiguration {
        var strict = self
        strict.sizeOvershootTolerance = sizeTolerance
        strict.sizeUndershootTolerance = sizeTolerance
        strict.aggregateSafetySlack = sizeTolerance
        strict.correspondenceOnly = true
        strict.aspectFitWindowIDs = []
        strict.aspectFitTakes = [:]
        return strict
    }

    var deadline: TimeInterval = 0.36
    var pollInterval: TimeInterval = 0.03
    var maximumAttempts: Int = 12
    var positionTolerance: CGFloat = 1
    var sizeTolerance: CGFloat = 1
    var sizeOvershootTolerance: CGFloat = TilingConfig.frameToleranceXPx
    var sizeUndershootTolerance: CGFloat = TilingConfig.frameToleranceXPx
    var aggregateSafetySlack: CGFloat = 1
    var stableTolerance: CGFloat = 0.01
    var requiredStableSamples: Int = 2
    var minimumMismatchSettle: TimeInterval = 0.24
    var serverMismatchSettle: TimeInterval = 0.36
    var perCallTimeout: TimeInterval = 0.1
    var positionSettleWindowIDs: Set<CGWindowID> = []
    var positionSettleFirstReadWindowIDs: Set<CGWindowID> = []
    var stagingOrigins: [CGWindowID: CGPoint] = [:]
    var crossingSizes: [CGWindowID: CGSize] = [:]
    var inPlaceStagingOrigins: [CGWindowID: CGPoint] = [:]
    var correspondenceOnly = false
    var aspectFitWindowIDs: Set<CGWindowID> = []
    var aspectFitTakes: [CGWindowID: AspectFitTake] = [:]
    var scaleChangeDeadline: TimeInterval = 1.0

    var positionSettleBudget: TimeInterval { positionSettleBudgetOverride ?? deadline / 3 }
    var positionSettleBudgetOverride: TimeInterval?
    var deadlineCap: TimeInterval?

    func capped(_ deadline: TimeInterval) -> TimeInterval {
        deadlineCap.map { min(deadline, $0) } ?? deadline
    }

    var withScaleChangeBudget: FrameSizingConfiguration {
        var extended = self
        extended.deadline = capped(max(deadline, scaleChangeDeadline))
        extended.maximumAttempts = max(maximumAttempts,
                                       Int((extended.deadline / pollInterval).rounded(.up)))
        return extended
    }

    var withTimeoutRecoveryBudget: FrameSizingConfiguration {
        var relaxed = self
        relaxed.deadline = capped(max(deadline, 0.75))
        relaxed.perCallTimeout = max(perCallTimeout, 0.25)
        return relaxed
    }

    static let timeoutRetryPause: TimeInterval = 0.15
}
