// Where the notch surface sits on one screen and how big each of its
// presentations is. Pure: it reads plain measurements, not an NSScreen, so
// tests can describe any screen.

import CoreGraphics

/// The surface's resting place on one screen, in AppKit screen coordinates
/// (origin at the bottom-left of the primary display, y up).
struct NotchGeometry: Equatable {
    enum Kind: Equatable {
        /// A MacBook display with a camera housing: the surface grows out of it.
        case hardware
        /// Any other display: a small pill drawn inside the menu bar.
        case pill
    }

    /// What `measure` needs from a screen.
    struct ScreenMetrics: Equatable {
        var frame: CGRect
        var visibleFrame: CGRect
        /// `NSScreen.safeAreaInsets.top`: the housing's height, 0 without one
        var safeAreaTop: CGFloat
        /// widths of `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, the
        /// usable menu bar either side of the housing
        var auxiliaryLeftWidth: CGFloat?
        var auxiliaryRightWidth: CGFloat?
    }

    let kind: Kind
    /// The resting body: exactly the housing, or the pill.
    let rest: CGRect
    /// The y the surface hangs from: the screen top for the housing, the
    /// pill's top otherwise.
    let topY: CGFloat
    let menuBarHeight: CGFloat

    static let pillWidth: CGFloat = 112
    static let pillInset: CGFloat = 3
    static let defaultMenuBarHeight: CGFloat = 24

    static func measure(_ screen: ScreenMetrics) -> NotchGeometry {
        let reportedMenuBar = screen.frame.maxY - screen.visibleFrame.maxY
        // an auto-hidden menu bar reports 0: size the pill as if it showed
        let menuBar = reportedMenuBar > 4 ? reportedMenuBar : defaultMenuBarHeight

        if screen.safeAreaTop > 0,
           let left = screen.auxiliaryLeftWidth, let right = screen.auxiliaryRightWidth {
            let width = screen.frame.width - left - right
            if width > 20 {
                let rect = CGRect(x: screen.frame.minX + left,
                                  y: screen.frame.maxY - screen.safeAreaTop,
                                  width: width, height: screen.safeAreaTop)
                return NotchGeometry(kind: .hardware, rest: rect, topY: screen.frame.maxY,
                                     menuBarHeight: max(menuBar, screen.safeAreaTop))
            }
        }

        let height = min(max(menuBar - 2 * pillInset, 16), 28)
        let top = screen.frame.maxY - pillInset
        let rect = CGRect(x: screen.frame.midX - pillWidth / 2, y: top - height,
                          width: pillWidth, height: height)
        return NotchGeometry(kind: .pill, rest: rect, topY: top, menuBarHeight: menuBar)
    }
}

/// The ways the surface can look.
enum NotchPresentation: Equatable {
    /// the bare housing, or nothing on a pill screen
    case rest
    /// the housing with a workspace number on the left and an app icon on the right
    case compact
    /// compact plus a strip of workspace dots, shown briefly after a switch
    case peek
    /// the workspace switcher
    case expanded
    /// a new screenshot with its actions
    case capture
}

/// Body sizes and corner shapes for each presentation. The body is the part
/// below the menu bar line; the drawn shape adds `topFlare` either side on
/// the housing so it melts into the menu bar.
struct NotchLayout: Equatable {
    let geometry: NotchGeometry

    /// width of each side area next to the housing in compact
    var earWidth: CGFloat { geometry.kind == .hardware ? 38 : 26 }
    /// the concave curve joining the body to the menu bar; 0 on a pill
    var topFlare: CGFloat { geometry.kind == .hardware ? 6 : 0 }
    static let peekStripHeight: CGFloat = 26
    static let expandedExtraHeight: CGFloat = 96
    static let expandedMinWidth: CGFloat = 420
    static let captureExtraHeight: CGFloat = 132
    static let captureMinWidth: CGFloat = 480

    func bodySize(_ presentation: NotchPresentation) -> CGSize {
        let rest = geometry.rest.size
        let compactWidth = rest.width + 2 * earWidth
        switch presentation {
        case .rest:
            return rest
        case .compact:
            return CGSize(width: compactWidth, height: rest.height)
        case .peek:
            return CGSize(width: max(compactWidth, 280), height: rest.height + Self.peekStripHeight)
        case .expanded:
            return CGSize(width: max(rest.width + 240, Self.expandedMinWidth),
                          height: rest.height + Self.expandedExtraHeight)
        case .capture:
            return CGSize(width: max(rest.width + 300, Self.captureMinWidth),
                          height: rest.height + Self.captureExtraHeight)
        }
    }

    func bottomRadius(_ presentation: NotchPresentation) -> CGFloat {
        let size = bodySize(presentation)
        switch geometry.kind {
        case .hardware:
            return presentation == .rest || presentation == .compact ? min(10, size.height / 3)
                : presentation == .capture ? 26 : 22
        case .pill:
            return presentation == .rest || presentation == .compact ? size.height / 2
                : presentation == .capture ? 22 : 18
        }
    }

    /// The drawn shape's rect for `presentation`, flare included, in screen
    /// coordinates: centred on the resting body, hanging from `topY`.
    func shapeFrame(_ presentation: NotchPresentation) -> CGRect {
        let body = bodySize(presentation)
        let width = body.width + 2 * topFlare
        return CGRect(x: geometry.rest.midX - width / 2, y: geometry.topY - body.height,
                      width: width, height: body.height)
    }

    /// The panel: big enough for the largest presentation plus room for its
    /// shadow, so it never resizes while the shape animates.
    func panelFrame() -> CGRect {
        let open = [shapeFrame(.expanded), shapeFrame(.capture)]
        let margin: CGFloat = 24
        let width = open.map(\.width).max()! + 2 * margin
        let height = open.map(\.height).max()! + margin
        return CGRect(x: geometry.rest.midX - width / 2, y: geometry.topY - height,
                      width: width, height: geometry.kind == .hardware ? height : height + NotchGeometry.pillInset)
    }

    /// Where the pointer counts as over the surface: the drawn shape, a
    /// little larger so its edge is easy to reach. Up to the screen top on
    /// a pill so the menu bar gap above it counts too.
    func hitFrame(_ presentation: NotchPresentation) -> CGRect {
        var frame = shapeFrame(presentation).insetBy(dx: -4, dy: -4)
        if geometry.kind == .pill {
            frame.size.height += NotchGeometry.pillInset
        }
        return frame
    }
}
