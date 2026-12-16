import Foundation

struct NotchInteraction: Equatable {
    enum Phase: Equatable {
        case resting
        case peeking
        case expanded
        case capturing
        case dropping
        case showingLevel
        case noticing
        case onboarding
    }

    enum Timer: Equatable, Hashable {
        case hoverDwell
        case peekEnd
        case exitGrace
        case captureEnd
        case hudEnd
        case noticeEnd
    }

    enum Event: Equatable {
        case pointerEntered
        case pointerExited
        case clicked
        case clickedOutside
        case workspaceChanged
        case timerFired(Timer)
        case contentCleared
        case captureArrived
        case captureDismissed
        case fileDragEntered
        case fileDragLeft
        case hudShown(TimeInterval)
        case toggled
        case noticeShown(TimeInterval)
        case noticeDismissed
        case onboardingShown
        case onboardingFinished
    }

    enum Effect: Equatable {
        case start(Timer, after: TimeInterval)
        case cancel(Timer)
    }

    static let hoverDwell: TimeInterval = 0.12
    static let peekDuration: TimeInterval = 1.2
    static let exitGrace: TimeInterval = 0.3
    static let captureDuration: TimeInterval = 6
    static let captureLinger: TimeInterval = 2.5
    static let noticeLinger: TimeInterval = 1.5

    private(set) var phase: Phase = .resting
    private(set) var pointerInside = false
    private(set) var resumesCapture = false
    var opensOnHover = true

    @discardableResult
    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .pointerEntered:
            pointerInside = true
            switch phase {
            case .dropping, .onboarding:
                return []
            case .noticing:
                return [.cancel(.noticeEnd)]
            case .expanded:
                return [.cancel(.exitGrace)]
            case .capturing:
                return [.cancel(.captureEnd)]
            case .resting, .peeking, .showingLevel:
                return opensOnHover ? [.start(.hoverDwell, after: Self.hoverDwell)] : []
            }

        case .pointerExited:
            pointerInside = false
            if phase == .dropping || phase == .onboarding { return [] }
            if phase == .noticing {
                return [.start(.noticeEnd, after: Self.noticeLinger)]
            }
            if phase == .capturing {
                return [.start(.captureEnd, after: Self.captureLinger)]
            }
            if phase == .expanded {
                return [.cancel(.hoverDwell), .start(.exitGrace, after: Self.exitGrace)]
            }
            return [.cancel(.hoverDwell)]

        case .clicked:
            if phase == .onboarding { return [] }
            if phase == .noticing {
                phase = .resting
                return [.cancel(.noticeEnd)]
            }
            guard phase != .expanded, phase != .capturing, phase != .dropping else { return [] }
            return expand()

        case .toggled:
            switch phase {
            case .expanded:
                phase = .resting
                return [.cancel(.exitGrace), .cancel(.hoverDwell)]
            case .dropping, .onboarding:
                return []
            case .capturing:
                return expand() + [.cancel(.captureEnd)]
            case .noticing:
                return expand() + [.cancel(.noticeEnd)]
            case .resting, .peeking, .showingLevel:
                return expand() + [.cancel(.hudEnd)]
            }

        case .clickedOutside:
            guard phase == .expanded else { return [] }
            phase = .resting
            return [.cancel(.exitGrace), .cancel(.hoverDwell)]

        case .workspaceChanged:
            switch phase {
            case .expanded, .capturing, .dropping, .showingLevel, .noticing, .onboarding:
                return []
            case .resting, .peeking:
                phase = .peeking
                return [.start(.peekEnd, after: Self.peekDuration)]
            }

        case .timerFired(.hoverDwell):
            guard pointerInside, phase == .resting || phase == .peeking || phase == .showingLevel else { return [] }
            return expand()

        case .timerFired(.peekEnd):
            if phase == .peeking { phase = .resting }
            return []

        case .timerFired(.exitGrace):
            guard phase == .expanded, !pointerInside else { return [] }
            phase = .resting
            return []

        case .contentCleared:
            if ![.capturing, .dropping, .noticing, .onboarding].contains(phase) { phase = .resting }
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)]

        case .captureArrived:
            if phase == .noticing || phase == .onboarding { return [] }
            phase = .capturing
            let countdown: Effect = pointerInside
                ? .cancel(.captureEnd)
                : .start(.captureEnd, after: Self.captureDuration)
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace), countdown]

        case .timerFired(.captureEnd):
            guard phase == .capturing, !pointerInside else { return [] }
            phase = .resting
            return []

        case .captureDismissed:
            guard phase == .capturing else { return [] }
            phase = .resting
            return [.cancel(.captureEnd)]

        case .fileDragEntered:
            guard phase != .dropping, phase != .onboarding else { return [] }
            resumesCapture = phase == .capturing
            phase = .dropping
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace), .cancel(.captureEnd)]

        case .hudShown(let duration):
            switch phase {
            case .resting, .peeking, .showingLevel:
                phase = .showingLevel
                return [.cancel(.peekEnd), .start(.hudEnd, after: duration)]
            case .expanded, .capturing, .dropping, .noticing, .onboarding:
                return []
            }

        case .noticeShown(let duration):
            guard phase != .dropping, phase != .onboarding else { return [] }
            phase = .noticing
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace), .cancel(.captureEnd),
                    .cancel(.hudEnd), pointerInside ? .cancel(.noticeEnd) : .start(.noticeEnd, after: duration)]

        case .timerFired(.noticeEnd):
            guard phase == .noticing, !pointerInside else { return [] }
            phase = .resting
            return []

        case .noticeDismissed:
            guard phase == .noticing else { return [] }
            phase = .resting
            return [.cancel(.noticeEnd)]

        case .onboardingShown:
            guard phase != .dropping else { return [] }
            phase = .onboarding
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace), .cancel(.captureEnd),
                    .cancel(.hudEnd), .cancel(.noticeEnd)]

        case .onboardingFinished:
            guard phase == .onboarding else { return [] }
            phase = .resting
            return []

        case .timerFired(.hudEnd):
            if phase == .showingLevel { phase = .resting }
            return []

        case .fileDragLeft:
            guard phase == .dropping else { return [] }
            if resumesCapture {
                resumesCapture = false
                phase = .capturing
                return [.start(.captureEnd, after: Self.captureLinger)]
            }
            phase = .resting
            return []
        }
    }

    private mutating func expand() -> [Effect] {
        phase = .expanded
        return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)]
    }

    func presentation(hasContent: Bool) -> NotchPresentation {
        if phase == .dropping { return .drop }
        if phase == .showingLevel { return .hud }
        if phase == .noticing { return .notice }
        if phase == .capturing { return .capture }
        if phase == .onboarding { return .onboarding }
        guard hasContent else { return .rest }
        switch phase {
        case .resting: return .compact
        case .peeking: return .peek
        case .expanded: return .expanded
        case .capturing: return .capture
        case .dropping: return .drop
        case .showingLevel: return .hud
        case .noticing: return .notice
        case .onboarding: return .onboarding
        }
    }
}
