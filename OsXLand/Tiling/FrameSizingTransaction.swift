import Cocoa

struct FrameSizingOverlap: Equatable {
    let first: CGWindowID
    let second: CGWindowID
}

enum FrameSizingPhase: String, Equatable {
    case capture, candidate, adjusted, restoration
}

struct FrameSizingAttempt {
    struct Target: Equatable {
        let windowID: CGWindowID
        let frame: CGRect
    }

    enum Verdict: Equatable {
        case accepted
        case rejected(FrameSizingFailure)
        case unknown(FrameSizingFailure)

        var failure: FrameSizingFailure? {
            switch self {
            case .accepted: nil
            case .rejected(let reason), .unknown(let reason): reason
            }
        }
    }

    struct Progress: Equatable {
        var phase: FrameSizingPhase = .candidate
        var generation: UInt64 = 0
        var targetIDs: [CGWindowID] = []
        var possiblyWritten: Set<CGWindowID> = []
        var writesCompleted: Set<CGWindowID> = []
        var serverJudged: Set<CGWindowID> = []
        var refusedSizes: Set<CGWindowID> = []
        var refusedPositions: Set<CGWindowID> = []
        var refusedSetters: Set<CGWindowID> { refusedSizes.union(refusedPositions) }
        var timeoutShapedCannotComplete = false
        var readbackComplete = false
        var readbackStable = false
        var verifiedInPlace = false
    }

    struct Timings {
        var write: TimeInterval = 0
        var read: TimeInterval = 0
        var settle: TimeInterval = 0
        var steps: [String] = []
        var stepFrames: [CGWindowID: String] = [:]
        var samples = 0
        var slowestRead: TimeInterval = 0
    }

    struct Result: Equatable {
        let verdict: Verdict
        let actualFrames: [CGWindowID: CGRect]
        var progress = Progress()
        var overlaps: [FrameSizingOverlap] = []
    }

    let io: FrameSizingIO
    var configuration = FrameSizingConfiguration()

    func alreadyApplied(targets: [Target], originalFrames: [CGWindowID: CGRect],
                        usableFrame: CGRect, gap: CGFloat, generation: UInt64) -> Result? {
        guard !targets.isEmpty, io.currentGeneration() == generation else { return nil }
        var actual: [CGWindowID: CGRect] = [:]
        for target in targets {
            guard actual[target.windowID] == nil, valid(target.frame),
                  let original = originalFrames[target.windowID], valid(original),
                  standsOn(original, target.frame) || standsOnItsTake(original, target)
            else { return nil }
            actual[target.windowID] = original
        }
        let validated = validateFrames(targets: targets, actualFrames: actual,
                                       usableFrame: usableFrame, gap: gap)
        guard case .accepted = validated.verdict else { return nil }
        var progress = Progress(phase: .candidate, generation: generation,
                                targetIDs: targets.map(\.windowID))
        progress.readbackComplete = true
        progress.readbackStable = true
        progress.verifiedInPlace = true
        return Result(verdict: .accepted, actualFrames: actual, progress: progress,
                      overlaps: validated.overlaps)
    }

    func captureFrames(windowIDs: [CGWindowID], generation: UInt64) -> Result {
        let started = io.now()
        var frames: [CGWindowID: CGRect] = [:]
        var progress = Progress(phase: .capture, generation: generation,
                                targetIDs: windowIDs.sorted())
        func out(_ verdict: Verdict) -> Result {
            var stamped = progress
            stamped.readbackComplete = windowIDs.allSatisfy { frames[$0] != nil }
            return Result(verdict: verdict, actualFrames: frames, progress: stamped)
        }
        func interruption() -> FrameSizingFailure? {
            if io.currentGeneration() != generation { return .superseded }
            if io.now() - started >= configuration.deadline { return .deadlineExceeded }
            return nil
        }
        guard io.currentGeneration() == generation else { return out(.unknown(.superseded)) }
        var seen = Set<CGWindowID>()
        for windowID in windowIDs where !seen.insert(windowID).inserted {
            return out(.unknown(.duplicateWindowID(windowID)))
        }
        var misses: [CGWindowID: Int] = [:]
        for windowID in windowIDs.sorted() {
            if let failure = interruption() { return out(.unknown(failure)) }
            let source = source(for: windowID)
            if source == .windowServer { progress.serverJudged.insert(windowID) }
            var sample = sampleFrame(windowID, from: source, progress: &progress,
                                     misses: &misses, checkpoint: interruption)
            if case .missed = sample {
                sample = sampleFrame(windowID, from: source, progress: &progress,
                                     misses: &misses, checkpoint: interruption)
            }
            switch sample {
            case let .value(frame): frames[windowID] = frame
            case .missed: return out(.unknown(.windowUnavailable(windowID)))
            case let .failed(failure): return out(.unknown(failure))
            }
        }
        return out(.accepted)
    }

