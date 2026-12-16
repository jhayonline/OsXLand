import Cocoa

struct FrameReadbackPoller {
    struct Conflict {
        let window: HyprWindow
        let allocated: CGRect
        let actual: CGSize
    }

    struct Observation {
        let window: HyprWindow
        let target: CGSize
        let actual: CGSize
        let widthConflict: Bool
        let heightConflict: Bool
        var positionFirst = false
        var preWriteSize: CGSize?
    }

    struct FixedSizeObservation {
        let window: HyprWindow
        let axis: FixedSize.Axis
        let length: CGFloat
        let target: CGSize
        var proven = true
    }

    enum LearningRefusal: String {
        case restorationPhase
        case notRejected
        case ioFailure
        case writesIncomplete
        case readbackIncomplete
        case originMismatch
    }

    struct Result {
        let verdict: FrameSizingAttempt.Verdict
        let actualFrames: [CGWindowID: CGRect]
        let conflicts: [Conflict]
        let observations: [Observation]
        let accepted: [(HyprWindow, CGSize)]
        var progress = FrameSizingAttempt.Progress()
        var fixedSizes: [FixedSizeObservation] = []
        var overlaps: [FrameSizingOverlap] = []
    }

    private let configuration: FrameSizingConfiguration
    private let generation: () -> UInt64
    private let ioFactory: ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO

    init(configuration: FrameSizingConfiguration = FrameSizingConfiguration(),
         generation: @escaping () -> UInt64 = { 0 },
         ioFactory: @escaping ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO = FrameSizingIO.accessibility) {
        self.configuration = configuration
        self.generation = generation
        self.ioFactory = ioFactory
    }

    func withScaleChangeBudget() -> FrameReadbackPoller {
        FrameReadbackPoller(configuration: configuration.withScaleChangeBudget,
                            generation: generation, ioFactory: ioFactory)
    }

    var deadline: TimeInterval { configuration.deadline }

    var now: TimeInterval { ioFactory([:], generation).now() }

    func pause(_ interval: TimeInterval) { ioFactory([:], generation).sleep(interval) }

    func withRemainingBudget(_ remaining: TimeInterval) -> FrameReadbackPoller {
        var capped = configuration
        capped.deadlineCap = remaining
        capped.deadline = min(configuration.deadline, remaining)
        return FrameReadbackPoller(configuration: capped, generation: generation, ioFactory: ioFactory)
    }

    func applyLayout(_ layouts: [(HyprWindow, CGRect)], usableFrame: CGRect,
                     gap: CGFloat, generation requestedGeneration: UInt64,
                     originalFrames: [CGWindowID: CGRect]? = nil) -> Result {
        applyLayout(layouts, usableFrame: usableFrame, gap: gap,
                    generation: requestedGeneration, configuration: configuration,
                    phase: .candidate, originalFrames: originalFrames)
    }

    func applyWorkspaceReveal(_ layouts: [(HyprWindow, CGRect)],
                              positionFirstWindowIDs: Set<CGWindowID>,
                              firstReadWindowIDs: Set<CGWindowID> = [],
                              stagingOrigins: [CGWindowID: CGPoint] = [:],
                              crossingSizes: [CGWindowID: CGSize] = [:],
                              inPlaceStagingOrigins: [CGWindowID: CGPoint] = [:],
                              usableFrame: CGRect, gap: CGFloat,
                              generation requestedGeneration: UInt64,
                              originalFrames: [CGWindowID: CGRect]? = nil) -> Result {
        var revealConfiguration = configuration
        revealConfiguration.positionSettleWindowIDs = positionFirstWindowIDs
        revealConfiguration.positionSettleFirstReadWindowIDs = firstReadWindowIDs
        revealConfiguration.stagingOrigins = stagingOrigins
        revealConfiguration.crossingSizes = crossingSizes
        revealConfiguration.inPlaceStagingOrigins = inPlaceStagingOrigins
        return applyLayout(layouts, usableFrame: usableFrame, gap: gap,
                           generation: requestedGeneration, configuration: revealConfiguration,
                           phase: .candidate, originalFrames: originalFrames)
    }

