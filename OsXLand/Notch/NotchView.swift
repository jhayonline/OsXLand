// The notch's SwiftUI side: the black shape and what is drawn inside it.
// It only reads `NotchViewModel`; the surface decides what to show.

import AppKit
import SwiftUI

/// What the surface hands its view.
final class NotchViewModel: ObservableObject {
    @Published var layout: NotchLayout
    @Published var presentation: NotchPresentation = .rest
    @Published var content: NotchContent?
    /// a workspace button in the switcher was pressed
    var onSelectWorkspace: (Int) -> Void = { _ in }

    /// When the screenshot card started counting down, and for how long.
    struct Countdown: Equatable {
        var start: Date
        var duration: TimeInterval
    }

    /// screenshots on show, newest first
    @Published var captures: [NotchCapture] = []
    /// nil while the pointer holds the card open
    @Published var captureCountdown: Countdown?
    /// goes up once per screenshot, to fire the shutter flash
    @Published var flash = 0
    var onCaptureAction: (NotchCaptureAction, NotchCapture) -> Void = { _, _ in }

    init(layout: NotchLayout) {
        self.layout = layout
    }
}

/// The housing shape: a body with rounded bottom corners whose top edge
/// curves outward into the menu bar, so it reads as part of the bezel.
/// With no flare it is a plain rounded pill.
struct NotchShape: Shape {
    var flare: CGFloat
    var bottomRadius: CGFloat
    var isPill: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(flare, bottomRadius) }
        set { flare = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        if isPill {
            let radius = min(bottomRadius, rect.height / 2, rect.width / 2)
            return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        }
        let f = max(0, min(flare, rect.width / 4, rect.height / 2))
        let bodyLeft = rect.minX + f, bodyRight = rect.maxX - f
        let r = max(0, min(bottomRadius, (bodyRight - bodyLeft) / 2, rect.height - f))

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        // the outward curve into the menu bar on the right
        p.addArc(tangent1End: CGPoint(x: bodyRight, y: rect.minY),
                 tangent2End: CGPoint(x: bodyRight, y: rect.maxY), radius: f)
        p.addArc(tangent1End: CGPoint(x: bodyRight, y: rect.maxY),
                 tangent2End: CGPoint(x: bodyLeft, y: rect.maxY), radius: r)
        p.addArc(tangent1End: CGPoint(x: bodyLeft, y: rect.maxY),
                 tangent2End: CGPoint(x: bodyLeft, y: rect.minY), radius: r)
        // and on the left
        p.addArc(tangent1End: CGPoint(x: bodyLeft, y: rect.minY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: f)
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @ObservedObject var model: NotchViewModel

    static let morph = Animation.spring(response: 0.36, dampingFraction: 0.82)
    /// a screenshot drops open with a little bounce
    static let drop = Animation.spring(response: 0.48, dampingFraction: 0.68)

    @State private var shutter: Double = 0

    private var layout: NotchLayout { model.layout }
    private var isPill: Bool { layout.geometry.kind == .pill }

    var body: some View {
        let panel = layout.panelFrame()
        let shape = layout.shapeFrame(model.presentation)
        let body = layout.bodySize(model.presentation)

        ZStack(alignment: .top) {
            NotchShape(flare: layout.topFlare, bottomRadius: layout.bottomRadius(model.presentation), isPill: isPill)
                .fill(Color.black)
                .shadow(color: .black.opacity(isOpen ? 0.35 : 0), radius: 14, y: 6)
                .frame(width: shape.width, height: shape.height)
            // the shutter: a white flash across the whole shape
            NotchShape(flare: layout.topFlare, bottomRadius: layout.bottomRadius(model.presentation), isPill: isPill)
                .fill(Color.white)
                .opacity(shutter)
                .frame(width: shape.width, height: shape.height)
                .allowsHitTesting(false)

            content
                .frame(width: body.width, height: body.height, alignment: .top)
                .clipped()
        }
        .frame(width: shape.width, height: shape.height, alignment: .top)
        // panel space: y grows down from the panel's top edge
        .position(x: shape.midX - panel.minX, y: panel.maxY - shape.midY)
        .frame(width: panel.width, height: panel.height)
        .animation(model.presentation == .capture ? Self.drop : Self.morph, value: model.presentation)
        .animation(Self.morph, value: model.content)
        .environment(\.colorScheme, .dark)
        .onChange(of: model.flash) { _ in
            shutter = 0.85
            withAnimation(.easeOut(duration: 0.5)) { shutter = 0 }
        }
    }

    private var isOpen: Bool { model.presentation == .expanded || model.presentation == .capture }

    @ViewBuilder
    private var content: some View {
        if model.presentation == .capture, !model.captures.isEmpty {
            VStack(spacing: 0) {
                captureRow
                    .frame(height: layout.geometry.rest.height)
                NotchCaptureCard(captures: model.captures, countdown: model.captureCountdown,
                                 onAction: model.onCaptureAction)
                    .transition(.opacity)
            }
        } else if let content = model.content, model.presentation != .rest {
            VStack(spacing: 0) {
                topRow(content)
                    .frame(height: layout.geometry.rest.height)
                switch model.presentation {
                case .peek:
                    WorkspaceStrip(slots: content.stripSlots)
                        .frame(height: NotchLayout.peekStripHeight)
                        .transition(.opacity)
                case .expanded:
                    WorkspaceSwitcher(content: content, onSelect: model.onSelectWorkspace)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                case .rest, .compact, .capture:
                    EmptyView()
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// The row level with the housing while a screenshot shows: a viewfinder
    /// on the left, how many are stacked on the right.
    private var captureRow: some View {
        HStack(spacing: 0) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: layout.earWidth + 14)
            if isPill {
                Text("Screenshot")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: layout.geometry.rest.width)
            }
            Text(model.captures.count > 1 ? "\(model.captures.count)" : "")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.7))
                .contentTransition(.numericText())
                .frame(width: layout.earWidth + 14)
        }
        .padding(.horizontal, 12)
    }

    /// The row level with the housing: the workspace on the left, the app on
    /// the right, the camera in between. A pill has no camera, so the
    /// workspace name goes in the middle.
    private func topRow(_ content: NotchContent) -> some View {
        HStack(spacing: 0) {
            WorkspaceBadge(content: content)
                .frame(width: layout.earWidth)
            if isPill {
                Text(content.workspaceName ?? content.focusedApp?.name ?? "")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: layout.geometry.rest.width)
            }
            AppBadge(app: content.focusedApp, windowCount: content.windowCount)
                .frame(width: layout.earWidth)
        }
    }
}

