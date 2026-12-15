import SwiftUI
import AppKit
import Combine

extension Color {
    static let hyprBackground      = Color(nsColor: .windowBackgroundColor)
    static let hyprSurface         = Color(nsColor: .controlBackgroundColor)
    static let hyprSurfaceElevated = Color(nsColor: .underPageBackgroundColor)
    static let hyprSeparator      = Color(nsColor: .separatorColor)
    static let hyprTextPrimary     = Color(nsColor: .labelColor)
    static let hyprTextSecondary   = Color(nsColor: .secondaryLabelColor)
    static let hyprTextTertiary    = Color(nsColor: .tertiaryLabelColor)

    static let hyprCyan = Color(nsColor: .hyprCyan)
    static let hyprMagenta = Color(nsColor: .hyprMagenta)

    static let settingsBackground = Color(nsColor: .settingsNavy(dark: 0x0B1020, light: 0xF3F5FA))
    static let settingsSidebar    = Color(nsColor: .settingsNavy(dark: 0x0E1428, light: 0xE9EDF6))
    static let settingsSurface    = Color(nsColor: .settingsNavy(dark: 0x141B35, light: 0xFFFFFF))
    static let settingsRaised     = Color(nsColor: .settingsNavy(dark: 0x1C2546, light: 0xEEF1F8))
    static let settingsHairline   = Color(nsColor: .settingsNavy(dark: 0x283258, light: 0xD9DEEB))
    static let settingsText       = Color(nsColor: .settingsNavy(dark: 0xE8EBF7, light: 0x141A31))
    static let settingsTextMuted  = Color(nsColor: .settingsNavy(dark: 0x9AA3C7, light: 0x56607F))
    static let settingsTextFaint  = Color(nsColor: .settingsNavy(dark: 0x6A7398, light: 0x8A92AE))

    static var overlayPrimary: Color {
        UserConfig.shared.overlayAccentHex.flatMap(NSColor.fromHex).map { Color(nsColor: $0) } ?? .hyprCyan
    }
    static var overlaySecondary: Color {
        UserConfig.shared.overlayAccentHex.flatMap(NSColor.fromHex).map { Color(nsColor: $0) } ?? .hyprMagenta
    }
}

extension UserConfig {
    var resolvedFloatingColor: Color { Color(nsColor: resolvedFloatingBorderColor) }
}

extension NSColor {
    static let hyprCyan = NSColor(name: "hyprCyan") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0x56/255.0, green: 0xD8/255.0, blue: 0xF0/255.0, alpha: 1)
            : NSColor(red: 0x00/255.0, green: 0x7A/255.0, blue: 0xAA/255.0, alpha: 1)
    }

    static func settingsNavy(dark: UInt32, light: UInt32) -> NSColor {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    static let hyprMagenta = NSColor(name: "hyprMagenta") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0xE8/255.0, green: 0x4B/255.0, blue: 0xCB/255.0, alpha: 1)
            : NSColor(red: 0xB7/255.0, green: 0x22/255.0, blue: 0x8F/255.0, alpha: 1)
    }
}

enum HyprGlyph {
    static let floatingMarker = "○"
}

extension Font {
    static let hyprTitle    = Font.system(size: 17, weight: .semibold, design: .default)
    static let hyprSection  = Font.system(size: 12, weight: .semibold, design: .default)
    static let hyprBody     = Font.system(size: 13, weight: .regular,  design: .default)
    static let hyprCaption  = Font.system(size: 11, weight: .regular,  design: .default)
    static let hyprMonoSm   = Font.system(size: 11, weight: .medium,   design: .monospaced)
    static let hyprMonoXs   = Font.system(size: 10, weight: .medium,   design: .monospaced)
}

enum HyprSpacing {
    static let xs:  CGFloat = 4
    static let sm:  CGFloat = 8
    static let md:  CGFloat = 12
    static let lg:  CGFloat = 16
    static let xl:  CGFloat = 24
}

enum HyprRadius {
    static let sm: CGFloat = 4
    static let md: CGFloat = 6
    static let lg: CGFloat = 10
}

enum HyprMotion {
    static let snap     = Animation.easeOut(duration: 0.12)
    static let glide    = Animation.easeOut(duration: 0.20)
}

class OverlayHostingView<Content: View>: NSHostingView<Content> {
    private var appearanceSubscription: AnyCancellable?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        appearanceSubscription = UserConfig.shared.$overlayAppearance.sink { [weak self] mode in
            switch mode {
            case .system: self?.appearance = nil
            case .light: self?.appearance = NSAppearance(named: .aqua)
            case .dark: self?.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
}

final class ClickThroughPanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style,
                   backing: backingStoreType, defer: flag)
        sharingType = .none
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseEntered, .mouseExited, .cursorUpdate: return
        default: super.sendEvent(event)
        }
    }
}

struct OverlayPalette {
    let scheme: ColorScheme
    var isDark: Bool { scheme == .dark }
    var surface: Color { isDark ? .white.opacity(0.055) : .black.opacity(0.045) }
    var activeSurface: Color { isDark ? .white.opacity(0.10) : .black.opacity(0.08) }
    var preview: Color { isDark ? .black.opacity(0.22) : .white.opacity(0.4) }
    var separator: Color { isDark ? .white.opacity(0.14) : .black.opacity(0.12) }
}

enum OverlayGlassTint {
    static let hud: Double = 0.18
    static let card: Double = 0.28
}

extension View {
    func overlayCard(cornerRadius: CGFloat, glassTint: Double) -> some View {
        modifier(OverlayCard(cornerRadius: cornerRadius, glassTint: glassTint))
    }
}

private struct OverlayCard: ViewModifier {
    let cornerRadius: CGFloat
    let glassTint: Double

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !OverlayPreview.forcesGlassFallback {
            content.glassEffect(
                .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(glassTint)).interactive(),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.background(OverlayGlassBackground(cornerRadius: cornerRadius, tint: glassTint))
        }
        #else
        content.background(OverlayGlassBackground(cornerRadius: cornerRadius, tint: glassTint))
        #endif
    }
}

struct OverlayGlassBackground: View {
    let cornerRadius: CGFloat
    let tint: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
        let isDark = colorScheme == .dark
        return BehindWindowBlur(cornerRadius: cornerRadius)
            .overlay(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(tint)))
            .overlay(shape.strokeBorder(Color.white.opacity(isDark ? 0.16 : 0.55), lineWidth: 0.5))
            .background(OuterShadow(shape: shape, color: .black.opacity(isDark ? 0.32 : 0.14)))
    }
}

struct OuterShadow<S: Shape>: View {
    let shape: S
    let color: Color

    var body: some View {
        shape.fill(Color.black)
            .shadow(color: color, radius: 18, x: 0, y: 8)
            .mask {
                ZStack {
                    Rectangle().padding(-64)
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
    }
}

struct BehindWindowBlur: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.mask(cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    static func mask(_ radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