    func applyRestoration(_ layouts: [(HyprWindow, CGRect)], usableFrame: CGRect,
                          gap: CGFloat, generation requestedGeneration: UInt64,
                          positionFirstWindowIDs: Set<CGWindowID> = [],
                          stagingOrigins: [CGWindowID: CGPoint] = [:],
                          crossingSizes: [CGWindowID: CGSize] = [:],
                          inPlaceStagingOrigins: [CGWindowID: CGPoint] = [:]) -> Result {
        var strictConfiguration = configuration.restorationStrict
        strictConfiguration.positionSettleWindowIDs = positionFirstWindowIDs
        strictConfiguration.stagingOrigins = stagingOrigins
        strictConfiguration.crossingSizes = crossingSizes
        strictConfiguration.inPlaceStagingOrigins = inPlaceStagingOrigins
        let recovery = strictConfiguration.withTimeoutRecoveryBudget
        strictConfiguration.deadline = max(strictConfiguration.deadline, recovery.deadline)
        strictConfiguration.perCallTimeout = recovery.perCallTimeout
        strictConfiguration.maximumAttempts = max(
            strictConfiguration.maximumAttempts,
            Int((strictConfiguration.deadline / strictConfiguration.pollInterval).rounded(.up)))
        return applyLayout(layouts, usableFrame: usableFrame, gap: gap,
                           generation: requestedGeneration, configuration: strictConfiguration,
                           phase: .restoration)
    }

    static let windowsInBaseBudget = 3
    static let slowReadCost: TimeInterval = 0.025
    static let perWindowBudget: TimeInterval = 2 * 2 * slowReadCost

    static func scaled(_ configuration: FrameSizingConfiguration, for count: Int,
                       positionFirst: Int = 0) -> FrameSizingConfiguration {
        let extra = Double(max(0, count - windowsInBaseBudget)) * perWindowBudget
            + Double(max(0, positionFirst)) * configuration.positionSettleBudget
        guard extra > 0 else { return configuration }
        var scaled = configuration
        scaled.deadline = configuration.capped(configuration.deadline + extra)
        scaled.positionSettleBudgetOverride = configuration.positionSettleBudget
        scaled.maximumAttempts = max(configuration.maximumAttempts,
                                     Int((scaled.deadline / configuration.pollInterval).rounded(.up)))
        return scaled
    }

    private func applyLayout(_ layouts: [(HyprWindow, CGRect)], usableFrame: CGRect,
                             gap: CGFloat, generation requestedGeneration: UInt64,
                             configuration baseConfiguration: FrameSizingConfiguration,
                             phase: FrameSizingPhase,
                             originalFrames: [CGWindowID: CGRect]? = nil) -> Result {
        let ids = layouts.map { $0.0.windowID }
        let positionFirst = ids.filter { baseConfiguration.positionSettleWindowIDs.contains($0) }.count
            + ids.filter {
                baseConfiguration.positionSettleWindowIDs.contains($0)
                    && baseConfiguration.stagingOrigins[$0] != nil
            }.count
        var configuration = Self.scaled(baseConfiguration, for: layouts.count,
                                        positionFirst: positionFirst)
        if phase != .restoration {
            for window in layouts.map(\.0) where window.keepsAspectRatio {
                configuration.aspectFitWindowIDs.insert(window.windowID)
                configuration.aspectFitTakes[window.windowID] = window.aspectFitTake
            }
        }
        let unstarted = FrameSizingAttempt.Progress(phase: phase, generation: requestedGeneration,
                                                    targetIDs: ids)
        guard generation() == requestedGeneration else {
            return Result(verdict: .unknown(.superseded), actualFrames: [:],
                          conflicts: [], observations: [], accepted: [], progress: unstarted)
        }
        guard !layouts.isEmpty else {
            return Result(verdict: .accepted, actualFrames: [:], conflicts: [],
                          observations: [], accepted: [], progress: unstarted)
        }
        if let duplicate = ids.first(where: { id in ids.filter { $0 == id }.count > 1 }) {
            return Result(verdict: .rejected(.duplicateWindowID(duplicate)),
                          actualFrames: [:], conflicts: [],
                          observations: [], accepted: [], progress: unstarted)
        }
        let windows = Dictionary(uniqueKeysWithValues: layouts.map { ($0.0.windowID, $0.0) })
        let attempt = FrameSizingAttempt(
            io: ioFactory(windows, generation),
            configuration: configuration
        )
        let targets = layouts.map { FrameSizingAttempt.Target(windowID: $0.0.windowID, frame: $0.1) }
        if let originalFrames,
           let inPlace = attempt.alreadyApplied(targets: targets, originalFrames: originalFrames,
                                                usableFrame: usableFrame, gap: gap,
                                                generation: requestedGeneration),
           Self.standsStill(attempt.captureFrames(windowIDs: ids, generation: requestedGeneration),
                            as: originalFrames) {
            hyprLog(.debug, .tiling, "frame attempt: phase=\(phase.rawValue) gen=\(requestedGeneration) "
                    + "wids=\(ids) verdict=accepted in place — every window is already on its"
                    + " target in two reads, nothing written")
            return classify(inPlace, layouts: layouts, configuration: configuration)
        }
        if generation() == requestedGeneration {
            for (window, _) in layouts { window.cachedFrame = nil }
        }
        let raw = attempt.apply(
            targets: targets,
            usableFrame: usableFrame, gap: gap, generation: requestedGeneration,
            phase: phase
        )
        return classify(raw, layouts: layouts, configuration: configuration,
                        originalFrames: originalFrames ?? [:])
    }

