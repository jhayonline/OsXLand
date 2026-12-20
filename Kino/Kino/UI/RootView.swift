import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class Chrome {
    var isVisible = true
    var isDropTarget = false
}

struct RootView: View {
    let player: Player
    let chrome: Chrome
    let openFiles: () -> Void
    let chooseSubtitles: () -> Void
    let toggleFullScreen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let size = ControlSize(space.size)
            ZStack {
                switch player.phase {
                case .idle: IdleView(player: player, openFiles: openFiles)
                case .failed(let reason): FailureView(player: player, reason: reason, openFiles: openFiles)
                case .loading: Color.clear
                case .ready:
                    Color.clear.contentShape(.rect).onTapGesture(perform: click)
                    if player.isAudioOnly {
                        AudioView(player: player, stage: space.size).allowsHitTesting(false)
                    }
                    playing(size, in: space.size)
                }
                if let notice = player.notice { NoticeView(notice: notice).transition(.opacity) }
                if chrome.isDropTarget { DropOverlay() }
            }
            .frame(width: space.size.width, height: space.size.height)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: chrome.isVisible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: player.notice)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: player.showsQueue)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: player.showsSound)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { chrome.isDropTarget }, set: { chrome.isDropTarget = $0 })) { providers in
            Task {
                var urls: [URL] = []
                for provider in providers {
                    if let url = await Self.url(from: provider) { urls.append(url) }
                }
                if !urls.isEmpty { player.open(PlayQueue.sorted(urls)) }
            }
            return true
        }
    }

    private static func url(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        }
    }

    private func click() {
        if player.showsQueue || player.showsSound {
            player.showsQueue = false
            player.showsSound = false
            return
        }
        player.togglePlay()
        if NSApp.currentEvent?.clickCount == 2, player.info.hasVideo { toggleFullScreen() }
    }

    @ViewBuilder private func playing(_ size: ControlSize, in space: CGSize) -> some View {
        let isShown = chrome.isVisible || player.isAudioOnly
        VStack(spacing: 0) {
            if size != .line, !player.isAudioOnly {
                TitleView(player: player)
                    .opacity(chrome.isVisible ? 1 : 0)
                    .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            if isShown {
                ControlsView(player: player, size: size, toggleFullScreen: toggleFullScreen, chooseSubtitles: chooseSubtitles)
                    .padding(size == .line ? 8 : 12)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        if player.showsSound, size != .line {
            SoundView(player: player)
                .frame(width: min(320, space.width - 24))
                .clipShape(.rect(cornerRadius: 20))
                .padding(12)
                .padding(.bottom, size == .stacked ? 92 : 60)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .transition(.opacity.combined(with: .offset(y: 10)))
        }
        if player.showsQueue, size != .line {
            QueueView(player: player)
                .frame(width: min(320, space.width - 24))
                .padding(12)
                .padding(.top, 28)
                .padding(.bottom, size == .stacked ? 92 : 60)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .transition(.opacity.combined(with: .offset(x: 12)))
        }
    }
}

struct TitleView: View {
    let player: Player

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(player.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            if let detail = player.detail { Text(detail).opacity(0.7).lineLimit(1).fixedSize() }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        .padding(.leading, 84).padding(.trailing, 16)
        .frame(height: 38)
        .padding(.bottom, 40)
        .background {
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
        }
    }
}

struct NoticeView: View {
    let notice: Player.Notice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.symbol)
            Text(notice.text).monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(.regular.tint(.black.opacity(0.35)), in: .capsule)
        .padding(.horizontal, 16)
        .allowsHitTesting(false)
    }
}

struct DropOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
            RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.85), lineWidth: 2).padding(10)
            Label("Drop to play", systemImage: "play.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
        }
        .allowsHitTesting(false)
    }
}