    func apply(targets: [Target], usableFrame: CGRect, gap: CGFloat,
               generation: UInt64, phase: FrameSizingPhase = .candidate) -> Result {
        let started = io.now()
        let (result, timings) = perform(targets: targets, usableFrame: usableFrame, gap: gap,
                                        generation: generation, phase: phase)
        let elapsed = io.now() - started
        let progress = result.progress
        hyprLog(.debug, .tiling, "frame attempt: phase=\(phase.rawValue) gen=\(generation) "
                + "wids=\(targets.map(\.windowID)) "
                + "verdict=\(traced(result.verdict)) "
                + "written=\(Self.ids(progress.possiblyWritten)) "
                + "complete=\(Self.ids(progress.writesCompleted)) "
                + "readback=\(progress.readbackComplete ? "complete" : "partial")/"
                + "\(progress.readbackStable ? "stable" : "unstable") "
                + "write=\(Self.ms(timings.write)) read=\(Self.ms(timings.read)) "
                + "settle=\(Self.ms(timings.settle)) elapsed=\(Self.ms(elapsed)) "
                + "headroom=\(Self.ms(configuration.deadline - elapsed))")
        switch result.verdict {
        case let .rejected(failure) where failure.isTimeout,
             let .unknown(failure) where failure.isTimeout:
            hyprLog(.notice, .tiling, "frame attempt timed out: phase=\(phase.rawValue) "
                    + "gen=\(generation) wids=\(targets.map(\.windowID)) reason=\(failure) "
                    + "written=\(Self.ids(progress.possiblyWritten)) "
                    + "complete=\(Self.ids(progress.writesCompleted)) "
                    + "read=\(result.actualFrames.keys.sorted()) "
                    + "write=\(Self.ms(timings.write)) readLoop=\(Self.ms(timings.read)) "
                    + "settle=\(Self.ms(timings.settle)) elapsed=\(Self.ms(elapsed)) "
                    + "deadline=\(Self.ms(configuration.deadline)) samples=\(timings.samples) "
                    + "slowestRead=\(Self.ms(timings.slowestRead)) "
                    + "steps=[\(timings.steps.joined(separator: " "))]")
        case let .rejected(failure), let .unknown(failure):
            for id in failure.namedWindowIDs.sorted() {
                guard let frames = timings.stepFrames[id] else { continue }
                let target = targets.first { $0.windowID == id }.map { traced($0.frame) } ?? "none"
                let read = result.actualFrames[id].map { traced($0) } ?? "unread"
                hyprLog(.notice, .tiling, "frame write trace: wid=\(id) phase=\(phase.rawValue) "
                        + "gen=\(generation) reason=\(failure.trace) target=\(target) "
                        + "frames=[\(frames)] read=\(read) "
                        + "positionFirst=\(configuration.positionSettleWindowIDs.contains(id))")
            }
        default:
            break
        }
        return result
    }

    private func perform(targets: [Target], usableFrame: CGRect, gap: CGFloat,
                         generation: UInt64,
                         phase: FrameSizingPhase) -> (Result, Timings) {
        var progress = Progress(phase: phase, generation: generation,
                                targetIDs: targets.map(\.windowID))
        var stableCounts: [CGWindowID: Int] = [:]
        var timings = Timings()

        func out(_ result: Result) -> (Result, Timings) {
            var stamped = progress
            stamped.readbackComplete = targets.allSatisfy { result.actualFrames[$0.windowID] != nil }
            stamped.readbackStable = targets.allSatisfy {
                stableCounts[$0.windowID, default: 0] >= configuration.requiredStableSamples
            }
            return (Result(verdict: result.verdict, actualFrames: result.actualFrames,
                           progress: stamped, overlaps: result.overlaps), timings)
        }

        guard io.currentGeneration() == generation else {
            return out(Result(verdict: .unknown(.superseded), actualFrames: [:]))
        }
        guard !targets.isEmpty else {
            return out(Result(verdict: .accepted, actualFrames: [:]))
        }
        var seen = Set<CGWindowID>()
        for target in targets {
            guard seen.insert(target.windowID).inserted else {
                return out(Result(verdict: .rejected(.duplicateWindowID(target.windowID)), actualFrames: [:]))
            }
            let frame = target.frame
            guard frame.origin.x.isFinite, frame.origin.y.isFinite,
                  frame.size.width.isFinite, frame.size.height.isFinite,
                  frame.size.width > 0, frame.size.height > 0 else {
                return out(Result(verdict: .rejected(.invalidFrame(target.windowID)), actualFrames: [:]))
            }
        }
        if io.serverFrame != nil {
            progress.serverJudged = Set(targets.map(\.windowID).filter { io.suspects.contains(key($0)) })
            if !progress.serverJudged.isEmpty {
                hyprLog(.debug, .tiling, "frame attempt: phase=\(phase.rawValue) starts with"
                        + " \(Self.ids(progress.serverJudged)) left to the window server")
            }
        }
        let started = io.now()
        var actualFrames: [CGWindowID: CGRect] = [:]
        var settleStarts: [CGWindowID: TimeInterval] = [:]
        var settleDeadline = configuration.deadline
        var awaitingSettle = false

        func interruption() -> FrameSizingFailure? {
            if io.currentGeneration() != generation { return .superseded }
            let deadline = awaitingSettle ? settleDeadline : configuration.deadline
            if io.now() - started >= deadline { return .deadlineExceeded }
            return nil
        }

        for target in targets {
            let result = write(target, actualFrames: actualFrames, progress: &progress,
                               timings: &timings, settleStarts: &settleStarts,
                               checkpoint: interruption)
            timings.write = io.now() - started
            if let result { return out(result) }
        }
        timings.write = io.now() - started
        if let latest = settleStarts.map({ id, setter in
            setter - started + mismatchSettle(for: id, progress) + 2 * configuration.pollInterval
        }).max() {
            settleDeadline = configuration.capped(max(configuration.deadline, latest))
        }
        let sampleLimit = progress.serverJudged.isEmpty
            ? configuration.maximumAttempts
            : max(configuration.maximumAttempts,
                  Int((settleDeadline / configuration.pollInterval).rounded(.up)) + 1)
        let readStarted = io.now()

        var stableAnchors: [CGWindowID: CGRect] = [:]
        var serverMisses: [CGWindowID: Int] = [:]
        for attemptIndex in 0..<sampleLimit {
            timings.samples = attemptIndex + 1
            for target in targets {
                let readCallStarted = io.now()
                let failed = read(target, actualFrames: &actualFrames, progress: &progress,
                                  serverMisses: &serverMisses, checkpoint: interruption)
                timings.slowestRead = max(timings.slowestRead, io.now() - readCallStarted)
                if let result = failed {
                    timings.read = io.now() - readStarted
                    return out(result)
                }
                if serverMisses[target.windowID, default: 0] > 0 {
                    stableAnchors[target.windowID] = nil
                    stableCounts[target.windowID] = 0
                    continue
                }
                guard let frame = actualFrames[target.windowID] else {
                    timings.read = io.now() - readStarted
                    return out(Result(verdict: .unknown(.windowUnavailable(target.windowID)),
                                      actualFrames: actualFrames))
                }
                if frame != target.frame {
                    hyprLog(.debug, .tiling, "frame readback: wid=\(target.windowID) "
                            + "phase=\(phase.rawValue) "
                            + "sample=\(attemptIndex + 1) actual=\(traced(frame)) "
                            + "delta=(\(traced(frame.width - target.frame.width)),"
                            + "\(traced(frame.height - target.frame.height))) "
                            + "dx=\(traced(frame.minX - target.frame.minX)),"
                            + "dy=\(traced(frame.minY - target.frame.minY)) "
                            + "onTarget=\(matches(frame, target.frame, aspectFit: false)) "
                            + "at=\(Self.ms(io.now() - started))")
                }
                if let anchor = stableAnchors[target.windowID], stable(frame, anchor) {
                    stableCounts[target.windowID, default: 1] += 1
                } else {
                    stableAnchors[target.windowID] = frame
                    stableCounts[target.windowID] = 1
                }
            }
            awaitingSettle = false
            if targets.allSatisfy({ stableCounts[$0.windowID, default: 0] >= configuration.requiredStableSamples }) {
                let now = io.now()
                let judged = targets.allSatisfy { target in
                    guard let frame = actualFrames[target.windowID] else { return false }
                    return matches(frame, target.frame, aspectFit: false)
                        || now - (settleStarts[target.windowID] ?? started)
                            >= mismatchSettle(for: target.windowID, progress)
                }
                awaitingSettle = !judged
                if judged {
                    let verdict = serverVerdict(targets: targets, actualFrames: actualFrames,
                                                progress: progress)
                        ?? validateFrames(targets: targets, actualFrames: actualFrames,
                                          usableFrame: usableFrame, gap: gap)
                    let stillSettling = (verdict.verdict.failure?.namedWindowIDs ?? []).contains { id in
                        progress.serverJudged.contains(id)
                            && now - (settleStarts[id] ?? started) < mismatchSettle(for: id, progress)
                    }
                    if !stillSettling {
                        timings.read = io.now() - readStarted
                        return out(verdict)
                    }
                    awaitingSettle = true
                }
            }
            if attemptIndex + 1 < sampleLimit {
                io.sleep(configuration.pollInterval)
                timings.settle += configuration.pollInterval
                if let failure = interruption() {
                    timings.read = io.now() - readStarted
                    return out(Result(verdict: .unknown(failure), actualFrames: actualFrames))
                }
            }
        }
        timings.read = io.now() - readStarted
        return out(Result(verdict: .unknown(.attemptsExhausted), actualFrames: actualFrames))
    }

