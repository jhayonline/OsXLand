import Cocoa

struct FloaterDragFollow: Equatable {
    var carve: Bool
    var outline: Bool

    var arms: Bool { carve || outline }

    static func resolve(dimInactive: Bool, scratchpadVisible: Bool,
                        marks: FloaterMarkStyle) -> Self {
        Self(carve: dimInactive && !scratchpadVisible, outline: marks != .none)
    }
}

final class FloatingDimDragTracker {
    private struct State {
        let id: CGWindowID
        let readFrame: () -> CGRect?
        let startFrame: CGRect
        let baseline: CGRect
        let downPointCG: CGPoint
        var confirmed = false
    }

    private var drag: State?
    private let setCarve: (CGWindowID, CGRect) -> Void
    private let setLiveFrame: (CGWindowID, CGRect) -> Void
    private let clearCarve: () -> Void

    init(setCarve: @escaping (CGWindowID, CGRect) -> Void,
         setLiveFrame: @escaping (CGWindowID, CGRect) -> Void = { _, _ in },
         clearCarve: @escaping () -> Void) {
        self.setCarve = setCarve
        self.setLiveFrame = setLiveFrame
        self.clearCarve = clearCarve
    }

    var isArmed: Bool { drag != nil }

    func arm(id: CGWindowID, readFrame: @escaping () -> CGRect?,
             startFrame: CGRect, downPointCG: CGPoint) {
        drag = State(id: id, readFrame: readFrame, startFrame: startFrame,
                     baseline: readFrame() ?? startFrame, downPointCG: downPointCG)
    }

    func disarm() {
        drag = nil
    }

    func finish() {
        drag = nil
        clearCarve()
    }

    func update(cursorCG: CGPoint) {
        guard var drag else { return }
        let frame = drag.readFrame()

        if !drag.confirmed, let frame {
            let base = drag.baseline
            if abs(frame.width - base.width) > 2 || abs(frame.height - base.height) > 2
                || hypot(frame.minX - base.minX, frame.minY - base.minY) > 3 {
                drag.confirmed = true
            }
        }
        self.drag = drag
        guard drag.confirmed else { return }

        let liveRect = frame ?? drag.startFrame.offsetBy(dx: cursorCG.x - drag.downPointCG.x,
                                                         dy: cursorCG.y - drag.downPointCG.y)
        setCarve(drag.id, liveRect.insetBy(dx: -2, dy: -2))
        setLiveFrame(drag.id, liveRect)
    }
}