/// The current workspace's number, with a mark while a scratchpad is up.
private struct WorkspaceBadge: View {
    let content: NotchContent

    var body: some View {
        HStack(spacing: 3) {
            Text(String(content.workspace))
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(content.isFocusedScreen ? .white : .white.opacity(0.55))
                .contentTransition(.numericText())
            if content.scratchpadUp {
                Circle().fill(Color.accentColor).frame(width: 4, height: 4)
            }
        }
    }
}

/// The focused app's icon, or how many windows the workspace holds.
private struct AppBadge: View {
    let app: NotchContent.App?
    let windowCount: Int

    var body: some View {
        if let icon = NotchAppIcons.icon(for: app?.bundleID) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
                // a soft tile behind it, so a dark icon still reads on black
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.16)))
                .transition(.scale.combined(with: .opacity))
        } else if windowCount > 0 {
            Text(String(windowCount))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))
        }
    }
}

/// A row of small marks, one per workspace in use: wide for this screen's,
/// a ring for one on another screen, a dot for one with windows.
private struct WorkspaceStrip: View {
    let slots: [NotchContent.Slot]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(slots) { slot in
                Group {
                    if slot.isHere {
                        Capsule().fill(Color.white).frame(width: 18, height: 6)
                    } else if slot.isElsewhere {
                        Capsule().strokeBorder(Color.white.opacity(0.7), lineWidth: 1.2).frame(width: 10, height: 6)
                    } else {
                        Circle().fill(Color.white.opacity(0.45)).frame(width: 6, height: 6)
                    }
                }
            }
        }
        .animation(NotchView.morph, value: slots)
    }
}

/// Every workspace as a button, and a line about the current one.
private struct WorkspaceSwitcher: View {
    let content: NotchContent
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(content.slots) { slot in
                    WorkspaceButton(slot: slot) { onSelect(slot.id) }
                }
            }
            Text(summary)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 16)
        }
        .padding(.top, 10)
    }

    private var summary: String {
        var parts = ["Workspace \(content.workspace)"]
        if let name = content.workspaceName { parts[0] += " · \(name)" }
        switch content.windowCount {
        case 0: parts.append("empty")
        case 1: parts.append("1 window")
        default: parts.append("\(content.windowCount) windows")
        }
        if let app = content.focusedApp { parts.append(app.name) }
        return parts.joined(separator: "  —  ")
    }
}

private struct WorkspaceButton: View {
    let slot: NotchContent.Slot
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(String(slot.id))
                    .font(.system(size: 12, weight: slot.isHere ? .bold : .medium, design: .rounded))
                    .monospacedDigit()
                Circle()
                    .frame(width: 3, height: 3)
                    .opacity(slot.isOccupied ? 1 : 0)
            }
            .foregroundStyle(slot.isHere ? Color.black : Color.white.opacity(slot.isOccupied || slot.isElsewhere ? 0.9 : 0.4))
            .frame(width: 30, height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(slot.isHere ? Color.white : Color.white.opacity(hovering ? 0.16 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(slot.isElsewhere ? 0.55 : 0), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(slot.name.map { "Workspace \(slot.id): \($0)" } ?? "Workspace \(slot.id)")
    }
}

/// App icons by bundle id, looked up once.
enum NotchAppIcons {
    private static var cache: [String: NSImage] = [:]
    private static var missing: Set<String> = []

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let icon = cache[bundleID] { return icon }
        guard !missing.contains(bundleID) else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missing.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        cache[bundleID] = icon
        return icon
    }
}