    private func prepare(_ windowID: CGWindowID,
                         checkpoint: () -> FrameSizingFailure?) -> FrameSizingFailure? {
        let error = io.setMessagingTimeout(windowID, configuration.perCallTimeout)
        if let failure = checkpoint() { return failure }
        if AXFault.classify(error, .write) == .stale { return .windowUnavailable(windowID) }
        return error == .success ? nil : .writeFailed(windowID, error)
    }

    private func prepareRead(_ windowID: CGWindowID,
                             checkpoint: () -> FrameSizingFailure?) -> FrameSizingFailure? {
        guard let failure = prepare(windowID, checkpoint: checkpoint) else { return nil }
        if case let .writeFailed(id, error) = failure { return .readFailed(id, error) }
        return failure
    }

    private func result(for failure: FrameSizingFailure,
                        actualFrames: [CGWindowID: CGRect]) -> Result {
        switch failure {
        case .deadlineExceeded, .superseded, .windowUnavailable:
            return Result(verdict: .unknown(failure), actualFrames: actualFrames)
        default:
            return Result(verdict: .rejected(failure), actualFrames: actualFrames)
        }
    }

    private func write(_ target: Target, actualFrames: [CGWindowID: CGRect],
                       progress: inout Progress, timings: inout Timings,
                       settleStarts: inout [CGWindowID: TimeInterval],
                       checkpoint: () -> FrameSizingFailure?) -> Result? {
        let phase = progress.phase
        let writeStarted = io.now()
        var steps: [String] = []
        var stepFrames: [String] = []
        func probe(_ label: String) {
            guard let read = io.traceFrame else { return }
            stepFrames.append("\(label)→" + (read(target.windowID).map { traced($0) } ?? "unread"))
        }
        func traceSteps(_ complete: Bool) {
            let listed = steps.isEmpty ? "none" : steps.joined(separator: ",")
            timings.steps.append("\(target.windowID):\(listed)/total=\(Self.ms(io.now() - writeStarted))")
            if !stepFrames.isEmpty {
                timings.stepFrames[target.windowID] = stepFrames.joined(separator: ",")
            }
            hyprLog(.debug, .tiling, "frame write: wid=\(target.windowID) phase=\(phase.rawValue) "
                    + "steps=\(listed) complete=\(complete)"
                    + (stepFrames.isEmpty ? "" : " frames=\(stepFrames.joined(separator: ","))"))
        }
        hyprLog(.debug, .tiling,
                "frame write: wid=\(target.windowID) phase=\(phase.rawValue) "
                + "target=\(traced(target.frame))")
        if let failure = checkpoint() {
            traceSteps(false)
            return Result(verdict: .unknown(failure), actualFrames: actualFrames)
        }
        let token: AXFrameWriteBatch.Token
        let beginStarted = io.now()
        switch io.beginFrameWrite(target.windowID, configuration.perCallTimeout, checkpoint) {
        case let .ready(value): token = value
        case let .failed(error):
            noteTimeoutShape(error, started: beginStarted, progress: &progress)
            traceSteps(false)
            let failure: FrameSizingFailure = AXFault.classify(error, .write) == .stale
                ? .windowUnavailable(target.windowID) : .writeFailed(target.windowID, error)
            return result(for: failure, actualFrames: actualFrames)
        case let .failedAfterCleanup(primary, cleanup):
            traceSteps(false)
            return beginCleanupFailure(target.windowID, primary: primary, cleanup: cleanup,
                                       actualFrames: actualFrames)
        case let .interrupted(reason):
            traceSteps(false)
            return Result(verdict: .unknown(reason), actualFrames: actualFrames)
        case let .interruptedAfterBegin(value, reason):
            traceSteps(false)
            return end(value, windowID: target.windowID,
                       preserving: Result(verdict: .unknown(reason), actualFrames: actualFrames),
                       checkpoint: checkpoint)
        }

        probe("before")
        let settlePositionBeforeSizing = configuration.positionSettleWindowIDs.contains(target.windowID)
        let staging = settlePositionBeforeSizing ? configuration.stagingOrigins[target.windowID] : nil
        let crossingSize = settlePositionBeforeSizing ? configuration.crossingSizes[target.windowID] : nil
        let firstOrigin = staging ?? target.frame.origin
        let inPlaceStaging = settlePositionBeforeSizing
            ? nil : configuration.inPlaceStagingOrigins[target.windowID]
        let inPlaceWrites: [(String, () -> AXError)] = inPlaceStaging.map { origin in
            [("position0", { io.writePosition(target.windowID, origin, configuration.perCallTimeout) })]
        } ?? []
        let crossingWrites: [(String, () -> AXError)] = crossingSize.map { size in
            [("size0", { io.writeSize(target.windowID, size, configuration.perCallTimeout) })]
        } ?? []
        let writes: [(String, () -> AXError)] = settlePositionBeforeSizing
            ? crossingWrites + [
                ("position", { io.writePosition(target.windowID, firstOrigin, configuration.perCallTimeout) }),
                ("size", { io.writeSize(target.windowID, target.frame.size, configuration.perCallTimeout) })
            ] + (staging == nil && crossingSize == nil ? [] : [
                ("position2", { io.writePosition(target.windowID, target.frame.origin, configuration.perCallTimeout) })
            ]) + [
                ("size2", { io.writeSize(target.windowID, target.frame.size, configuration.perCallTimeout) })
            ]
            : inPlaceWrites + [
                ("size", { io.writeSize(target.windowID, target.frame.size, configuration.perCallTimeout) }),
                ("position", { io.writePosition(target.windowID, target.frame.origin, configuration.perCallTimeout) }),
                ("size2", { io.writeSize(target.windowID, target.frame.size, configuration.perCallTimeout) })
            ]
        for (label, operation) in writes {
            if let failure = prepare(target.windowID, checkpoint: checkpoint) {
                traceSteps(false)
                return end(token, windowID: target.windowID,
                           preserving: result(for: failure, actualFrames: actualFrames),
                           checkpoint: checkpoint)
            }
            progress.possiblyWritten.insert(target.windowID)
            let startedStep = io.now()
            let error = operation()
            if AXFault.classify(error, .write) == .refused, io.serverFrame != nil {
                io.suspects.mark(key(target.windowID))
            }
            noteTimeoutShape(error, started: startedStep, progress: &progress)
            steps.append("\(label):\(error.rawValue)/\(Self.ms(io.now() - startedStep))")
            let primary: Result
            if let failure = checkpoint() {
                primary = Result(verdict: .unknown(failure), actualFrames: actualFrames)
            } else if AXFault.classify(error, .write) == .stale {
                primary = Result(verdict: .unknown(.windowUnavailable(target.windowID)),
                                 actualFrames: actualFrames)
            } else if error != .success, !leftToTheServer(error, label: label, target: target,
                                                          progress: &progress) {
                primary = Result(verdict: .rejected(.writeFailed(target.windowID, error)),
                                 actualFrames: actualFrames)
            } else {
                if error == .success {
                    if label.hasPrefix("size") {
                        progress.refusedSizes.remove(target.windowID)
                    } else {
                        progress.refusedPositions.remove(target.windowID)
                    }
                }
                if settlePositionBeforeSizing, label == "position" || (label == "position2" && staging != nil) {
                    let settleOrigin = label == "position" ? firstOrigin : target.frame.origin
                    let settleLabel = label == "position" ? "settle" : "settle2"
                    let settleStarted = io.now()
                    var anchor: CGPoint?
                    var last: CGPoint?
                    var samples = 0
                    var stableCount = 0
                    var settled = false
                    var settleMisses: [CGWindowID: Int] = [:]
                    settle: for attempt in 0..<configuration.maximumAttempts {
                        let position: CGPoint
                        switch sampleOrigin(target.windowID, from: source(for: target.windowID, progress),
                                            progress: &progress, misses: &settleMisses,
                                            checkpoint: checkpoint) {
                        case let .value(point):
                            position = point
                        case .missed:
                            if io.now() - settleStarted >= configuration.positionSettleBudget { break settle }
                            io.sleep(configuration.pollInterval)
                            continue
                        case let .failed(failure):
                            traceSteps(false)
                            return end(token, windowID: target.windowID,
                                       preserving: Result(verdict: .unknown(failure),
                                                          actualFrames: actualFrames),
                                       checkpoint: checkpoint)
                        }
                        samples += 1
                        last = position
                        let onTarget = abs(position.x - settleOrigin.x) <= configuration.positionTolerance
                            && abs(position.y - settleOrigin.y) <= configuration.positionTolerance
                        if samples == 1, onTarget,
                           configuration.positionSettleFirstReadWindowIDs.contains(target.windowID) {
                            hyprLog(.debug, .tiling, "position settle: first read on target "
                                    + "wid=\(target.windowID) phase=\(phase.rawValue) "
                                    + "after=\(Self.ms(io.now() - settleStarted))")
                            settled = true
                            break
                        }
                        if onTarget, let prior = anchor,
                           abs(position.x - prior.x) <= configuration.stableTolerance,
                           abs(position.y - prior.y) <= configuration.stableTolerance {
                            stableCount += 1
                        } else {
                            anchor = position
                            stableCount = onTarget ? 1 : 0
                        }
                        if stableCount >= configuration.requiredStableSamples {
                            settled = true
                            break
                        }
                        if io.now() - settleStarted >= configuration.positionSettleBudget { break }
                        if attempt + 1 < configuration.maximumAttempts {
                            io.sleep(configuration.pollInterval)
                        }
                    }
                    let waited = io.now() - settleStarted
                    steps.append("\(settleLabel):\(settled ? "ok" : "cut")/\(Self.ms(waited))")
                    if !settled {
                        let landed = last.map { "(\(traced($0.x)),\(traced($0.y)))" } ?? "none"
                        hyprLog(.notice, .tiling, "position settle cut short: wid=\(target.windowID) "
                                + "phase=\(phase.rawValue) after=\(Self.ms(waited)) samples=\(samples) "
                                + "last=\(landed) "
                                + (label == "position" ? "" : "step=\(label) ")
                                + "target=(\(traced(settleOrigin.x)),\(traced(settleOrigin.y))) "
                                + "— writing size anyway")
                    }
                }
                if error == .success, label.hasPrefix("size"), io.serverFrame != nil,
                   io.suspects.contains(key(target.windowID)),
                   progress.serverJudged.insert(target.windowID).inserted {
                    hyprLog(.notice, .tiling, "\(label) write answered -25205 before its resend:"
                            + " wid=\(target.windowID) phase=\(progress.phase.rawValue)"
                            + " target=\(traced(target.frame)): the window server judges this window")
                }
                probe(label)
                continue
            }
            traceSteps(false)
            return end(token, windowID: target.windowID, preserving: primary,
                       checkpoint: checkpoint)
        }
        progress.writesCompleted.insert(target.windowID)
        settleStarts[target.windowID] = io.now()
        traceSteps(true)
        let ended = end(token, windowID: target.windowID,
                        preserving: Result(verdict: .accepted, actualFrames: actualFrames),
                        checkpoint: checkpoint)
        return ended.verdict == .accepted ? nil : ended
    }