    static func standsStill(_ again: FrameSizingAttempt.Result, as first: [CGWindowID: CGRect]) -> Bool {
        guard case .accepted = again.verdict else { return false }
        return first.allSatisfy { again.actualFrames[$0.key] == $0.value }
    }

    static let captureDeadlineCap: TimeInterval = PassBudget.total

    static func captureConfiguration(_ configuration: FrameSizingConfiguration,
                                     for count: Int) -> FrameSizingConfiguration {
        var bounded = configuration
        let cap = max(configuration.deadline, captureDeadlineCap)
        bounded.deadlineCap = configuration.deadlineCap.map { min($0, cap) } ?? cap
        return scaled(bounded, for: count)
    }

    func captureFrames(_ windows: [HyprWindow], generation requestedGeneration: UInt64) -> FrameSizingAttempt.Result {
        var seen = Set<CGWindowID>()
        for window in windows where !seen.insert(window.windowID).inserted {
            return FrameSizingAttempt.Result(verdict: .unknown(.duplicateWindowID(window.windowID)),
                                             actualFrames: [:])
        }
        let windowMap = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })
        return FrameSizingAttempt(io: ioFactory(windowMap, generation),
                                  configuration: Self.captureConfiguration(configuration, for: windows.count))
            .captureFrames(windowIDs: windows.map(\.windowID), generation: requestedGeneration)
    }

    @discardableResult
    func applyFinal(_ layouts: [(HyprWindow, CGRect)], usableFrame: CGRect,
                    gap: CGFloat, generation requestedGeneration: UInt64) -> Result {
        applyLayout(layouts, usableFrame: usableFrame, gap: gap,
                    generation: requestedGeneration, configuration: configuration,
                    phase: .adjusted)
    }

    private func classify(_ raw: FrameSizingAttempt.Result,
                          layouts: [(HyprWindow, CGRect)],
                          configuration: FrameSizingConfiguration,
                          originalFrames: [CGWindowID: CGRect] = [:]) -> Result {
        var conflicts: [Conflict] = []
        var observations: [Observation] = []
        var accepted: [(HyprWindow, CGSize)] = []
        var fixedSizes: [FixedSizeObservation] = []
        let phase = raw.progress.phase
        for (window, target) in layouts {
            guard let actual = raw.actualFrames[window.windowID] else { continue }
            if case .unknown = raw.verdict { continue }
            window.cachedFrame = actual
            if phase == .restoration { continue }
            let learnWidth = actual.width > target.width + self.configuration.sizeOvershootTolerance
            let learnHeight = actual.height > target.height + self.configuration.sizeOvershootTolerance
            var aggregateRejection = false
            if case let .rejected(failure) = raw.verdict {
                switch failure {
                case .overlap, .gapViolation, .outsideUsableFrame: aggregateRejection = true
                default: break
                }
            }
            let adjustThreshold = aggregateRejection
                ? configuration.aggregateSafetySlack : self.configuration.sizeOvershootTolerance
            let widthConflict = actual.width > target.width + adjustThreshold
            let heightConflict = actual.height > target.height + adjustThreshold
            if widthConflict || heightConflict, case .rejected = raw.verdict {
                let refusal = Self.learningRefusal(windowID: window.windowID,
                                                   target: target, actual: actual,
                                                   verdict: raw.verdict, progress: raw.progress,
                                                   positionTolerance: configuration.positionTolerance)
                if refusal == nil {
                    conflicts.append(Conflict(window: window, allocated: target, actual: actual.size))
                    if learnWidth || learnHeight {
                        observations.append(Observation(window: window, target: target.size,
                                                        actual: actual.size,
                                                        widthConflict: learnWidth,
                                                        heightConflict: learnHeight,
                                                        positionFirst: configuration
                                                            .positionSettleWindowIDs
                                                            .contains(window.windowID),
                                                        preWriteSize: originalFrames[window.windowID]?.size))
                    }
                }
                hyprLog(.debug, .tiling, "min evidence: wid=\(window.windowID) "
                        + "phase=\(phase.rawValue) "
                        + "target=\(Self.size(target.size)) actual=\(Self.size(actual.size)) "
                        + "axis=\(Self.axis(width: widthConflict, height: heightConflict)) "
                        + "written=\(raw.progress.possiblyWritten.contains(window.windowID)) "
                        + "complete=\(raw.progress.writesCompleted.contains(window.windowID)) "
                        + "stable=\(raw.progress.readbackStable) "
                        + "learn=\(refusal == nil) refused=\(refusal?.rawValue ?? "none") "
                        + "source=readback")
            } else if raw.verdict == .accepted {
                accepted.append((window, actual.size))
                if window.keepsAspectRatio {
                    window.aspectFitTake = actual == target ? nil : AspectFitTake(target: target, actual: actual)
                }
            }
            if case .rejected = raw.verdict, let original = originalFrames[window.windowID],
               !configuration.positionSettleWindowIDs.contains(window.windowID),
               Self.learningRefusal(windowID: window.windowID, target: target, actual: actual,
                                    verdict: raw.verdict, progress: raw.progress,
                                    positionTolerance: configuration.positionTolerance) == nil {
                let tolerance = self.configuration.sizeUndershootTolerance
                let proven = Self.fixedAxis(original: original.size, target: target.size,
                                            actual: actual.size, tolerance: tolerance)
                let axis = proven ?? Self.unprovenFixedAxis(original: original, target: target,
                                                            actual: actual, tolerance: tolerance)
                if let axis {
                    fixedSizes.append(FixedSizeObservation(
                        window: window, axis: axis,
                        length: axis == .width ? actual.width : actual.height, target: target.size,
                        proven: proven != nil))
                }
            }
        }
        return Result(verdict: raw.verdict, actualFrames: raw.actualFrames,
                      conflicts: conflicts, observations: observations,
                      accepted: accepted, progress: raw.progress, fixedSizes: fixedSizes,
                      overlaps: raw.overlaps)
    }

    static func unprovenFixedAxis(original: CGRect, target: CGRect, actual: CGRect,
                                  tolerance: CGFloat) -> FixedSize.Axis? {
        guard hypot(actual.minX - original.minX, actual.minY - original.minY) > tolerance else { return nil }
        func kept(_ original: CGFloat, _ target: CGFloat, _ actual: CGFloat) -> Bool {
            actual < target - tolerance && abs(actual - original) <= 1
        }
        if kept(original.width, target.width, actual.width),
           abs(actual.height - target.height) <= tolerance { return .width }
        if kept(original.height, target.height, actual.height),
           abs(actual.width - target.width) <= tolerance { return .height }
        return nil
    }

    static func keptPreWriteAxes(before: CGSize?, actual: CGSize, widthConflict: Bool,
                                 heightConflict: Bool) -> (width: Bool, height: Bool) {
        guard let before else { return (false, false) }
        return (widthConflict && abs(actual.width - before.width) <= 1,
                heightConflict && abs(actual.height - before.height) <= 1)
    }

    static func fixedAxis(original: CGSize, target: CGSize, actual: CGSize,
                          tolerance: CGFloat) -> FixedSize.Axis? {
        func kept(_ original: CGFloat, _ target: CGFloat, _ actual: CGFloat) -> Bool {
            actual < target - tolerance && abs(actual - original) <= 1
        }
        func took(_ original: CGFloat, _ target: CGFloat, _ actual: CGFloat) -> Bool {
            abs(original - target) > tolerance && abs(actual - target) <= tolerance
        }
        if kept(original.width, target.width, actual.width),
           took(original.height, target.height, actual.height) { return .width }
        if kept(original.height, target.height, actual.height),
           took(original.width, target.width, actual.width) { return .height }
        return nil
    }

    static func learningRefusal(windowID: CGWindowID, target: CGRect, actual: CGRect,
                                verdict: FrameSizingAttempt.Verdict,
                                progress: FrameSizingAttempt.Progress,
                                positionTolerance: CGFloat) -> LearningRefusal? {
        if progress.phase == .restoration { return .restorationPhase }
        guard case let .rejected(failure) = verdict else { return .notRejected }
        switch failure {
        case .noFittingSlot, .writeFailed, .readFailed, .cleanupFailed, .windowUnavailable,
             .duplicateWindowID, .invalidFrame, .superseded, .deadlineExceeded,
             .attemptsExhausted:
            return .ioFailure
        case .geometryMismatch, .outsideUsableFrame, .overlap, .gapViolation:
            break
        }
        guard progress.writesCompleted.contains(windowID) else { return .writesIncomplete }
        guard progress.readbackComplete, progress.readbackStable else { return .readbackIncomplete }
        guard abs(actual.minX - target.minX) <= positionTolerance,
              abs(actual.minY - target.minY) <= positionTolerance else { return .originMismatch }
        return nil
    }

    static func axis(width: Bool, height: Bool) -> String {
        switch (width, height) {
        case (true, true): return "width+height"
        case (true, false): return "width"
        case (false, true): return "height"
        case (false, false): return "none"
        }
    }

    private static func size(_ size: CGSize) -> String {
        String(format: "%gx%g", Double(size.width), Double(size.height))
    }
}
