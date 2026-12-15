import Foundation
import AppKit

enum CoordinateSpace {
    static func nsRect(fromCG rect: CGRect, primaryHeight: CGFloat) -> NSRect {
        NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

extension CGRect {
    func isSubstantiallyVisible(on screenRect: CGRect, threshold: CGFloat = 0.25) -> Bool {
        let overlap = intersection(screenRect)
        guard !overlap.isNull else { return false }
        let area = width * height
        guard area > 0 else { return false }
        return (overlap.width * overlap.height) / area > threshold
    }

    func clamped(into bounds: CGRect) -> CGRect {
        let width = min(self.width, bounds.width)
        let height = min(self.height, bounds.height)
        let x = max(bounds.minX, min(minX, bounds.maxX - width))
        let y = max(bounds.minY, min(minY, bounds.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