    private func leftToTheServer(_ error: AXError, label: String, target: Target,
                                 progress: inout Progress) -> Bool {
        guard AXFault.classify(error, .write) == .refused, io.serverFrame != nil else { return false }
        progress.serverJudged.insert(target.windowID)
        if label.hasPrefix("size") {
            progress.refusedSizes.insert(target.windowID)
        } else {
            progress.refusedPositions.insert(target.windowID)
        }
        hyprLog(.notice, .tiling, "\(label) write answered -25205: wid=\(target.windowID)"
                + " phase=\(progress.phase.rawValue) target=\(traced(target.frame))"
                + ": the window server judges this window")
        return true
    }

    private func mismatchSettle(for windowID: CGWindowID, _ progress: Progress) -> TimeInterval {
        progress.serverJudged.contains(windowID)
            ? max(configuration.serverMismatchSettle, configuration.minimumMismatchSettle)
            : configuration.minimumMismatchSettle
    }

    enum FrameSource {
        case accessibility, windowServer
    }

    private enum Sample<Value> {
        case value(Value)
        case missed
        case failed(FrameSizingFailure)
    }

    private func key(_ windowID: CGWindowID) -> FrameSuspects.Key { io.suspectKey(windowID) }

    private func source(for windowID: CGWindowID) -> FrameSource {
        io.serverFrame != nil && io.suspects.contains(key(windowID)) ? .windowServer : .accessibility
    }

