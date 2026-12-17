import CoreGraphics

struct NotchGeometry: Equatable {
    enum Kind: Equatable {
        case hardware
        case pill
    }

    struct ScreenMetrics: Equatable {
        var frame: CGRect
        var visibleFrame: CGRect
        var safeAreaTop: CGFloat
        var auxiliaryLeftWidth: CGFloat?
        var auxiliaryRightWidth: CGFloat?
    }

    let kind: Kind
    let rest: CGRect
    let topY: CGFloat
    let menuBarHeight: CGFloat

    static let pillWidth: CGFloat = 112
    static let pillInset: CGFloat = 3
    static let defaultMenuBarHeight: CGFloat = 24

    static func measure(_ screen: ScreenMetrics) -> NotchGeometry {
        let reportedMenuBar = screen.frame.maxY - screen.visibleFrame.maxY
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

enum NotchPresentation: Equatable {
    case rest
    case compact
    case peek
    case expanded
    case capture
    case drop
    case hud
    case notice
    case onboarding
}

struct NotchLayout: Equatable {
    var geometry: NotchGeometry
    var shelf = true
    var dropTargets = 1
    var wideEars = false

    var earWidth: CGFloat { geometry.kind == .hardware && wideEars ? 38 : 26 }
    var topFlare: CGFloat { geometry.kind == .hardware ? 6 : 0 }
    static let peekStripHeight: CGFloat = 26
    static let expandedExtraHeight: CGFloat = 136
    static let expandedMinWidth: CGFloat = 680
    static let captureExtraHeight: CGFloat = 132
    static let captureMinWidth: CGFloat = 480
    static let dropExtraHeight: CGFloat = 104
    static let dropMinWidth: CGFloat = 400
    static let noticeExtraHeight: CGFloat = 84
    static let noticeMinWidth: CGFloat = 660
    static let shelfHeight: CGFloat = 58
    static let onboardingExtraHeight: CGFloat = 150
    static let onboardingMinWidth: CGFloat = 600

    var hudEarWidth: CGFloat { geometry.kind == .hardware ? 112 : 84 }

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
                          height: rest.height + Self.expandedExtraHeight + (shelf ? Self.shelfHeight : 0))
        case .capture:
            return CGSize(width: max(rest.width + 300, Self.captureMinWidth),
                          height: rest.height + Self.captureExtraHeight)
        case .drop:
            return CGSize(width: max(rest.width + 220, dropTargets > 1 ? Self.dropMinWidth * 1.6 : Self.dropMinWidth),
                          height: rest.height + Self.dropExtraHeight)
        case .hud:
            return CGSize(width: rest.width + 2 * hudEarWidth, height: rest.height)
        case .notice:
            return CGSize(width: max(rest.width + 260, Self.noticeMinWidth),
                          height: rest.height + Self.noticeExtraHeight)
        case .onboarding:
            return CGSize(width: max(rest.width + 300, Self.onboardingMinWidth),
                          height: rest.height + Self.onboardingExtraHeight)
        }
    }

    func bottomRadius(_ presentation: NotchPresentation) -> CGFloat {
        let size = bodySize(presentation)
        switch geometry.kind {
        case .hardware:
            return presentation == .rest || presentation == .compact || presentation == .hud ? min(10, size.height / 3)
                : presentation == .capture || presentation == .drop ? 26 : 22
        case .pill:
            return presentation == .rest || presentation == .compact || presentation == .hud ? size.height / 2
                : presentation == .capture || presentation == .drop ? 22 : 18
        }
    }

    func shapeFrame(_ presentation: NotchPresentation) -> CGRect {
        let body = bodySize(presentation)
        let width = body.width + 2 * topFlare
        return CGRect(x: geometry.rest.midX - width / 2, y: geometry.topY - body.height,
                      width: width, height: body.height)
    }

    func panelFrame() -> CGRect {
        var full = self
        full.shelf = true
        full.dropTargets = 2
        let open = [full.shapeFrame(.expanded), shapeFrame(.capture), full.shapeFrame(.drop), shapeFrame(.notice),
                    shapeFrame(.onboarding)]
        let margin: CGFloat = 24
        let width = open.map(\.width).max()! + 2 * margin
        let height = open.map(\.height).max()! + margin
        return CGRect(x: geometry.rest.midX - width / 2, y: geometry.topY - height,
                      width: width, height: geometry.kind == .hardware ? height : height + NotchGeometry.pillInset)
    }

    func hitFrame(_ presentation: NotchPresentation) -> CGRect {
        var frame = shapeFrame(presentation).insetBy(dx: -4, dy: -4)
        if geometry.kind == .pill {
            frame.size.height += NotchGeometry.pillInset
        }
        return frame
    }
}
