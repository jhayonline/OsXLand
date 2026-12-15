import Cocoa

struct TiledDriftReading {
    let windowID: CGWindowID
    let workspace: Int
    let screen: NSScreen
    let actual: CGRect
    let intended: CGRect
    var isFullScreen: () -> Bool = { false }
}

enum TiledDriftDecision: Equatable {
    case reapply(workspace: Int, screen: NSScreen, windowID: CGWindowID)
    case abandon(workspace: Int, screen: NSScreen, windowID: CGWindowID)
}

final class TiledDriftMonitor {
    static let positionTolerance: CGFloat = 1
    static let sizeTolerance: CGFloat = 20

    var recurrenceWindow: TimeInterval = 5

    var now: () -> Date = Date.init
    var isSuspended: () -> Bool = { false }

    private enum State {
        case seen(CGRect)
        case reapplied(Date)
        case recurred(Date, CGRect)
        case abandoned
    }

    private var states: [CGWindowID: State] = [:]
    private var fullScreenIDs: Set<CGWindowID> = []

    func forget(_ windowID: CGWindowID) { states.removeValue(forKey: windowID) }

    func reset() {
        states.removeAll()
        fullScreenIDs.removeAll()
    }

    func note(_ readings: [TiledDriftReading]) -> [TiledDriftDecision] {
        guard !isSuspended() else { return [] }
        var decisions: [TiledDriftDecision] = []
        var reapplied: Set<Int> = []
        var present: Set<CGWindowID> = []

        for reading in readings.sorted(by: { $0.windowID < $1.windowID }) {
            present.insert(reading.windowID)
            guard Self.drifted(reading) else {
                states.removeValue(forKey: reading.windowID)
                fullScreenIDs.remove(reading.windowID)
                continue
            }
            if reading.isFullScreen() {
                states.removeValue(forKey: reading.windowID)
                if fullScreenIDs.insert(reading.windowID).inserted {
                    hyprLog(.notice, .tiling, "tiled drift: \(reading.windowID) ws\(reading.workspace)"
                            + " is in native full screen — left alone, its tile kept")
                }
                continue
            }
            fullScreenIDs.remove(reading.windowID)
            switch states[reading.windowID] {
            case nil:
                states[reading.windowID] = .seen(reading.actual)
            case let .seen(previous):
                guard Self.settled(previous, reading.actual) else {
                    states[reading.windowID] = .seen(reading.actual)
                    continue
                }
                states[reading.windowID] = .reapplied(now())
                guard reapplied.insert(reading.workspace).inserted else { continue }
                hyprLog(.notice, .tiling, "tiled drift: \(reading.windowID) ws\(reading.workspace)"
                        + " actual=\(Self.text(reading.actual)) intended=\(Self.text(reading.intended))"
                        + " — re-applying the layout once")
                decisions.append(.reapply(workspace: reading.workspace, screen: reading.screen,
                                          windowID: reading.windowID))
            case let .reapplied(at):
                guard now().timeIntervalSince(at) <= recurrenceWindow else {
                    states[reading.windowID] = .seen(reading.actual)
                    continue
                }
                states[reading.windowID] = .recurred(at, reading.actual)
            case let .recurred(at, previous):
                guard now().timeIntervalSince(at) <= recurrenceWindow else {
                    states[reading.windowID] = .seen(reading.actual)
                    continue
                }
                guard Self.settled(previous, reading.actual) else {
                    states[reading.windowID] = .recurred(at, reading.actual)
                    continue
                }
                states[reading.windowID] = .abandoned
                hyprLog(.notice, .tiling, "tiled drift: \(reading.windowID) ws\(reading.workspace)"
                        + " took its frame back after the re-apply — leaving ws\(reading.workspace)"
                        + " unverified rather than fighting the app")
                decisions.append(.abandon(workspace: reading.workspace, screen: reading.screen,
                                          windowID: reading.windowID))
            case .abandoned:
                continue
            }
        }

        states = states.filter { present.contains($0.key) }
        fullScreenIDs.formIntersection(present)
        return decisions
    }

    private static func drifted(_ reading: TiledDriftReading) -> Bool {
        let actual = reading.actual
        let intended = reading.intended
        return abs(actual.minX - intended.minX) > positionTolerance
            || abs(actual.minY - intended.minY) > positionTolerance
            || abs(actual.width - intended.width) > sizeTolerance
            || abs(actual.height - intended.height) > sizeTolerance
    }

    private static func settled(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) <= positionTolerance
            && abs(first.minY - second.minY) <= positionTolerance
            && abs(first.width - second.width) <= positionTolerance
            && abs(first.height - second.height) <= positionTolerance
    }

    private static func text(_ rect: CGRect) -> String {
        String(format: "(%g,%g,%g,%g)", Double(rect.minX), Double(rect.minY),
               Double(rect.width), Double(rect.height))
    }
}
