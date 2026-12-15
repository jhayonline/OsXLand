import AppKit
import SwiftUI

struct ColorPickerRow: View {
    let label: String
    let isCustom: Bool
    let onReset: () -> Void
    @Binding var color: Color
    var defaultLabel: String? = nil
    var accessibilityTitle: String = ""

    @State private var panelOwner = UUID()
    @State private var swatchView = SwatchViewHolder()

    var body: some View {
        HStack(spacing: 6) {
            if !label.isEmpty {
                Text(label)
                Spacer()
            }
            if isCustom {
                Button("Default", action: onReset)
                    .buttonStyle(.settings)
            } else if let defaultLabel {
                Text(defaultLabel)
                    .font(.hyprMonoXs)
                    .foregroundStyle(Color.settingsTextFaint)
            }
            Button(action: openPanel) { swatch }
                .buttonStyle(SwatchButtonStyle())
                .background(SwatchViewReader(holder: swatchView))
                .accessibilityLabel((label.isEmpty ? accessibilityTitle : label) + " color")
                .accessibilityValue(NSColor(color).hexString)
                .onDisappear { ColorPanelRouter.shared.release(panelOwner) }
        }
    }

    private var swatch: some View {
        RoundedRectangle(cornerRadius: HyprRadius.sm + 1, style: .continuous)
            .fill(color)
            .frame(width: 38, height: 20)
            .overlay(
                RoundedRectangle(cornerRadius: HyprRadius.sm + 1, style: .continuous)
                    .strokeBorder(Color.settingsHairline, lineWidth: 1)
            )
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                    .fill(Color.settingsRaised)
            )
            .contentShape(Rectangle())
    }

    private func openPanel() {
        let binding = $color
        ColorPanelRouter.shared.open(for: panelOwner, color: NSColor(color), anchor: swatchView.anchor) {
            binding.wrappedValue = Color(nsColor: $0)
        }
    }
}

private final class SwatchViewHolder {
    weak var view: NSView?

    var anchor: ColorPanelRouter.Anchor? {
        guard let view, let window = view.window else { return nil }
        return .init(window: window, swatch: window.convertToScreen(view.convert(view.bounds, to: nil)))
    }
}

private struct SwatchViewReader: NSViewRepresentable {
    let holder: SwatchViewHolder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        holder.view = nsView
    }
}

private struct SwatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(HyprMotion.snap, value: configuration.isPressed)
    }
}

@MainActor
final class ColorPanelRouter: NSObject {
    static let shared = ColorPanelRouter(panel: { NSColorPanel.shared })

    struct Anchor {
        let window: NSWindow
        let swatch: NSRect
    }

    private let panel: () -> NSPanel?
    private(set) var owner: UUID?
    private var onChange: ((NSColor) -> Void)?
    private var saved: (hidesOnDeactivate: Bool, isFloatingPanel: Bool, level: NSWindow.Level)?
    private var placed: (frame: NSRect, offset: NSPoint)?

    init(panel: @escaping () -> NSPanel?) {
        self.panel = panel
    }

    func open(for id: UUID, color: NSColor, anchor: Anchor? = nil,
              onChange: @escaping (NSColor) -> Void) {
        claim(id, onChange: onChange)
        guard let panel = panel() else { return }
        if let colors = panel as? NSColorPanel {
            colors.setTarget(nil)
            colors.setAction(nil)
            colors.showsAlpha = false
            colors.isContinuous = true
            colors.color = color
            colors.setTarget(self)
            colors.setAction(#selector(panelChanged(_:)))
        }
        if let anchor {
            place(panel, beside: anchor)
            attach(panel, to: anchor.window)
        }
        panel.orderFront(nil)
    }

    func claim(_ id: UUID, onChange: @escaping (NSColor) -> Void) {
        owner = id
        self.onChange = onChange
    }

    func release(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        onChange = nil
        guard let panel = panel() else { return }
        if let colors = panel as? NSColorPanel {
            colors.setTarget(nil)
            colors.setAction(nil)
        }
        panel.orderOut(nil)
        detach(panel)
    }

    func deliver(_ color: NSColor) {
        onChange?(color)
    }

    func attach(_ panel: NSPanel, to window: NSWindow) {
        if saved == nil {
            saved = (panel.hidesOnDeactivate, panel.isFloatingPanel, panel.level)
        }
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.isFloatingPanel = false
        panel.level = window.level
        panel.hidesOnDeactivate = false
    }

    func detach(_ panel: NSPanel) {
        panel.parent?.removeChildWindow(panel)
        guard let saved else { return }
        self.saved = nil
        panel.isFloatingPanel = saved.isFloatingPanel
        panel.level = saved.level
        panel.hidesOnDeactivate = saved.hidesOnDeactivate
    }

    private func place(_ panel: NSPanel, beside anchor: Anchor) {
        let window = anchor.window.frame
        if let placed, Self.userMoved(panel: panel.frame, window: window, placed: placed) { return }
        guard let visible = anchor.window.screen?.visibleFrame else { return }
        let frame = Self.besideFrame(panel: panel.frame.size, window: window,
                                     swatch: anchor.swatch, visible: visible)
        panel.setFrame(frame, display: false)
        placed = (frame, NSPoint(x: frame.minX - window.minX, y: frame.minY - window.minY))
    }

    nonisolated static func userMoved(panel: NSRect, window: NSRect,
                          placed: (frame: NSRect, offset: NSPoint)) -> Bool {
        let offset = NSPoint(x: panel.minX - window.minX, y: panel.minY - window.minY)
        return panel.origin != placed.frame.origin && offset != placed.offset
    }

    nonisolated static func besideFrame(panel size: NSSize, window: NSRect, swatch: NSRect,
                            visible: NSRect) -> NSRect {
        let x: CGFloat
        if window.maxX + size.width <= visible.maxX {
            x = window.maxX
        } else if window.minX - size.width >= visible.minX {
            x = window.minX - size.width
        } else {
            x = visible.maxX - size.width
        }
        let y = min(max(swatch.midY - size.height / 2, visible.minY), visible.maxY - size.height)
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    @objc private func panelChanged(_ sender: NSColorPanel) {
        deliver(sender.color)
    }
}
