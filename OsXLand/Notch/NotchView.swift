import AppKit
import SwiftUI

final class NotchViewModel: ObservableObject {
    @Published var layout: NotchLayout
    @Published var presentation: NotchPresentation = .rest
    @Published var content: NotchContent?
    @Published var media: NowPlaying?
    @Published var activity: NotchActivity?
    @Published var artwork: NSImage?
    @Published var agenda: NotchAgenda?
    @Published var hud: NotchHUD?
    @Published var notice: NotchNotice?
    @Published var showsMedia = true
    @Published var showsCalendar = true
    var onMediaCommand: (MediaCommand) -> Void = { _ in }

    struct Countdown: Equatable {
        var start: Date
        var duration: TimeInterval
    }

    @Published var captures: [NotchCapture] = []
    @Published var captureCountdown: Countdown?
    @Published var flash = 0
    @Published var showsAirDrop = true
    @Published var dropCount = 0
    @Published var dropTargeted = false
    var onCaptureAction: (NotchCaptureAction, NotchCapture) -> Void = { _, _ in }

    init(layout: NotchLayout) {
        self.layout = layout
    }
}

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
        p.addArc(tangent1End: CGPoint(x: bodyRight, y: rect.minY),
                 tangent2End: CGPoint(x: bodyRight, y: rect.maxY), radius: f)
        p.addArc(tangent1End: CGPoint(x: bodyRight, y: rect.maxY),
                 tangent2End: CGPoint(x: bodyLeft, y: rect.maxY), radius: r)
        p.addArc(tangent1End: CGPoint(x: bodyLeft, y: rect.maxY),
                 tangent2End: CGPoint(x: bodyLeft, y: rect.minY), radius: r)
        p.addArc(tangent1End: CGPoint(x: bodyLeft, y: rect.minY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: f)
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @ObservedObject var model: NotchViewModel

    static let morph = Animation.spring(response: 0.36, dampingFraction: 0.82)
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
        .position(x: shape.midX - panel.minX, y: panel.maxY - shape.midY)
        .frame(width: panel.width, height: panel.height)
        .animation(model.presentation == .capture || model.presentation == .drop ? Self.drop : Self.morph,
                   value: model.presentation)
        .animation(Self.morph, value: model.content)
        .environment(\.colorScheme, .dark)
        .onChange(of: model.flash) { _ in
            shutter = 0.85
            withAnimation(.easeOut(duration: 0.5)) { shutter = 0 }
        }
    }

    private var isOpen: Bool {
        model.presentation == .expanded || model.presentation == .capture || model.presentation == .drop
    }

    @ViewBuilder
    private var content: some View {
        if model.presentation == .notice, let notice = model.notice {
            VStack(spacing: 0) {
                Color.clear.frame(height: layout.geometry.rest.height)
                NotchNoticeRow(notice: notice)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
            }
        } else if model.presentation == .hud, let hud = model.hud {
            NotchLevelRow(hud: hud, earWidth: layout.hudEarWidth, middle: layout.geometry.rest.width)
                .frame(height: layout.geometry.rest.height)
                .transition(.opacity)
        } else if model.presentation == .drop {
            VStack(spacing: 0) {
                Color.clear.frame(height: layout.geometry.rest.height)
                NotchAirDropTarget(count: model.dropCount, targeted: model.dropTargeted)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
        } else if model.presentation == .capture, !model.captures.isEmpty {
            VStack(spacing: 0) {
                captureRow
                    .frame(height: layout.geometry.rest.height)
                NotchCaptureCard(captures: model.captures, countdown: model.captureCountdown,
                                 showsAirDrop: model.showsAirDrop, onAction: model.onCaptureAction)
                    .transition(.opacity)
            }
        } else if let content = model.content, model.presentation != .rest {
            VStack(spacing: 0) {
                topRow(content)
                    .frame(height: layout.geometry.rest.height)
                    .opacity(model.presentation == .expanded ? 0 : 1)
                switch model.presentation {
                case .peek:
                    WorkspaceStrip(slots: content.stripSlots)
                        .frame(height: NotchLayout.peekStripHeight)
                        .transition(.opacity)
                case .expanded:
                    HStack(spacing: 0) {
                        if model.showsMedia {
                            NotchMediaPanel(track: model.media, artwork: model.artwork, onCommand: model.onMediaCommand)
                        }
                        if model.showsMedia && model.showsCalendar {
                            Rectangle()
                                .fill(Color.white.opacity(0.08))
                                .frame(width: 1)
                                .padding(.vertical, 16)
                                .padding(.trailing, 18)
                        }
                        if model.showsCalendar {
                            NotchCalendarPanel(agenda: model.agenda)
                                .padding(.leading, model.showsMedia ? 0 : 22)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                case .rest, .compact, .capture, .drop, .hud, .notice:
                    EmptyView()
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var captureRow: some View {
        HStack(spacing: 0) {
            Image(systemName: model.captures.first?.origin == .airDrop ? NotchAirDropTarget.symbol : "camera.viewfinder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: layout.earWidth + 14)
            if isPill {
                Text(model.captures.first?.origin == .airDrop ? "AirDrop" : "Screenshot")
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

    private var mediaPlaying: Bool { model.showsMedia && model.media?.isPlaying == true }

    private func topRow(_ content: NotchContent) -> some View {
        HStack(spacing: 0) {
            Group {
                if let activity = model.activity {
                    ActivityLeadingEar(activity: activity, compact: isPill)
                        .transition(.scale.combined(with: .opacity))
                } else if mediaPlaying {
                    ArtworkTile(artwork: model.artwork, appBundleID: nil, size: 18)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    WorkspaceBadge(content: content)
                        .transition(.scale.combined(with: .opacity))
                }
            }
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
            Group {
                if let activity = model.activity {
                    ActivityTrailingEar(activity: activity, compact: isPill)
                        .transition(.scale.combined(with: .opacity))
                } else if mediaPlaying {
                    MediaWave(playing: true, tint: NotchArtworkTint.color(for: model.artwork))
                        .frame(width: 16, height: 12)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    AppBadge(app: content.focusedApp, windowCount: content.windowCount)
                }
            }
            .frame(width: layout.earWidth)
        }
        .animation(NotchView.morph, value: mediaPlaying)
        .animation(NotchView.morph, value: model.activity)
    }
}

private enum ActivityColor {
    static let recording = Color(red: 1, green: 0.23, blue: 0.19)
    static let recordingText = Color(red: 1, green: 0.38, blue: 0.34)
    static let camera = Color(red: 0.2, green: 0.84, blue: 0.29)
    static let microphone = Color(red: 1, green: 0.62, blue: 0.04)
}

private struct ActivityLeadingEar: View {
    let activity: NotchActivity
    let compact: Bool

    var body: some View {
        switch activity {
        case .recording:
            RecordingDot(size: compact ? 7 : 9)
        case .call(let app, _, _):
            ActivityAppIcon(bundleID: app, size: compact ? 14 : 18)
        case .devices(let camera, let microphone, _):
            HStack(spacing: 4) {
                if camera { DeviceGlyph(symbol: "video.fill", color: ActivityColor.camera, compact: compact) }
                if microphone { DeviceGlyph(symbol: "mic.fill", color: ActivityColor.microphone, compact: compact) }
            }
        }
    }
}

private struct ActivityTrailingEar: View {
    let activity: NotchActivity
    let compact: Bool

    var body: some View {
        switch activity {
        case .recording(let since):
            ElapsedTime(since: since, color: ActivityColor.recordingText, size: compact ? 9.5 : 11)
        case .call(_, let since, let camera):
            HStack(spacing: 3) {
                if camera && !compact {
                    Circle().fill(ActivityColor.camera).frame(width: 4, height: 4)
                }
                ElapsedTime(since: since, color: ActivityColor.camera, size: compact ? 9.5 : 11)
            }
        case .devices(_, _, let app):
            if let app {
                ActivityAppIcon(bundleID: app, size: compact ? 14 : 18)
            }
        }
    }
}

private struct DeviceGlyph: View {
    let symbol: String
    let color: Color
    let compact: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 8 : 10, weight: .semibold))
            .foregroundStyle(color)
    }
}

private struct ActivityAppIcon: View {
    let bundleID: String
    let size: CGFloat

    var body: some View {
        if let icon = NotchAppIcons.icon(for: bundleID) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "phone.fill")
                .font(.system(size: size * 0.6, weight: .semibold))
                .foregroundStyle(ActivityColor.camera)
        }
    }
}

private struct RecordingDot: View {
    let size: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let pulse = 0.5 + 0.5 * cos(t * .pi)
            Circle()
                .fill(ActivityColor.recording)
                .frame(width: size, height: size)
                .opacity(0.45 + 0.55 * pulse)
                .shadow(color: Color.red.opacity(0.6 * pulse), radius: 4)
        }
    }
}

private struct ElapsedTime: View {
    let since: Date
    let color: Color
    let size: CGFloat

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { timeline in
            Text(RecordingClock.text(elapsed: timeline.date.timeIntervalSince(since)))
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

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

private struct AppBadge: View {
    let app: NotchContent.App?
    let windowCount: Int

    var body: some View {
        if let icon = NotchAppIcons.icon(for: app?.bundleID) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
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

    static func name(for bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
