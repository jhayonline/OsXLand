import CoreGraphics

struct TabSwitch {
    let hiddenID: CGWindowID
    let shown: HyprWindow
    let keepsFrame: Bool
}

enum TabSwitchPairing {
    static let originTolerance: CGFloat = 4
    static let widthTolerance: CGFloat = 8
    static let heightTolerance: CGFloat = 32

    struct Leaver: Equatable {
        let windowID: CGWindowID
        let pid: pid_t
        let frames: [CGRect]
    }

    struct Arrival: Equatable {
        let windowID: CGWindowID
        let pid: pid_t
        let frame: CGRect?
    }

    static func isUnsized(_ frame: CGRect?) -> Bool {
        guard let frame, !frame.isNull else { return true }
        return frame.width < 2 || frame.height < 2
    }

    static func sharesSlot(_ frame: CGRect?, with reference: CGRect) -> Bool {
        guard let frame, !isUnsized(frame), !isUnsized(reference) else { return false }
        return abs(frame.minX - reference.minX) <= originTolerance
            && abs(frame.minY - reference.minY) <= originTolerance
            && abs(frame.width - reference.width) <= widthTolerance
            && abs(frame.height - reference.height) <= heightTolerance
    }

    static func stands(_ frame: CGRect?, inPlaceOf leaver: Leaver) -> Bool {
        leaver.frames.contains { sharesSlot(frame, with: $0) }
    }

    static func keepsFrame(_ frame: CGRect?, of leaver: Leaver) -> Bool {
        guard let frame else { return false }
        return leaver.frames.contains {
            abs(frame.minX - $0.minX) <= 1 && abs(frame.minY - $0.minY) <= 1
                && abs(frame.width - $0.width) <= 1 && abs(frame.height - $0.height) <= 1
        }
    }

    static func pairs(leavers: [Leaver], arrivals: [Arrival]) -> [CGWindowID: CGWindowID] {
        func matches(_ leaver: Leaver, _ arrival: Arrival) -> Bool {
            leaver.pid == arrival.pid && leaver.windowID != arrival.windowID
                && stands(arrival.frame, inPlaceOf: leaver)
        }
        var result: [CGWindowID: CGWindowID] = [:]
        for leaver in leavers {
            let candidates = arrivals.filter { matches(leaver, $0) }
            guard candidates.count == 1, let arrival = candidates.first,
                  leavers.filter({ matches($0, arrival) }).count == 1 else { continue }
            result[leaver.windowID] = arrival.windowID
        }
        return result
    }
}
