import Cocoa

class CursorManager {
    func warpToCenter(of window: HyprWindow) {
        guard let center = window.onScreenCenter else { return }
        warp(to: center)
    }

    func warp(to point: CGPoint) {
        mainThreadOnly()
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }
}
