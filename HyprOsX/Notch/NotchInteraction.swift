// The notch's interaction rules as one explicit state machine. It never
// touches a timer or a window: `handle` returns the timers to start or stop,
// and the surface carries them out. That keeps every rule in one place and
// lets tests step through hover, click and switch sequences without waiting.

import Foundation

struct NotchInteraction: Equatable {
    enum Phase: Equatable {
        /// compact (or bare when there is nothing to show)
        case resting
        /// briefly showing the workspace strip after a switch
        case peeking
        /// the workspace switcher is open
        case expanded
        /// a new screenshot is showing
        case capturing
    }

    enum Timer: Equatable, Hashable {
        /// the pointer has to stay a moment before hover opens the switcher
        case hoverDwell
        /// ends a peek
        case peekEnd
        /// a short grace after the pointer leaves before the switcher closes
        case exitGrace
        /// puts a screenshot away; paused while the pointer is on it
        case captureEnd
    }

    enum Event: Equatable {
        case pointerEntered
        case pointerExited
        /// a click on the surface
        case clicked
        /// a click anywhere else
        case clickedOutside
        /// the workspace shown on this screen changed
        case workspaceChanged
        case timerFired(Timer)
        /// the surface lost its content (tiling paused, screen disabled)
        case contentCleared
        /// a new screenshot arrived on this screen
        case captureArrived
        /// the screenshot was closed, deleted or opened
        case captureDismissed
    }

    enum Effect: Equatable {
        case start(Timer, after: TimeInterval)
        case cancel(Timer)
    }

    static let hoverDwell: TimeInterval = 0.12
    static let peekDuration: TimeInterval = 1.2
    static let exitGrace: TimeInterval = 0.3
    /// how long a screenshot shows when nobody touches it
    static let captureDuration: TimeInterval = 6
    /// how long it stays after the pointer leaves it
    static let captureLinger: TimeInterval = 2.5

    private(set) var phase: Phase = .resting
    private(set) var pointerInside = false
    /// Off when the user turns hover-to-open off; a click still opens.
    var opensOnHover = true

    @discardableResult
    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .pointerEntered:
            pointerInside = true
            switch phase {
            case .expanded:
                return [.cancel(.exitGrace)]
            case .capturing:
                return [.cancel(.captureEnd)]
            case .resting, .peeking:
                return opensOnHover ? [.start(.hoverDwell, after: Self.hoverDwell)] : []
            }

        case .pointerExited:
            pointerInside = false
            if phase == .capturing {
                return [.start(.captureEnd, after: Self.captureLinger)]
            }
            if phase == .expanded {
                return [.cancel(.hoverDwell), .start(.exitGrace, after: Self.exitGrace)]
            }
            return [.cancel(.hoverDwell)]

        case .clicked:
            // a screenshot's own buttons handle clicks on it
            guard phase != .expanded, phase != .capturing else { return [] }
            return expand()

        case .clickedOutside:
            guard phase == .expanded else { return [] }
            phase = .resting
            return [.cancel(.exitGrace), .cancel(.hoverDwell)]

        case .workspaceChanged:
            switch phase {
            case .expanded, .capturing:
                // the switcher already shows the new workspace; a
                // screenshot keeps the stage
                return []
            case .resting, .peeking:
                phase = .peeking
                return [.start(.peekEnd, after: Self.peekDuration)]
            }

        case .timerFired(.hoverDwell):
            guard pointerInside, phase != .expanded, phase != .capturing else { return [] }
            return expand()

        case .timerFired(.peekEnd):
            if phase == .peeking { phase = .resting }
            return []

        case .timerFired(.exitGrace):
            guard phase == .expanded, !pointerInside else { return [] }
            phase = .resting
            return []

        case .contentCleared:
            // a screenshot needs no workspace content: it stays
            if phase != .capturing { phase = .resting }
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)]

        case .captureArrived:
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
        }
    }

    private mutating func expand() -> [Effect] {
        phase = .expanded
        return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)]
    }

    /// What to draw for this phase.
    func presentation(hasContent: Bool) -> NotchPresentation {
        if phase == .capturing { return .capture }
        guard hasContent else { return .rest }
        switch phase {
        case .resting: return .compact
        case .peeking: return .peek
        case .expanded: return .expanded
        case .capturing: return .capture
        }
    }
}
