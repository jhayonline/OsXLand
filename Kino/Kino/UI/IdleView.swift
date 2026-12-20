import SwiftUI

struct IdleView: View {
    let player: Player
    let openFiles: () -> Void

    private var entries: [History.Entry] { Array(History.shared.entries.prefix(12)) }

    var body: some View {
        GeometryReader { space in
            if entries.isEmpty || space.size.height < 220 || space.size.width < 220 {
                welcome.frame(width: space.size.width, height: space.size.height)
            } else {
                shelf(space.size)
            }
        }
        .foregroundStyle(.white)
        .background(Color(white: 0.075))
    }

    private var welcome: some View {
        GeometryReader { space in
            let width = min(340, space.size.width * 0.56, space.size.height * 0.62)
            VStack(spacing: 30) {
                if width > 90 {
                    Button(action: openFiles) { Beam(width: width) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open a file")
                }
                VStack(spacing: 14) {
                    Text("Drop a video or a song here").font(.system(size: 17, weight: .semibold))
                    openButton
                }
            }
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(width: space.size.width, height: space.size.height)
        }
    }

    private var openButton: some View {
        Button(action: openFiles) {
            Text("Open a file…")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func shelf(_ size: CGSize) -> some View {
        let rest = Array(entries.dropFirst())
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Keep watching").font(.system(size: 22, weight: .bold))
                    Spacer()
                    openButton
                }
                if let first = entries.first {
                    StillCard(entry: first, isLarge: true, height: min(size.height * 0.5, (size.width - 48) * 9 / 16)) { player.open([first.url]) }
                }
                if !rest.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 320), spacing: 14, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(rest) { entry in StillCard(entry: entry, isLarge: false, height: nil) { player.open([entry.url]) } }
                    }
                }
            }
            .padding(24)
            .padding(.top, 20)
        }
        .scrollIndicators(.never)
    }
}

struct Beam: View {
    let width: CGFloat

    private var light: some View {
        MeshGradient(width: 3, height: 3,
                     points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.62, 0.42], [1, 0.5], [0, 1], [0.4, 1], [1, 1]],
                     colors: [Self.night, Self.sea, Self.dusk, Self.sea, Self.rose, Self.amber, Self.night, Self.dusk, Self.amber])
    }

    private static let night = Color(red: 0.07, green: 0.12, blue: 0.30)
    private static let sea = Color(red: 0.10, green: 0.42, blue: 0.62)
    private static let dusk = Color(red: 0.47, green: 0.27, blue: 0.58)
    private static let rose = Color(red: 0.93, green: 0.45, blue: 0.45)
    private static let amber = Color(red: 0.99, green: 0.74, blue: 0.38)

    var body: some View {
        light
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: width * 0.15))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(.rect(cornerRadius: width * 0.05))
            .background { light.blur(radius: width * 0.2).scaleEffect(x: 1.25, y: 1.7).opacity(0.5) }
            .contentShape(.rect)
    }
}

struct StillCard: View {
    let entry: History.Entry
    let isLarge: Bool
    let height: CGFloat?
    let action: () -> Void
    @State private var still: NSImage?
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                picture
                if !isLarge {
                    Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            Button("Remove from this list") { History.shared.forget(entry) }
        }
        .task(id: entry.date) { still = History.shared.still(for: entry) }
        .accessibilityLabel("\(entry.title), \(MediaName.clock(entry.remaining)) left")
    }

    private var picture: some View {
        Color(white: 0.15)
            .overlay {
                if let still {
                    Image(nsImage: still).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "waveform").font(.system(size: 26)).opacity(0.4)
                }
            }
            .overlay { Color.white.opacity(isHovered ? 0.08 : 0) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    if isLarge {
                        Text(entry.title).font(.system(size: 19, weight: .semibold)).lineLimit(2)
                        Text("\(MediaName.clock(entry.remaining)) left").font(.system(size: 13)).monospacedDigit().opacity(0.8)
                    }
                    GeometryReader { space in
                        Capsule().fill(.white.opacity(0.3))
                        Capsule().fill(.white).frame(width: max(4, space.size.width * entry.progress))
                    }
                    .frame(height: 3)
                }
                .padding(isLarge ? 16 : 8)
                .background { LinearGradient(colors: [.clear, .black.opacity(isLarge ? 0.75 : 0.5)], startPoint: .top, endPoint: .bottom) }
            }
            .frame(height: height)
            .aspectRatio(height == nil ? 16 / 9 : nil, contentMode: .fit)
            .clipShape(.rect(cornerRadius: isLarge ? 16 : 10))
    }
}
