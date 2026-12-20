import SwiftUI

struct Scrubber: View {
    let player: Player
    @State private var hover: Double?
    @State private var dragging: Double?
    @State private var still: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(player: Player, hover: Double? = nil) {
        self.player = player
        _hover = State(initialValue: hover)
    }

    private var isActive: Bool { hover != nil || dragging != nil }

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            let progress = player.duration > 0 ? (dragging ?? player.time) / player.duration : 0
            let tint = Color(nsColor: player.ambient?.tint ?? .white)
            ZStack(alignment: .leading) {
                track(width: width, color: .white.opacity(0.24))
                track(width: width, color: tint)
                    .mask(alignment: .leading) { Rectangle().frame(width: max(0, width * min(1, progress))) }
                Circle()
                    .fill(.white)
                    .frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .scaleEffect(isActive ? 1 : 0.01)
                    .offset(x: width * min(1, max(0, progress)) - 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .onContinuousHover { phase in
                if case .active(let point) = phase { hover = time(at: point.x, width) } else { hover = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let target = time(at: value.location.x, width)
                    guard target != dragging else { return }
                    dragging = target
                    player.seek(to: target, exact: false)
                }
                .onEnded { value in
                    player.seek(to: time(at: value.location.x, width))
                    dragging = nil
                })
            .overlay(alignment: .bottomLeading) {
                if let moment = dragging ?? hover { preview(moment, width: width) }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isActive)
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(MediaName.clock(player.time))
        .accessibilityAdjustableAction { player.skip($0 == .increment ? 10 : -10) }
    }

    private func time(at x: CGFloat, _ width: CGFloat) -> Double {
        player.duration * min(1, max(0, x / max(1, width)))
    }

    private func track(width: CGFloat, color: Color) -> some View {
        let marks = player.duration > 0 && width > 260
            ? player.info.chapters.map { $0.start / player.duration }.filter { $0 > 0.004 && $0 < 0.996 } : []
        let edges = [0] + marks + [1]
        return ZStack(alignment: .leading) {
            ForEach(Array(zip(edges, edges.dropFirst()).enumerated()), id: \.offset) { _, part in
                Capsule()
                    .fill(color)
                    .frame(width: max(1, (part.1 - part.0) * width - (part.1 == 1 ? 0 : 2)), height: isActive ? 6 : 4)
                    .offset(x: part.0 * width)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func preview(_ moment: Double, width: CGFloat) -> some View {
        let shape = player.info.videoSize ?? CGSize(width: 16, height: 9)
        let showsPicture = player.info.hasVideo && width > 220
        let size = CGSize(width: min(176, 176 * shape.width / max(shape.width, shape.height)),
                          height: min(176, 176 * shape.height / max(shape.width, shape.height)))
        let half = showsPicture ? size.width / 2 : 28
        let chapter = player.info.chapters.last { $0.start <= moment }?.title
        return VStack(spacing: 6) {
            if showsPicture {
                ZStack {
                    Color.black.opacity(0.6)
                    if let still { Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            }
            HStack(spacing: 6) {
                Text(MediaName.clock(moment)).monospacedDigit().fontWeight(.semibold)
                if showsPicture, let chapter { Text(chapter).lineLimit(1).opacity(0.75) }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.black.opacity(0.66), in: .capsule)
        }
        .foregroundStyle(.white)
        .frame(width: half * 2)
        .offset(x: min(max(half - 4, moment / max(player.duration, 0.1) * width), max(half, width - half + 4)) - half, y: -30)
        .allowsHitTesting(false)
        .task(id: Int(moment / 3)) {
            guard showsPicture else { return }
            if let found = await player.grabber?.frame(at: moment) { still = found }
        }
    }
}
