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
