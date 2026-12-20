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