    private func source(for windowID: CGWindowID, _ progress: Progress) -> FrameSource {
        progress.serverJudged.contains(windowID) ? .windowServer : .accessibility
    }

    private func sampleFrame(_ windowID: CGWindowID, from source: FrameSource,
                             progress: inout Progress, misses: inout [CGWindowID: Int],
                             checkpoint: () -> FrameSizingFailure?) -> Sample<CGRect> {
        switch source {
        case .windowServer:
            let server = io.serverFrame?(windowID)
            if let failure = checkpoint() { return .failed(failure) }
            guard let server else {
                misses[windowID, default: 0] += 1
                guard misses[windowID, default: 0] < 2 else {
                    hyprLog(.notice, .tiling, "window server has no frame for wid=\(windowID)"
                            + " phase=\(progress.phase.rawValue) twice running: unavailable, not refused")
                    return .failed(.windowUnavailable(windowID))
                }
                return .missed
            }
            misses[windowID] = 0
            return valid(server) ? .value(server) : .failed(.invalidFrame(windowID))
        case .accessibility:
            let origin: CGPoint
            switch sampleOrigin(windowID, from: .accessibility, progress: &progress,
                                misses: &misses, checkpoint: checkpoint) {
            case let .value(point): origin = point
            case .missed: return .missed
            case let .failed(failure): return .failed(failure)
            }
            if let failure = prepareRead(windowID, checkpoint: checkpoint) { return .failed(failure) }
            let sizeStarted = io.now()
            let (sizeError, size) = io.readSize(windowID, configuration.perCallTimeout)
            noteTimeoutShape(sizeError, started: sizeStarted, progress: &progress)
            if let failure = checkpoint() { return .failed(failure) }
            guard sizeError == .success, let size else {
                return .failed(AXFault.classify(sizeError, .read) == .stale
                    ? .windowUnavailable(windowID) : .readFailed(windowID, sizeError))
            }
            let frame = CGRect(origin: origin, size: size)
            return valid(frame) ? .value(frame) : .failed(.invalidFrame(windowID))
        }
    }

