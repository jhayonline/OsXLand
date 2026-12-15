import CoreGraphics
import Foundation

struct SwipePicker {
    enum Event: Equatable {
        case open(Int)
        case select(Int)
        case commit(Int)
        case flick(Int)
        case cancel
    }

    enum Tuning {
        static let deadZone: Double = 0.04
        static let firstDetent: Double = 0.07
        static let detentSpacing: Double = 0.075
        static let hysteresis: Double = 0.18 * detentSpacing
        static let flickWindow: TimeInterval = 0.2
        static let settleSpeed: Double = 0.5
        static let settleTime: TimeInterval = 0.15
        static let revealSteps = 2
        static let slowSpeed: Double = 0.25
        static let fastSpeed: Double = 1.2
        static let maxGain: Double = 1.6
        static let speedSmoothing: TimeInterval = 0.05
        static let minFrameInterval: TimeInterval = 1.0 / 240
    }

    private struct Open {
        var position: Double
        var steps = 0
        var shown = 0
        var lastX: Double?
        var lastTime: TimeInterval
        var speed = 0.0
        let openedAt: TimeInterval
        var revealed = false
        var slowSince: TimeInterval?
    }

    private enum Phase {
        case idle
        case watching(start: CGPoint)
        case open(Open)
        case spent
    }

    private var phase = Phase.idle

    var isOpen: Bool {
        if case .open(let state) = phase { return state.revealed }
        return false
    }

    var isWaitingToReveal: Bool {
        if case .open(let state) = phase { return !state.revealed && state.lastX != nil }
        return false
    }

    mutating func feed(_ points: [CGPoint], at time: TimeInterval) -> Event? {
        guard !points.isEmpty else {
            defer { phase = .idle }
            guard case .open(let state) = phase else { return nil }
            if state.revealed { return .commit(state.shown) }
            return state.shown == 0 ? nil : .flick(state.shown)
        }
        if case .spent = phase { return nil }
        guard points.count <= 3 else {
            let wasOpen = isOpen
            phase = .spent
            return wasOpen ? .cancel : nil
        }
        guard points.count == 3 else {
            switch phase {
            case .open(var state):
                state.lastX = nil
                phase = .open(state)
            default:
                phase = .idle
            }
            return nil
        }
        let center = CGPoint(x: points.map(\.x).reduce(0, +) / 3,
                             y: points.map(\.y).reduce(0, +) / 3)
        switch phase {
        case .idle, .spent:
            phase = .watching(start: center)
            return nil
        case .watching(let start):
            let dx = Double(center.x - start.x), dy = Double(center.y - start.y)
            guard max(abs(dx), abs(dy)) >= Tuning.deadZone else { return nil }
            guard abs(dx) > abs(dy) else {
                phase = .spent
                return nil
            }
            phase = .open(Open(position: -dx, lastX: Double(center.x), lastTime: time, openedAt: time))
            return nil
        case .open(var state):
            let x = Double(center.x)
            guard let lastX = state.lastX else {
                state.lastX = x
                state.lastTime = time
                phase = .open(state)
                return nil
            }
            let travel = lastX - x
            let dt = max(time - state.lastTime, Tuning.minFrameInterval)
            state.speed += (1 - exp(-dt / Tuning.speedSmoothing)) * (abs(travel) / dt - state.speed)
            state.position += travel * (state.revealed ? Self.gain(speed: state.speed) : 1)
            state.steps = Self.steps(at: state.position, from: state.steps)
            state.lastX = x
            state.lastTime = time
            if state.speed < Tuning.settleSpeed {
                state.slowSince = state.slowSince ?? time
            } else {
                state.slowSince = nil
            }
            guard state.revealed else {
                state.shown = max(-1, min(1, state.steps))
                let outward = travel * state.position > 0
                guard Self.reveals(state, at: time, outward: outward) else {
                    phase = .open(state)
                    return nil
                }
                state.revealed = true
                state.shown = state.steps
                phase = .open(state)
                return .open(state.shown)
            }
            let changed = state.steps != state.shown
            state.shown = state.steps
            phase = .open(state)
            return changed ? .select(state.shown) : nil
        }
    }

    mutating func tick(at time: TimeInterval) -> Event? {
        guard case .open(var state) = phase, !state.revealed, state.lastX != nil,
              time - state.openedAt >= Tuning.flickWindow,
              time - state.lastTime >= Tuning.settleTime else { return nil }
        state.revealed = true
        state.shown = state.steps
        phase = .open(state)
        return .open(state.shown)
    }

    private static func reveals(_ state: Open, at time: TimeInterval, outward: Bool) -> Bool {
        guard time - state.openedAt >= Tuning.flickWindow else { return false }
        if outward, abs(state.steps) >= Tuning.revealSteps { return true }
        guard let slowSince = state.slowSince else { return false }
        return time - slowSince >= Tuning.settleTime
    }

    static func gain(speed: Double) -> Double {
        let t = max(0, min(1, (speed - Tuning.slowSpeed) / (Tuning.fastSpeed - Tuning.slowSpeed)))
        return 1 + (Tuning.maxGain - 1) * t * t * (3 - 2 * t)
    }

    static func boundary(_ k: Int) -> Double {
        Tuning.firstDetent + Double(k) * Tuning.detentSpacing
    }

    static func steps(at position: Double, from current: Int) -> Int {
        var s = current
        while true {
            let sign: Double = s >= 0 ? 1 : -1
            if s >= 0, position >= boundary(s) + Tuning.hysteresis { s += 1; continue }
            if s <= 0, position <= -(boundary(-s) + Tuning.hysteresis) { s -= 1; continue }
            if s != 0, sign * position <= boundary(abs(s) - 1) - Tuning.hysteresis {
                s -= Int(sign)
                continue
            }
            return s
        }
    }
}

enum SwipeDirection: String, Codable, CaseIterable {
    case natural
    case inverted

    var sign: Int { self == .natural ? 1 : -1 }
}

enum SwipeRing {
    static func target(ring: [Int], current: Int, steps: Int) -> Int {
        guard let index = ring.firstIndex(of: current) else { return current }
        let count = ring.count
        return ring[((index + steps) % count + count) % count]
    }
}
