import CoreGraphics

enum DwindleLayout {
    static func rects(count: Int, in bounds: CGRect, gap: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        if count == 1 { return [bounds] }

        let halfGap = gap / 2
        let horizontal = bounds.width >= bounds.height

        let first: CGRect
        let rest: CGRect

        if horizontal {
            let splitX = bounds.width * 0.5
            first = CGRect(x: bounds.minX, y: bounds.minY,
                           width: splitX - halfGap, height: bounds.height)
            rest = CGRect(x: bounds.minX + splitX + halfGap, y: bounds.minY,
                          width: bounds.width - splitX - halfGap, height: bounds.height)
        } else {
            let splitY = bounds.height * 0.5
            first = CGRect(x: bounds.minX, y: bounds.minY,
                           width: bounds.width, height: splitY - halfGap)
            rest = CGRect(x: bounds.minX, y: bounds.minY + splitY + halfGap,
                          width: bounds.width, height: bounds.height - splitY - halfGap)
        }

        return [first] + rects(count: count - 1, in: rest, gap: gap)
    }

    static func fitSize(in container: CGSize, aspect: CGFloat) -> CGSize {
        let maxW = container.width - 16
        let maxH = container.height - 8
        let w = min(maxW, maxH * aspect)
        let h = w / aspect
        return CGSize(width: w, height: h)
    }
}