    private func sampleOrigin(_ windowID: CGWindowID, from source: FrameSource,
                              progress: inout Progress, misses: inout [CGWindowID: Int],
                              checkpoint: () -> FrameSizingFailure?) -> Sample<CGPoint> {
        switch source {
        case .windowServer:
            switch sampleFrame(windowID, from: .windowServer, progress: &progress,
                               misses: &misses, checkpoint: checkpoint) {
            case let .value(frame): return .value(frame.origin)
            case .missed: return .missed
            case let .failed(failure): return .failed(failure)
            }
        case .accessibility:
            if let failure = prepareRead(windowID, checkpoint: checkpoint) { return .failed(failure) }
            let started = io.now()
            let (error, position) = io.readPosition(windowID, configuration.perCallTimeout)
            noteTimeoutShape(error, started: started, progress: &progress)
            if let failure = checkpoint() { return .failed(failure) }
            guard error == .success, let position else {
                return .failed(AXFault.classify(error, .read) == .stale
                    ? .windowUnavailable(windowID) : .readFailed(windowID, error))
            }
            guard position.x.isFinite, position.y.isFinite else { return .failed(.invalidFrame(windowID)) }
            return .value(position)
        }
    }

    private func read(_ target: Target, actualFrames: inout [CGWindowID: CGRect],
                      progress: inout Progress,
                      serverMisses: inout [CGWindowID: Int],
                      checkpoint: () -> FrameSizingFailure?) -> Result? {
        switch sampleFrame(target.windowID, from: source(for: target.windowID, progress),
                           progress: &progress, misses: &serverMisses, checkpoint: checkpoint) {
        case let .value(frame):
            actualFrames[target.windowID] = frame
            return nil
        case .missed:
            return nil
        case let .failed(failure):
            return Result(verdict: .unknown(failure), actualFrames: actualFrames)
        }
    }

    private func serverVerdict(targets: [Target], actualFrames: [CGWindowID: CGRect],
                               progress: Progress) -> Result? {
        for target in targets {
            let id = target.windowID
            let sizeRefused = progress.refusedSizes.contains(id)
            let positionRefused = progress.refusedPositions.contains(id)
            guard sizeRefused || positionRefused, let frame = actualFrames[id] else { continue }
            let sizeOff = sizeRefused && !(matchesSize(frame.width, target.frame.width, aspectFit: false)
                                           && matchesSize(frame.height, target.frame.height, aspectFit: false))
            let positionOff = positionRefused
                && !(abs(frame.minX - target.frame.minX) <= configuration.positionTolerance
                     && abs(frame.minY - target.frame.minY) <= configuration.positionTolerance)
            let refused = [sizeRefused ? "size" : nil, positionRefused ? "position" : nil]
                .compactMap { $0 }.joined(separator: "+")
            hyprLog(.notice, .tiling, "refused \(refused) write judged by the window server: wid=\(id)"
                    + " phase=\(progress.phase.rawValue) target=\(traced(target.frame))"
                    + " server=\(traced(frame))"
                    + (sizeOff || positionOff ? ": off target, write failed" : ": on target"))
            if sizeOff || positionOff {
                return Result(verdict: .rejected(.writeFailed(id, .attributeUnsupported)),
                              actualFrames: actualFrames)
            }
        }
        return nil
    }

    private func noteTimeoutShape(_ error: AXError, started: TimeInterval,
                                  progress: inout Progress) {
        guard AXFault.classify(error, .write) == .busy,
              io.now() - started >= configuration.perCallTimeout * 0.9 else { return }
        progress.timeoutShapedCannotComplete = true
    }

    private func end(_ token: AXFrameWriteBatch.Token, windowID: CGWindowID,
                     preserving result: Result,
                     checkpoint: () -> FrameSizingFailure?) -> Result {
        switch io.endFrameWrite(token, configuration.perCallTimeout, checkpoint) {
        case .restored: return result
        case let .failed(error):
            return cleanupFailure(windowID, primary: result, error: error)
        case let .failedTimeoutAndRestore(timeout, restore):
            let nested = cleanupFailure(windowID, primary: result, error: timeout)
            return cleanupFailure(windowID, primary: nested, error: restore)
        }
    }

    private func cleanupFailure(_ windowID: CGWindowID, primary: Result,
                                error: AXError) -> Result {
        return Result(verdict: .unknown(.cleanupFailed(windowID, primary: primary.verdict.failure, error: error)),
                      actualFrames: primary.actualFrames)
    }

    private func beginCleanupFailure(_ windowID: CGWindowID, primary: AXError,
                                     cleanup: AXFrameWriteBatch.EndResult,
                                     actualFrames: [CGWindowID: CGRect]) -> Result {
        let primaryResult = Result(verdict: .unknown(.writeFailed(windowID, primary)),
                                   actualFrames: actualFrames)
        switch cleanup {
        case .restored: return primaryResult
        case let .failed(error):
            return cleanupFailure(windowID, primary: primaryResult, error: error)
        case let .failedTimeoutAndRestore(timeout, restore):
            let nested = cleanupFailure(windowID, primary: primaryResult, error: timeout)
            return cleanupFailure(windowID, primary: nested, error: restore)
        }
    }

    private func traced(_ value: CGFloat) -> String {
        String(format: "%g", Double(value))
    }

    private static func ms(_ seconds: TimeInterval) -> String {
        String(format: "%.0f", seconds * 1000) + "ms"
    }

    private static func ids(_ set: Set<CGWindowID>) -> String {
        "\(set.sorted())"
    }

    private func traced(_ rect: CGRect) -> String {
        "(\(traced(rect.minX)),\(traced(rect.minY)),\(traced(rect.width)),\(traced(rect.height)))"
    }

    private func traced(_ verdict: Verdict) -> String {
        switch verdict {
        case .accepted: return "accepted"
        case let .rejected(failure): return "rejected(\(failure))"
        case let .unknown(failure): return "unknown(\(failure))"
        }
    }

