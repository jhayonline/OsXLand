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
    }

    enum Timer: Equatable, Hashable {
        /// the pointer has to stay a moment before hover opens the switcher
        case hoverDwell
        /// ends a peek
        case peekEnd
        /// a short grace after the pointer leaves before the switcher closes
        case exitGrace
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
    }

    enum Effect: Equatable {
        case start(Timer, after: TimeInterval)
        case cancel(Timer)
    }

    static let hoverDwell: TimeInterval = 0.12
    static let peekDuration: TimeInterval = 1.2
    static let exitGrace: TimeInterval = 0.3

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
            case .resting, .peeking:
                return opensOnHover ? [.start(.hoverDwell, after: Self.hoverDwell)] : []
            }

        case .pointerExited:
            pointerInside = false
            if phase == .expanded {
                return [.cancel(.hoverDwell), .start(.exitGrace, after: Self.exitGrace)]
            }
            return [.cancel(.hoverDwell)]

        case .clicked:
            guard phase != .expanded else { return [] }
            return expand()

        case .clickedOutside:
            guard phase == .expanded else { return [] }
            phase = .resting
            return [.cancel(.exitGrace), .cancel(.hoverDwell)]

        case .workspaceChanged:
            switch phase {
            case .expanded:
                // the switcher already shows the new workspace
                return []
            case .resting, .peeking:
                phase = .peeking
                return [.start(.peekEnd, after: Self.peekDuration)]
            }

        case .timerFired(.hoverDwell):
            guard pointerInside, phase != .expanded else { return [] }
            return expand()

        case .timerFired(.peekEnd):
            if phase == .peeking { phase = .resting }
            return []

        case .timerFired(.exitGrace):
            guard phase == .expanded, !pointerInside else { return [] }
            phase = .resting
            return []

        case .contentCleared:
            phase = .resting
            return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)]
        }
    }

    private mutating func expand() -> [Effect] {
        phase = .expanded
        return [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace)]
    }

    /// What to draw for this phase.
    func presentation(hasContent: Bool) -> NotchPresentation {
        guard hasContent else { return .rest }
        switch phase {
        case .resting: return .compact
        case .peeking: return .peek
        case .expanded: return .expanded
        }
    }
}
