import AppKit
import CoreImage
import SwiftUI

struct NotchMediaPanel: View {
    let track: NowPlaying?
    let artwork: NSImage?
    let onCommand: (MediaCommand) -> Void

    static let artSize: CGFloat = 76

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ArtworkTile(artwork: artwork, appBundleID: track?.appBundleID, size: Self.artSize)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track?.title ?? "Nothing playing")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    MediaWave(playing: track?.isPlaying == true, tint: NotchArtworkTint.color(for: artwork))
                        .frame(width: 22, height: 16)
                        .padding(.top, 2)
                }
                if let track {
                    MediaScrubber(track: track) { onCommand(.seek($0)) }
                }
                MediaControls(track: track, onCommand: onCommand)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private var subtitle: String {
        guard let track else { return "Play something and it shows up here" }
        let parts = [track.artist, track.album].filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " — ") }
        return track.appBundleID.flatMap(NotchAppIcons.name(for:)) ?? ""
    }
}

struct ArtworkTile: View {
    let artwork: NSImage?
    let appBundleID: String?
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.white.opacity(0.08)
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.32, weight: .medium))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.17, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)

            if let icon = NotchAppIcons.icon(for: appBundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size * 0.3, height: size * 0.3)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .offset(x: size * 0.08, y: size * 0.08)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: artwork)
    }
}

struct MediaWave: View {
    let playing: Bool
    let tint: Color

    private static let bars: [(speed: Double, phase: Double)] = [
        (5.1, 0.0), (7.3, 1.3), (6.2, 2.1), (8.4, 0.7), (5.7, 2.8),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !playing)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { proxy in
                HStack(alignment: .center, spacing: proxy.size.width * 0.08) {
                    ForEach(Self.bars.indices, id: \.self) { i in
                        Capsule()
                            .fill(tint)
                            .frame(height: proxy.size.height * level(i, t))
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .animation(.easeOut(duration: 0.25), value: playing)
    }

    private func level(_ i: Int, _ t: Double) -> CGFloat {
        guard playing else { return 0.22 }
        let bar = Self.bars[i]
        let a = abs(sin(t * bar.speed + bar.phase))
        let b = abs(sin(t * bar.speed * 0.53 + bar.phase * 1.7))
        return CGFloat(0.22 + 0.78 * (0.65 * a + 0.35 * b))
    }
}

struct MediaScrubber: View {
    let track: NowPlaying
    let onSeek: (TimeInterval) -> Void

    @State private var dragFraction: Double?
    @State private var hovering = false

    var body: some View {
        if let duration = track.duration, duration > 0 {
            TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                let live = track.position(at: timeline.date) / duration
                let fraction = min(1, max(0, dragFraction ?? live))
                VStack(spacing: 3) {
                    bar(fraction: fraction, duration: duration)
                    HStack {
                        Text(NowPlaying.clock(fraction * duration))
                        Spacer()
                        Text("-" + NowPlaying.clock(duration - fraction * duration))
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                }
            }
        } else {
            HStack(spacing: 5) {
                Circle().fill(Color.red).frame(width: 5, height: 5)
                Text("Live")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .frame(height: 18)
        }
    }

    private func bar(fraction: Double, duration: TimeInterval) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let active = dragFraction != nil || hovering
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(Color.white.opacity(active ? 0.95 : 0.75))
                    .frame(width: max(0, width * fraction))
                Circle()
                    .fill(Color.white)
                    .frame(width: active ? 10 : 0, height: active ? 10 : 0)
                    .offset(x: width * fraction - (active ? 5 : 0))
            }
            .frame(height: active ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragFraction = min(1, max(0, value.location.x / max(1, width)))
                    }
                    .onEnded { value in
                        let f = min(1, max(0, value.location.x / max(1, width)))
                        dragFraction = nil
                        onSeek(f * duration)
                    }
            )
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
            }
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.15), value: dragFraction != nil)
    }
}

struct MediaControls: View {
    let track: NowPlaying?
    let onCommand: (MediaCommand) -> Void

    var body: some View {
        HStack(spacing: 16) {
            MediaButton(symbol: "gobackward.10", size: 14, help: "Back 10 seconds", enabled: canSeek) {
                if let track { onCommand(.seek(track.skipTarget(by: -10, at: Date()))) }
            }
            MediaButton(symbol: "backward.fill", size: 15, help: "Previous", enabled: track != nil) {
                onCommand(.previous)
            }
            MediaButton(symbol: track?.isPlaying == true ? "pause.fill" : "play.fill", size: 22,
                        help: track?.isPlaying == true ? "Pause" : "Play", enabled: true) {
                onCommand(.toggle)
            }
            MediaButton(symbol: "forward.fill", size: 15, help: "Next", enabled: track != nil) {
                onCommand(.next)
            }
            MediaButton(symbol: "goforward.10", size: 14, help: "Forward 10 seconds", enabled: canSeek) {
                if let track { onCommand(.seek(track.skipTarget(by: 10, at: Date()))) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var canSeek: Bool { track?.duration.map { $0 > 0 } ?? false }
}

private struct MediaButton: View {
    let symbol: String
    let size: CGFloat
    let help: String
    let enabled: Bool
    let action: () -> Void

    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? (hovering ? 1 : 0.85) : 0.25))
                .frame(width: size + 16, height: size + 12)
                .background(Circle().fill(Color.white.opacity(hovering && enabled ? 0.12 : 0)))
                .scaleEffect(pressed ? 0.86 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering = inside } }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { withAnimation(.easeOut(duration: 0.08)) { pressed = true } } }
                .onEnded { _ in withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { pressed = false } }
        )
    }
}

enum NotchArtworkTint {
    private static var cache: [ObjectIdentifier: Color] = [:]
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func color(for image: NSImage?) -> Color {
        guard let image else { return .white.opacity(0.85) }
        let key = ObjectIdentifier(image)
        if let color = cache[key] { return color }
        var color = Color.white.opacity(0.85)
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let input = CIImage(cgImage: cg)
            if let filter = CIFilter(name: "CIAreaAverage",
                                     parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]),
               let output = filter.outputImage {
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBA8, colorSpace: nil)
                let ns = NSColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                                 blue: CGFloat(pixel[2]) / 255, alpha: 1)
                color = Color(nsColor: brightened(ns))
            }
        }
        if cache.count > 32 { cache.removeAll() }
        cache[key] = color
        return color
    }

    static func brightened(_ color: NSColor) -> NSColor {
        guard let hsb = color.usingColorSpace(.deviceRGB) else { return color }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        hsb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(1, s * 1.25 + 0.1), brightness: max(0.75, b), alpha: 1)
    }
}
