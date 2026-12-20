import SwiftUI

struct AudioView: View {
    let player: Player
    let stage: CGSize

    var body: some View {
        let bottom: CGFloat = ControlSize(stage).height + 4
        let room = CGSize(width: stage.width - 48, height: stage.height - bottom - 44)
        let isWide = room.width > room.height * 1.35
        ZStack {
            background
            Group {
                if room.height < 70 {
                    EmptyView()
                } else if isWide {
                    let side = min(room.height, room.width * 0.42, 420)
                    HStack(spacing: min(36, side * 0.16)) {
                        cover(side)
                        words(.leading, size: max(15, min(34, side * 0.11)))
                    }
                } else {
                    let side = min(room.width, room.height - 84, 460)
                    VStack(spacing: 22) {
                        if side > 60 { cover(side) }
                        words(.center, size: max(15, min(28, side * 0.085)))
                    }
                }
            }
            .frame(width: max(0, room.width), height: max(0, room.height))
            .padding(.top, 44)
            .padding(.bottom, bottom)
        }
        .foregroundStyle(.white)
    }

    private var background: some View {
        ZStack {
            Color(white: 0.09)
            if let image = player.ambient?.image, player.artwork != nil {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).opacity(0.75)
            }
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func cover(_ side: CGFloat) -> some View {
        Group {
            if let art = player.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color(white: 0.17)
                    Image(systemName: "waveform")
                        .font(.system(size: side * 0.3, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: max(8, side * 0.04)))
        .shadow(color: .black.opacity(0.4), radius: side * 0.06, y: side * 0.03)
        .scaleEffect(player.isPlaying ? 1 : 0.95)
        .animation(.spring(duration: 0.45, bounce: 0.2), value: player.isPlaying)
    }

    private func words(_ alignment: HorizontalAlignment, size: CGFloat) -> some View {
        VStack(alignment: alignment, spacing: size * 0.25) {
            Text(player.title).font(.system(size: size, weight: .bold)).lineLimit(2)
            if let detail = player.detail { Text(detail).font(.system(size: max(12, size * 0.6))).opacity(0.72).lineLimit(2) }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .center)
    }
}
