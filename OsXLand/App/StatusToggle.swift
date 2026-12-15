import AppKit
import Combine

final class StatusToggle {
    private let item: NSStatusItem
    private let config: UserConfig
    private var observation: AnyCancellable?

    init(config: UserConfig) {
        self.config = config
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.setAccessibilityLabel("OsXLand")
        observation = config.$enabled.receive(on: RunLoop.main).sink { [weak self] on in self?.render(on) }
        render(config.enabled)
    }

    @objc private func toggle() {
        config.enabled.toggle()
        hyprLog(.notice, .lifecycle, "menu bar toggle: OsXLand \(config.enabled ? "on" : "off")")
    }

    private func render(_ on: Bool) {
        item.button?.image = Self.mark(on: on)
        item.button?.toolTip = on ? "OsXLand is on. Click to turn it off." : "OsXLand is off. Click to turn it on."
    }

    static func tiles(in rect: NSRect, gap: CGFloat) -> [NSRect] {
        let half = (rect.width - gap) / 2
        let left = NSRect(x: rect.minX, y: rect.minY, width: half, height: rect.height)
        let rightX = rect.minX + half + gap
        let quarter = (rect.height - gap) / 2
        let top = NSRect(x: rightX, y: rect.minY + quarter + gap, width: half, height: quarter)
        let bottom = NSRect(x: rightX, y: rect.minY, width: half, height: quarter)
        return [left, top, bottom]
    }

    static func mark(on: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { bounds in
            let frame = bounds.insetBy(dx: 2, dy: 2.5)
            NSColor.black.set()
            for tile in tiles(in: frame, gap: 1.6) {
                let path = NSBezierPath(roundedRect: on ? tile : tile.insetBy(dx: 0.6, dy: 0.6),
                                        xRadius: 1.6, yRadius: 1.6)
                if on {
                    path.fill()
                } else {
                    path.lineWidth = 1.2
                    path.stroke()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
