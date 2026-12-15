import Cocoa

enum FloaterStandInMode: String, Equatable {
    case off
    case card
    case live

    static let debugLookKey = "floaterStandInLook"

    static func resolve(on: Bool, captureGranted: Bool, forcesCard: Bool = false) -> FloaterStandInMode {
        guard on else { return .off }
        return captureGranted && !forcesCard ? .live : .card
    }

    static let debugKeepRepairsKey = "floaterStandInKeepRepairs"

    static func debugKeepsRepairs(_ defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        return defaults.bool(forKey: debugKeepRepairsKey)
        #else
        return false
        #endif
    }

    static func debugForcesCard(_ defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        return defaults.string(forKey: debugLookKey)?.lowercased() == "card"
        #else
        return false
        #endif
    }
}

enum FloaterStandInPlan {
    static func covered(floaters: [CGWindowID: CGRect], tiles: [CGWindowID: CGRect],
                        in windows: [StackedWindow]) -> Set<CGWindowID> {
        let occluders = WindowStacking.occluders(ofFloaters: floaters, covers: tiles, in: windows)
        var result: Set<CGWindowID> = []
        for (id, covers) in occluders {
            guard let frame = floaters[id] else { continue }
            if covers.contains(where: { WindowStacking.overlaps($0, frame) }) { result.insert(id) }
        }
        return result
    }

    static func atRisk(floaters: [CGWindowID: CGRect], tiles: [CGWindowID: CGRect],
                       in windows: [StackedWindow]) -> Set<CGWindowID> {
        let onScreen = Set(windows.filter(\.isVisible).map(\.windowID))
        var result: Set<CGWindowID> = []
        for (id, frame) in floaters where onScreen.contains(id) {
            if tiles.contains(where: { $0.key != id && WindowStacking.overlaps($0.value, frame) }) {
                result.insert(id)
            }
        }
        return result
    }

    static func coveredByPress(at point: CGPoint, in windows: [StackedWindow],
                               floaters: [CGWindowID: CGRect], tiles: [CGWindowID: CGRect],
                               frontmostPID: pid_t?, ownPID: pid_t,
                               mouseTarget: ((CGPoint) -> CGWindowID)? = nil)
        -> (tile: CGWindowID, floaters: Set<CGWindowID>)? {
        guard case .window(let pressed) = WindowStacking.hitTest(
                point, in: windows, frontmostPID: frontmostPID, ownPID: ownPID,
                managedFloaters: Set(floaters.keys), mouseTarget: mouseTarget),
              let tileFrame = tiles[pressed],
              let tile = windows.first(where: { $0.windowID == pressed }) else { return nil }
        var result: Set<CGWindowID> = []
        for (id, frame) in floaters where id != pressed {
            guard let floater = windows.first(where: { $0.windowID == id }), floater.isVisible,
                  WindowStacking.overlaps(frame, tileFrame) else { continue }
            if floater.layer == 0
                || (floater.layer == WindowStacking.floatingLayer && floater.ownerPID != tile.ownerPID) {
                result.insert(id)
            }
        }
        return result.isEmpty ? nil : (pressed, result)
    }
}

struct ChromeCut: Equatable {
    let rect: CGRect
    let rounded: Bool
}

extension FloaterStandInPlan {
    static func floaterOrder(_ floaters: Set<CGWindowID>, in windows: [StackedWindow]) -> [CGWindowID] {
        var seen: Set<CGWindowID> = []
        return windows.compactMap { w in
            guard floaters.contains(w.windowID), w.isVisible, seen.insert(w.windowID).inserted else { return nil }
            return w.windowID
        }
    }