    private func stable(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= configuration.stableTolerance
            && abs(lhs.minY - rhs.minY) <= configuration.stableTolerance
            && abs(lhs.width - rhs.width) <= configuration.stableTolerance
            && abs(lhs.height - rhs.height) <= configuration.stableTolerance
    }

    private func valid(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.size.width.isFinite && frame.size.height.isFinite
            && frame.width > 0 && frame.height > 0
    }

    private func standsOn(_ actual: CGRect, _ target: CGRect) -> Bool {
        abs(actual.minX - target.minX) <= configuration.positionTolerance
            && abs(actual.minY - target.minY) <= configuration.positionTolerance
            && abs(actual.width - target.width) <= configuration.sizeTolerance
            && abs(actual.height - target.height) <= configuration.sizeTolerance
    }

    private func standsOnItsTake(_ actual: CGRect, _ target: Target) -> Bool {
        guard configuration.aspectFitWindowIDs.contains(target.windowID),
              let take = configuration.aspectFitTakes[target.windowID] else { return false }
        return standsOn(take.target, target.frame) && standsOn(actual, take.actual)
    }

    private func matches(_ actual: CGRect, _ target: CGRect, aspectFit: Bool) -> Bool {
        abs(actual.minX - target.minX) <= configuration.positionTolerance
            && abs(actual.minY - target.minY) <= configuration.positionTolerance
            && matchesSize(actual.width, target.width, aspectFit: aspectFit)
            && matchesSize(actual.height, target.height, aspectFit: aspectFit)
    }

    private func contained(_ actual: CGRect, in usableFrame: CGRect) -> Bool {
        actual.minX >= usableFrame.minX - configuration.positionTolerance
            && actual.minY >= usableFrame.minY - configuration.positionTolerance
            && actual.maxX <= usableFrame.maxX + configuration.aggregateSafetySlack
            && actual.maxY <= usableFrame.maxY + configuration.aggregateSafetySlack
    }

    private func matchesSize(_ actual: CGFloat, _ target: CGFloat, aspectFit: Bool) -> Bool {
        actual - target <= configuration.sizeOvershootTolerance
            && (aspectFit || target - actual <= configuration.sizeUndershootTolerance)
    }

    func validateFrames(targets: [Target], actualFrames: [CGWindowID: CGRect],
                        usableFrame: CGRect, gap: CGFloat) -> Result {
        let slack = configuration.aggregateSafetySlack
        let erosion = min(configuration.sizeOvershootTolerance, max(0, gap - slack))
        for target in targets {
            guard let actual = actualFrames[target.windowID] else {
                return Result(verdict: .unknown(.windowUnavailable(target.windowID)), actualFrames: actualFrames)
            }
            guard contained(actual, in: usableFrame) else {
                return Result(verdict: .rejected(.outsideUsableFrame(target.windowID)), actualFrames: actualFrames)
            }
            if !matches(actual, target.frame,
                       aspectFit: configuration.aspectFitWindowIDs.contains(target.windowID)) {
                return Result(verdict: .rejected(.geometryMismatch(target.windowID)), actualFrames: actualFrames)
            }
        }
        var overlaps: [FrameSizingOverlap] = []
        for i in targets.indices {
            for j in targets.indices where j > i {
                let first = targets[i]
                let second = targets[j]
                guard let actualA = actualFrames[first.windowID], let actualB = actualFrames[second.windowID] else { continue }
                if actualA.intersection(actualB).width > slack && actualA.intersection(actualB).height > slack {
                    if configuration.correspondenceOnly {
                        overlaps.append(FrameSizingOverlap(first: first.windowID,
                                                           second: second.windowID))
                        continue
                    }
                    return Result(verdict: .rejected(.overlap(first.windowID, second.windowID)), actualFrames: actualFrames)
                }
                if configuration.correspondenceOnly || gap <= 0 { continue }
                let xSeparation = max(actualA.minX, actualB.minX) - min(actualA.maxX, actualB.maxX)
                let ySeparation = max(actualA.minY, actualB.minY) - min(actualA.maxY, actualB.maxY)
                if max(xSeparation, ySeparation) + 0.0001 < gap - erosion {
                    return Result(verdict: .rejected(.gapViolation(first.windowID, second.windowID)), actualFrames: actualFrames)
                }
            }
        }
        return Result(verdict: .accepted, actualFrames: actualFrames, overlaps: overlaps)
    }
}

struct FrameSizingProgressReport: Equatable {
    var candidate = FrameSizingAttempt.Progress()
    var restoration: FrameSizingAttempt.Progress?
    var restorationOverlaps: [FrameSizingOverlap] = []
    var keptWithoutRollback = false

    var possiblyWritten: Set<CGWindowID> {
        candidate.possiblyWritten.union(restoration?.possiblyWritten ?? [])
    }

    var candidateFullyWritten: Bool {
        !candidate.targetIDs.isEmpty
            && (candidate.verifiedInPlace
                || candidate.targetIDs.allSatisfy(candidate.writesCompleted.contains))
            && candidate.readbackComplete && candidate.readbackStable
    }

    var candidateVerified: Bool {
        candidate.targetIDs.isEmpty || candidateFullyWritten
    }
}

struct FrameSizingTransaction {
    enum Outcome: Equatable {
        case accepted(actualFrames: [CGWindowID: CGRect])
        case rejectedRestored(reason: FrameSizingFailure, actualFrames: [CGWindowID: CGRect])
        case degraded(candidateReason: FrameSizingFailure,
                      restorationReason: FrameSizingFailure?,
                      actualFrames: [CGWindowID: CGRect])
    }

    struct Report: Equatable {
        let outcome: Outcome
        var progress = FrameSizingProgressReport()
    }

    let attempt: FrameSizingAttempt
    var recoversTimeouts = false
    var recoveryAllowed: () -> Bool = { true }

