import Cocoa

struct TeleportMove: Equatable {
    let windowID: CGWindowID
    let from: CGRect
    let to: CGRect
}

enum TeleportPlanner {
    static let minimumTravel: CGFloat = 4
    static let maximumMoves = 4

    static func animates(_ action: Action) -> Bool {
        switch action {
        case .focusDirection, .cycleWindowFocus, .swapDirection, .moveWindowToMonitor, .toggleSplit,
             .toggleMaximize, .toggleFloating:
            return true
        default:
            return false
        }
    }

    static func moves(originals: [CGWindowID: CGRect],
                      targets: [(CGWindowID, CGRect)],
                      sizeTolerance: CGFloat = TilingConfig.frameToleranceXPx) -> [TeleportMove] {
        let moves = targets.compactMap { id, to -> TeleportMove? in
            guard let from = originals[id] else { return nil }
            let shift = max(abs(from.minX - to.minX), abs(from.minY - to.minY))
            let resize = max(abs(from.width - to.width), abs(from.height - to.height))
            guard shift >= minimumTravel || resize > sizeTolerance else { return nil }
            return TeleportMove(windowID: id, from: from, to: to)
        }
        return moves.count > maximumMoves ? [] : moves
    }

    static func travel(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY))
    }

    static func sameScreen(_ a: CGRect, _ b: CGRect, screens: [CGRect], primaryHeight: CGFloat) -> Bool {
        func screen(_ cg: CGRect) -> Int? {
            let r = CoordinateSpace.nsRect(fromCG: cg, primaryHeight: primaryHeight)
            return screens.firstIndex { $0.contains(NSPoint(x: r.midX, y: r.midY)) }
        }
        let screenA = screen(a)
        return screenA != nil && screenA == screen(b)
    }
}

final class FocusGlide {
    static let swapDuration: TimeInterval = 0.14
    static let traversalDuration: TimeInterval = 0.10

    var primaryScreenHeight: CGFloat = 0
    weak var brackets: FocusBrackets?
    weak var border: FocusBorder?

    private(set) var isArmed = false
    private var isTraversal = false
    private var traversalHandedOut = false
    private var armedAt: CFTimeInterval = 0
    private var loggedStart = false
    private var action = ""

    func arm(for action: Action, enabled: Bool) -> Bool {
        mainThreadOnly()
        guard enabled, TeleportPlanner.animates(action),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        isArmed = true
        armedAt = CACurrentMediaTime()
        self.action = ActionDispatcher.discriminator(for: action)
        traversalHandedOut = false
        loggedStart = false
        switch action {
        case .focusDirection, .cycleWindowFocus: isTraversal = true
        default: isTraversal = false
        }
        return true
    }

    func disarm() {
        mainThreadOnly()
        isArmed = false
        isTraversal = false
    }

    func traversal(from: CGRect?, to: CGRect) -> TimeInterval? {
        guard isArmed, isTraversal, let from, sameScreen(from, to) else { return nil }
        traversalHandedOut = true
        return Self.traversalDuration
    }

    func startTraversal() {
        mainThreadOnly()
        guard traversalHandedOut else { return }
        traversalHandedOut = false
        CATransaction.flush()
        logStart()
    }

    private func logStart() {
        guard !loggedStart else { return }
        loggedStart = true
        hyprLog(.notice, .overlay, "glide: \(action) started +\(Int((CACurrentMediaTime() - armedAt) * 1000))ms after press")
    }

    func willWrite(_ moves: [TeleportMove]) {
        mainThreadOnly()
        guard isArmed, !isTraversal, !moves.isEmpty else { return }
        var glided = false
        if let brackets, brackets.isVisible,
           let move = moves.first(where: { $0.windowID == brackets.trackedWindowID }) {
            glided = (sameScreen(move.from, move.to)
                ? brackets.glide(from: move.from, to: move.to, duration: Self.swapDuration)
                : brackets.arrive(at: move.to)) || glided
        }
        if let border, let id = border.trackedWindowID,
           let move = moves.first(where: { $0.windowID == id }) {
            glided = (sameScreen(move.from, move.to)
                ? border.glide(from: move.from, to: move.to, duration: Self.swapDuration)
                : border.arrive(at: move.to)) || glided
        }
        if glided {
            CATransaction.flush()
            logStart()
        }
    }

    private func sameScreen(_ a: CGRect, _ b: CGRect) -> Bool {
        TeleportPlanner.sameScreen(a, b, screens: NSScreen.screens.map(\.frame),
                                   primaryHeight: primaryScreenHeight)
    }
}