struct FailureView: View {
    let player: Player
    let reason: String
    let openFiles: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text(player.url?.lastPathComponent ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(2)
            Text(reason).font(.system(size: 13)).opacity(0.75)
            HStack {
                if player.canGoNext { Button("Play next") { player.next() } }
                Button("Open another file…", action: openFiles)
            }
            .buttonStyle(.glass)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .frame(maxWidth: 360)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07))
    }
}

struct QueueView: View {
    let player: Player

    var body: some View {
        QueueList(player: player)
            .glassEffect(.regular.tint(.black.opacity(0.4)), in: .rect(cornerRadius: 20))
            .clipShape(.rect(cornerRadius: 20))
    }
}

struct QueueList: View {
    let player: Player

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(player.queue.items.enumerated()), id: \.offset) { index, url in
                            QueueRow(player: player, index: index, title: MediaName.title(of: url)).id(index)
                        }
                    }
                    .padding(8)
                }
                .onAppear { scroll.scrollTo(player.queue.index, anchor: .center) }
            }
            if player.isSelecting { footer }
        }
        .foregroundStyle(.white)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(player.isSelecting ? "\(player.selection.count) selected" : "Queue")
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
            Spacer(minLength: 0)
            if player.isSelecting {
                TextButton(title: player.selection.count == player.queue.items.count ? "Select none" : "Select all") { player.selectAll() }
                TextButton(title: "Done") { player.stopSelecting() }
            } else {
                IconButton(symbol: "shuffle", help: "Shuffle (X)", size: 12, isOn: player.queue.isShuffled) { player.toggleShuffle() }
                    .opacity(player.queue.isShuffled ? 1 : 0.6)
                TextButton(title: "Select") { player.startSelecting() }
            }
        }
        .lineLimit(1)
        .padding(.leading, 20).padding(.trailing, 10).padding(.top, 10)
    }

    private var footer: some View {
        let count = player.selection.count
        return Button { player.removeSelection() } label: {
            Text(count == 0 ? "Remove from queue" : count == player.queue.items.count ? "Remove all" : "Remove \(count)")
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(count == 0 ? Color.white.opacity(0.1) : Color(red: 0.80, green: 0.22, blue: 0.22), in: .rect(cornerRadius: 12))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .opacity(count == 0 ? 0.5 : 1)
        .help("Remove from the queue. Your files stay on your Mac. (Delete)")
        .padding(8)
    }
}

struct TextButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(height: 26)
                .background(.white.opacity(isHovered ? 0.16 : 0), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct QueueRow: View {
    let player: Player
    let index: Int
    let title: String
    @State private var isHovered = false

    private var isCurrent: Bool { index == player.queue.index }
    private var isSelected: Bool { player.selection.contains(index) }

    var body: some View {
        Button(action: click) {
            HStack(spacing: 10) {
                if player.isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15)).opacity(isSelected ? 1 : 0.5)
                }
                Text(title).lineLimit(2).multilineTextAlignment(.leading).fontWeight(isCurrent ? .semibold : .regular)
                Spacer(minLength: 24)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.white.opacity(isSelected ? 0.2 : isCurrent ? 0.14 : isHovered ? 0.08 : 0), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if isHovered, !player.isSelecting {
                Button { player.remove([index]) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 24, height: 24)
                        .background(.white.opacity(0.14), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help("Remove from the queue. The file stays on your Mac.")
                .padding(.trailing, 6)
            } else if isCurrent {
                Image(systemName: "play.fill").font(.system(size: 9)).padding(.trailing, 13).allowsHitTesting(false)
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Play") { player.play(at: index) }
            Button("Select") { player.toggleSelection(index) }
            Divider()
            Button("Remove from queue") { player.remove(isSelected ? player.selection : [index]) }
            Button("Remove all") { player.remove(Set(player.queue.items.indices)) }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Remove from queue") { player.remove([index]) }
    }

    private func click() {
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift) { player.extendSelection(to: index) }
        else if player.isSelecting || keys.contains(.command) { player.toggleSelection(index) }
        else { player.play(at: index) }
    }
}
