import Cocoa

class DisplayManager {
    private(set) var screens: [NSScreen] = []

    private(set) var primaryScreenHeight: CGFloat = 0

    private let screenSource: () -> [NSScreen]
    var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    private var fingerprintUsableBounds: [String: CGRect] = [:]

    init(screenSource: @escaping () -> [NSScreen] = { NSScreen.screens }) {
        self.screenSource = screenSource
        refresh()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    @objc func refresh() {
        screens = screenSource()
        primaryScreenHeight = screens.first?.frame.height ?? 0
        hyprLog(.debug, .lifecycle, "displays: \(screens.count)")
        for (i, screen) in screens.enumerated() {
            let frame = screen.frame
            let visible = screen.visibleFrame
            let cg = cgRect(for: screen)
            hyprLog(.debug, .lifecycle, "  display \(i): frame=\(frame) visible=\(visible) cg=\(cg)")
        }
    }

    func refreshedFingerprint() -> String {
        refresh()
        var nextBounds: [String: CGRect] = [:]
        let fingerprint = screens.map { screen in
            let key = "\(screen.localizedName)@\(screen.frame)"
            let visible = screen.visibleFrame
            let prior = fingerprintUsableBounds[key]
            let slack = TilingConfig.rectComparisonSlackPx
            let unchanged = prior.map {
                abs($0.minX - visible.minX) <= slack && abs($0.minY - visible.minY) <= slack
                    && abs($0.maxX - visible.maxX) <= slack && abs($0.maxY - visible.maxY) <= slack
                    && abs($0.width - visible.width) <= slack
                    && abs($0.height - visible.height) <= slack
            } ?? false
            let stable = unchanged ? prior! : visible
            nextBounds[key] = stable
            return "\(key)/\(stable)"
        }.sorted().joined(separator: "|")
        fingerprintUsableBounds = nextBounds
        return fingerprint
    }

    func cgRect(for screen: NSScreen) -> CGRect {
        let visible = screen.visibleFrame
        let primaryH = primaryScreenHeight

        return CGRect(
            x: visible.origin.x,
            y: primaryH - visible.origin.y - visible.height,
            width: visible.width,
            height: visible.height
        )
    }

    func flippedY(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    func screenUnderCursor() -> NSScreen? {
        screen(at: flippedY(mouseLocation())) ?? screens.first
    }

    func cgFullRect(for screen: NSScreen) -> CGRect {
        let frame = screen.frame
        return CGRect(x: frame.minX, y: primaryScreenHeight - frame.maxY,
                      width: frame.width, height: frame.height)
    }

    func screen(at cgPoint: CGPoint) -> NSScreen? {
        let primaryH = primaryScreenHeight

        for screen in screens {
            let frame = screen.frame
            let cgFrame = CGRect(
                x: frame.origin.x,
                y: primaryH - frame.origin.y - frame.height,
                width: frame.width,
                height: frame.height
            )
            if cgFrame.contains(cgPoint) { return screen }
        }

        var best: NSScreen?
        var bestDist = CGFloat.infinity
        for screen in screens {
            let frame = screen.frame
            let cgFrame = CGRect(
                x: frame.origin.x,
                y: primaryH - frame.origin.y - frame.height,
                width: frame.width,
                height: frame.height
            )
            let dx = max(0, max(cgFrame.minX - cgPoint.x, cgPoint.x - cgFrame.maxX))
            let dy = max(0, max(cgFrame.minY - cgPoint.y, cgPoint.y - cgFrame.maxY))
            let dist = dx + dy
            if dist < bestDist {
                bestDist = dist
                best = screen
            }
        }
        return best ?? screens.first
    }

    func screen(containingMostOf frame: CGRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in screens {
            let overlap = frame.intersection(cgFullRect(for: screen))
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        return best ?? screen(at: frame.origin)
    }

    func screen(for window: HyprWindow) -> NSScreen? {
        guard let center = window.center else {
            guard let pos = window.position else { return nil }
            return screen(at: pos)
        }
        return screen(at: center)
    }

    func screen(forDisplayIndex index: Int) -> NSScreen? {
        guard index >= 0 && index < screens.count else { return nil }
        return screens[index]
    }

    var mainScreen: NSScreen? { NSScreen.main }
}
