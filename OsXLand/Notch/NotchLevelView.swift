import SwiftUI

struct NotchLevelRow: View {
    let hud: NotchHUD
    let earWidth: CGFloat
    let middle: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            left
                .frame(width: earWidth, alignment: .leading)
                .padding(.leading, 14)
            Spacer(minLength: middle - 28)
            right
                .frame(width: earWidth, alignment: .trailing)
                .padding(.trailing, 14)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var left: some View {
        switch hud {
        case .volume(let level, let muted):
            icon(Self.speaker(level: level, muted: muted))
        case .brightness(let level):
            icon(level < 0.5 ? "sun.min.fill" : "sun.max.fill")
        case .battery(let event, _):
            HStack(spacing: 5) {
                Image(systemName: Self.symbol(event))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Self.tint(event))
                Text(Self.label(event))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var right: some View {
        switch hud {
        case .volume(let level, let muted):
            LevelBar(level: muted ? 0 : level)
        case .brightness(let level):
            LevelBar(level: level)
        case .battery(let event, let percent):
            HStack(spacing: 5) {
                Text("\(percent)%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                BatteryGlyph(percent: percent, tint: Self.tint(event))
            }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 22, alignment: .leading)
    }

    static func speaker(level: Double, muted: Bool) -> String {
        if muted || level <= 0 { return "speaker.slash.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        if level < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    static func symbol(_ event: BatteryEvent) -> String {
        switch event {
        case .pluggedIn: return "bolt.fill"
        case .charged: return "checkmark.circle.fill"
        case .low: return "exclamationmark.triangle.fill"
        }
    }

    static func label(_ event: BatteryEvent) -> String {
        switch event {
        case .pluggedIn: return "Charging"
        case .charged: return "Charged"
        case .low: return "Low battery"
        }
    }

    static func tint(_ event: BatteryEvent) -> Color {
        switch event {
        case .pluggedIn, .charged: return .green
        case .low: return .red
        }
    }
}

private struct LevelBar: View {
    let level: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(Color.white)
                    .frame(width: max(0, proxy.size.width * level))
            }
        }
        .frame(width: 70, height: 5)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: level)
    }
}

private struct BatteryGlyph: View {
    let percent: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(tint)
                    .frame(width: max(2, 18 * CGFloat(min(100, max(0, percent))) / 100))
                    .padding(2)
            }
            .frame(width: 24, height: 12)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.5))
                .frame(width: 1.5, height: 4)
        }
    }
}
