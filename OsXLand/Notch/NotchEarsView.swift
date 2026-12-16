import SwiftUI

enum ActivityColor {
    static let recording = Color(red: 1, green: 0.23, blue: 0.19)
    static let recordingText = Color(red: 1, green: 0.38, blue: 0.34)
    static let camera = Color(red: 0.2, green: 0.84, blue: 0.29)
    static let microphone = Color(red: 1, green: 0.62, blue: 0.04)
    static let timer = Color(red: 1, green: 0.62, blue: 0.04)
    static let download = Color(red: 0.25, green: 0.6, blue: 1)
    static let unlocked = Color(red: 0.2, green: 0.84, blue: 0.29)
}

struct ActivityLeadingEar: View {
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
        case .timer(let timer):
            TimerRing(timer: timer, size: compact ? 13 : 16)
        case .download(let summary):
            DownloadRing(summary: summary, size: compact ? 13 : 16)
        }
    }
}

struct ActivityTrailingEar: View {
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
            if let app, NotchAppIcons.icon(for: app) != nil {
                ActivityAppIcon(bundleID: app, size: compact ? 14 : 18)
            }
        case .timer(let timer):
            TimelineView(.periodic(from: timer.start, by: 1)) { timeline in
                EarText(text: timer.clockText(at: timeline.date), color: ActivityColor.timer, compact: compact)
            }
        case .download(let summary):
            EarText(text: summary.percentText ?? (summary.count > 1 ? "\(summary.count)" : "…"),
                    color: ActivityColor.download, compact: compact)
        }
    }
}

struct EarText: View {
    let text: String
    let color: Color
    let compact: Bool

    var body: some View {
        Text(text)
            .font(.system(size: compact ? 9.5 : 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .contentTransition(.numericText())
    }
}

struct ProgressRing: View {
    let fraction: Double
    let color: Color
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: size * 0.14)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.14, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

struct TimerRing: View {
    let timer: NotchTimerState
    let size: CGFloat

    var body: some View {
        TimelineView(.periodic(from: timer.start, by: 0.5)) { timeline in
            ZStack {
                ProgressRing(fraction: 1 - timer.progress(at: timeline.date), color: ActivityColor.timer, size: size)
                Image(systemName: "timer")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(ActivityColor.timer)
            }
        }
    }
}

struct DownloadRing: View {
    let summary: DownloadSummary
    let size: CGFloat

    @State private var spin = false

    var body: some View {
        ZStack {
            if let fraction = summary.fraction {
                ProgressRing(fraction: fraction, color: ActivityColor.download, size: size)
                    .animation(.easeOut(duration: 0.4), value: fraction)
            } else {
                ProgressRing(fraction: 0.3, color: ActivityColor.download, size: size)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .onAppear {
                        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true }
                    }
            }
            Image(systemName: "arrow.down")
                .font(.system(size: size * 0.45, weight: .heavy))
                .foregroundStyle(ActivityColor.download)
        }
        .frame(width: size, height: size)
    }
}

struct ActivityMinimal: View {
    let activity: NotchActivity
    let size: CGFloat

    var body: some View {
        switch activity {
        case .recording:
            RecordingDot(size: size * 0.42)
        case .call(let app, _, _):
            ActivityAppIcon(bundleID: app, size: size * 0.7)
        case .devices(let camera, _, _):
            DeviceGlyph(symbol: camera ? "video.fill" : "mic.fill",
                        color: camera ? ActivityColor.camera : ActivityColor.microphone, compact: true)
        case .timer(let timer):
            TimerRing(timer: timer, size: size * 0.66)
        case .download(let summary):
            DownloadRing(summary: summary, size: size * 0.66)
        }
    }
}

struct LockLeadingEar: View {
    let phase: NotchLockPhase
    let compact: Bool

    var body: some View {
        Image(systemName: phase == .locked ? "lock.fill" : "lock.open.fill")
            .font(.system(size: compact ? 10 : 12, weight: .semibold))
            .foregroundStyle(phase == .locked ? Color.white : ActivityColor.unlocked)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: phase)
    }
}

struct FingerprintEar: View {
    let phase: NotchLockPhase
    let compact: Bool

    var body: some View {
        let size: CGFloat = compact ? 13 : 16
        ZStack {
            if phase == .locked {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let sweep = CGFloat((t.truncatingRemainder(dividingBy: 1.6)) / 1.6)
                    Image(systemName: "touchid")
                        .font(.system(size: size, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.35))
                        .overlay(
                            Image(systemName: "touchid")
                                .font(.system(size: size, weight: .regular))
                                .foregroundStyle(Color.white)
                                .mask(
                                    LinearGradient(colors: [.clear, .white, .clear],
                                                   startPoint: UnitPoint(x: 0.5, y: 1.3 - sweep * 1.6),
                                                   endPoint: UnitPoint(x: 0.5, y: 0.9 - sweep * 1.6))
                                )
                        )
                }
                .transition(.opacity)
            } else {
                Image(systemName: "touchid")
                    .font(.system(size: size, weight: .regular))
                    .foregroundStyle(ActivityColor.unlocked)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: size * 0.5, weight: .bold))
                            .foregroundStyle(.white, ActivityColor.unlocked)
                            .offset(x: 3, y: 3)
                            .transition(.scale.combined(with: .opacity))
                    }
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.55), value: phase)
    }
}

struct DeviceGlyph: View {
    let symbol: String
    let color: Color
    let compact: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 8 : 10, weight: .semibold))
            .foregroundStyle(color)
    }
}

struct ActivityAppIcon: View {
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

struct RecordingDot: View {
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

struct ElapsedTime: View {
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