    func capture(windowIDs: [CGWindowID], generation: UInt64) -> FrameSizingAttempt.Result {
        let first = attempt.captureFrames(windowIDs: windowIDs, generation: generation)
        return retried(first, phase: .capture, ids: windowIDs, generation: generation) { relaxed in
            relaxed.captureFrames(windowIDs: windowIDs, generation: generation)
        }
    }

    func candidate(targets: [FrameSizingAttempt.Target], usableFrame: CGRect, gap: CGFloat,
                   generation: UInt64,
                   phase: FrameSizingPhase = .candidate) -> FrameSizingAttempt.Result {
        let first = attempt.apply(targets: targets, usableFrame: usableFrame,
                                  gap: gap, generation: generation, phase: phase)
        return retried(first, phase: phase, ids: targets.map(\.windowID),
                       generation: generation) { relaxed in
            relaxed.apply(targets: targets, usableFrame: usableFrame, gap: gap,
                          generation: generation, phase: phase)
        }
    }

    func restore(originalFrames: [CGWindowID: CGRect], usableFrame: CGRect,
                 gap: CGFloat, generation: UInt64) -> FrameSizingAttempt.Result {
        let targets = originalFrames.map { FrameSizingAttempt.Target(windowID: $0.key, frame: $0.value) }
            .sorted { $0.windowID < $1.windowID }
        let first = Self.strict(attempt).apply(targets: targets, usableFrame: usableFrame,
                                               gap: gap, generation: generation, phase: .restoration)
        return retried(first, phase: .restoration, ids: targets.map(\.windowID),
                       generation: generation) { relaxed in
            Self.strict(relaxed).apply(targets: targets, usableFrame: usableFrame, gap: gap,
                                       generation: generation, phase: .restoration)
        }
    }

    private static func strict(_ attempt: FrameSizingAttempt) -> FrameSizingAttempt {
        var strictAttempt = attempt
        strictAttempt.configuration = attempt.configuration.restorationStrict
        return strictAttempt
    }

    private func retried(_ first: FrameSizingAttempt.Result, phase: FrameSizingPhase,
                         ids: [CGWindowID], generation: UInt64,
                         _ again: (FrameSizingAttempt) -> FrameSizingAttempt.Result)
        -> FrameSizingAttempt.Result {
        guard recoversTimeouts else { return first }
        guard let reason = first.verdict.failure else { return first }
        guard reason.isDirectCannotComplete, first.progress.timeoutShapedCannotComplete,
              attempt.io.currentGeneration() == generation else { return first }
        guard recoveryAllowed() else {
            hyprLog(.notice, .tiling, "frame attempt AX timeout recovery skipped: phase=\(phase.rawValue) "
                    + "reason=\(reason.trace) ids=\(ids) — the drop's time budget is spent")
            return first
        }
        var relaxed = attempt
        relaxed.configuration = attempt.configuration.withTimeoutRecoveryBudget
        hyprLog(.notice, .tiling, "frame attempt AX timeout recovery: phase=\(phase.rawValue) "
                + "reason=\(reason.trace) ids=\(ids) "
                + "timeout=\(Int((relaxed.configuration.perCallTimeout * 1000).rounded()))ms "
                + "deadline=\(Int((relaxed.configuration.deadline * 1000).rounded()))ms")
        var second = again(relaxed)
        second.progress.possiblyWritten.formUnion(first.progress.possiblyWritten)
        switch second.verdict {
        case .accepted:
            hyprLog(.notice, .tiling, "frame attempt AX timeout recovery accepted: phase=\(phase.rawValue)")
        case let .rejected(failure), let .unknown(failure):
            hyprLog(.notice, .tiling, "frame attempt AX timeout recovery refused: "
                    + "phase=\(phase.rawValue) reason=\(failure.trace)")
        }
        return second
    }

    func apply(targets: [FrameSizingAttempt.Target], originalFrames: [CGWindowID: CGRect],
               usableFrame: CGRect, restorationUsableFrame: CGRect? = nil,
               gap: CGFloat, generation: UInt64,
               phase: FrameSizingPhase = .candidate) -> Report {
        guard Set(targets.map(\.windowID)) == Set(originalFrames.keys) else {
            return Report(outcome: .degraded(candidateReason: .windowUnavailable(
                targets.first(where: { originalFrames[$0.windowID] == nil })?.windowID ?? 0),
                restorationReason: nil,
                actualFrames: [:]))
        }
        let candidate = self.candidate(targets: targets, usableFrame: usableFrame,
                                       gap: gap, generation: generation, phase: phase)
        let candidateOnly = FrameSizingProgressReport(candidate: candidate.progress)
        func report(_ outcome: Outcome, restored: FrameSizingAttempt.Result? = nil) -> Report {
            var progress = candidateOnly
            progress.restoration = restored?.progress
            progress.restorationOverlaps = restored?.overlaps ?? []
            return Report(outcome: outcome, progress: progress)
        }
        switch candidate.verdict {
        case .accepted:
            return report(.accepted(actualFrames: candidate.actualFrames))
        case .unknown(.superseded):
            return report(.degraded(candidateReason: .superseded, restorationReason: nil,
                                    actualFrames: candidate.actualFrames))
        case let .rejected(reason), let .unknown(reason):
            guard attempt.io.currentGeneration() == generation else {
                return report(.degraded(candidateReason: reason, restorationReason: nil,
                                        actualFrames: candidate.actualFrames))
            }
            let restored = restore(originalFrames: originalFrames,
                                   usableFrame: restorationUsableFrame ?? usableFrame,
                                   gap: gap, generation: generation)
            switch restored.verdict {
            case .accepted:
                return report(.rejectedRestored(reason: reason, actualFrames: restored.actualFrames),
                              restored: restored)
            case let .rejected(restoreReason), let .unknown(restoreReason):
                return report(.degraded(candidateReason: reason, restorationReason: restoreReason,
                                        actualFrames: restored.actualFrames),
                              restored: restored)
            }
        }
    }
}