    static func chromeCuts(floaters: [CGWindowID: CGRect], tiles: [CGWindowID: CGRect],
                           standIns: Set<CGWindowID>, unsettled: Set<CGWindowID> = [],
                           reach: CGFloat = 0, in windows: [StackedWindow]) -> [CGWindowID: [ChromeCut]] {
        var depth: [CGWindowID: Int] = [:]
        for (index, window) in windows.enumerated() where depth[window.windowID] == nil {
            depth[window.windowID] = index
        }
        var result: [CGWindowID: [ChromeCut]] = [:]
        for (id, frame) in floaters {
            guard let mine = depth[id] else { continue }
            let area = frame.insetBy(dx: -reach, dy: -reach)
            var cuts: [(Int, ChromeCut)] = []
            if !standIns.contains(id) {
                for (tile, rect) in tiles where tile != id {
                    guard let d = depth[tile], d < mine, rect.intersects(area) else { continue }
                    cuts.append((d, ChromeCut(rect: rect, rounded: false)))
                }
            }
            for (other, rect) in floaters where other != id {
                guard let d = depth[other], rect.intersects(area) else { continue }
                let above = d < mine
                let swapping = (unsettled.contains(id) || unsettled.contains(other))
                    && !standIns.contains(id) && !standIns.contains(other)
                if above || swapping { cuts.append((d, ChromeCut(rect: rect, rounded: true))) }
            }
            if !cuts.isEmpty { result[id] = cuts.sorted { $0.0 < $1.0 }.map(\.1) }
        }
        return result
    }

    static func isAboveOverlappingFloaters(_ id: CGWindowID, floaters: [CGWindowID: CGRect],
                                           in windows: [StackedWindow]) -> Bool {
        guard let frame = floaters[id],
              let mine = windows.firstIndex(where: { $0.windowID == id }) else { return false }
        return !floaters.contains { other, rect in
            other != id && WindowStacking.overlaps(rect, frame)
                && (windows.firstIndex(where: { $0.windowID == other }).map { $0 < mine } ?? false)
        }
    }

    static func isCut(_ point: CGPoint, by cuts: [ChromeCut], cornerRadius: CGFloat) -> Bool {
        cuts.contains { cut in
            guard cut.rect.contains(point) else { return false }
            let r = min(cornerRadius, cut.rect.width / 2, cut.rect.height / 2)
            guard cut.rounded, r > 0 else { return true }
            return CGPath(roundedRect: cut.rect, cornerWidth: r, cornerHeight: r, transform: nil).contains(point)
        }
    }
}

enum StandInBlock: String, Equatable {
    case notFloating = "not a managed floater"
    case hidden = "hidden or closed"
    case offScreen = "not on screen"
    case excluded = "scratchpad member or pop-up"
}

extension FloaterStandInPlan {
    static func standInBlock(_ id: CGWindowID, floating: Set<CGWindowID>, hidden: Set<CGWindowID>,
                             excluded: Set<CGWindowID>, in windows: [StackedWindow]) -> StandInBlock? {
        guard floating.contains(id) else { return .notFloating }
        if excluded.contains(id) { return .excluded }
        if hidden.contains(id) { return .hidden }
        guard windows.contains(where: { $0.windowID == id && $0.isVisible && WindowStacking.isFloaterLayer($0.layer) })
        else { return .offScreen }
        return nil
    }

    static func revealPictures(kept: [CGWindowID: CGRect], revealed: Set<CGWindowID>,
                               floating: Set<CGWindowID>, hidden: Set<CGWindowID>, excluded: Set<CGWindowID>,
                               tileSlots: [CGRect], in windows: [StackedWindow])
        -> (show: Set<CGWindowID>, drop: [CGWindowID: StandInBlock]) {
        var show: Set<CGWindowID> = []
        var drop: [CGWindowID: StandInBlock] = [:]
        for (id, frame) in kept where revealed.contains(id) {
            if let block = standInBlock(id, floating: floating, hidden: hidden, excluded: excluded, in: windows) {
                drop[id] = block
            } else if tileSlots.contains(where: { WindowStacking.overlaps($0, frame) }) {
                show.insert(id)
            }
        }
        return (show, drop)
    }
}
