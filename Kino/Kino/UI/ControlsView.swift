import SwiftUI

struct IconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 14
    var isOn = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .background(.white.opacity(isHovered ? 0.16 : isOn ? 0.1 : 0), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct ControlsView: View {
    let player: Player
    let size: ControlSize
    let toggleFullScreen: () -> Void
    let chooseSubtitles: () -> Void

    var body: some View {
        Group {
            switch size {
            case .line:
                HStack(spacing: 6) {
                    playButton
                    Scrubber(player: player)
                    time(player.time).padding(.trailing, 8)
                }
                .padding(5)
            case .stacked:
                VStack(spacing: 2) {
                    HStack(spacing: 10) {
                        time(player.time)
                        Scrubber(player: player)
                        time(player.duration)
                    }
                    .padding(.horizontal, 8)
                    ZStack {
                        HStack(spacing: 2) {
                            IconButton(symbol: player.volumeSymbol, help: "Mute (M)") { player.toggleMute() }
                            tracksMenu
                            soundButton
                            Spacer(minLength: 0)
                            PlayModeMenu(player: player)
                            queueButton
                            fillButton
                        }
                        transport
                    }
                }
                .padding(8)
            case .full:
                HStack(spacing: 4) {
                    transport
                    time(player.time).padding(.leading, 8)
                    Scrubber(player: player).padding(.horizontal, 8)
                    time(player.duration).padding(.trailing, 8)
                    VolumeControl(player: player)
                    tracksMenu
                    soundButton
                    PlayModeMenu(player: player)
                    queueButton
                    fillButton
                    if player.info.hasVideo {
                        IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Full screen (F)", size: 12, action: toggleFullScreen)
                    }
                }
                .padding(8)
            }
        }
        .foregroundStyle(.white)
        .glassEffect(.regular.tint(.black.opacity(0.28)), in: .rect(cornerRadius: size == .stacked ? 20 : 24))
        .frame(maxWidth: 980)
    }

    private var playButton: some View {
        IconButton(symbol: player.hasEnded ? "arrow.counterclockwise" : player.isPlaying ? "pause.fill" : "play.fill",
                   help: player.hasEnded ? "Play again (Space)" : player.isPlaying ? "Pause (Space)" : "Play (Space)", size: 17) { player.togglePlay() }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            if player.queue.items.count > 1 {
                IconButton(symbol: "backward.end.fill", help: "Previous (P)", size: 12) { player.previous() }
            }
            playButton
            if player.queue.items.count > 1 {
                IconButton(symbol: "forward.end.fill", help: "Next (N)", size: 12) { player.next() }
                    .disabled(!player.canGoNext)
                    .opacity(player.canGoNext ? 1 : 0.35)
            }
        }
    }

    @ViewBuilder private var tracksMenu: some View {
        if player.info.hasVideo || player.info.audioTracks.count > 1 {
            TracksMenu(player: player, chooseSubtitles: chooseSubtitles)
        }
    }

    private var soundButton: some View {
        IconButton(symbol: "slider.horizontal.3", help: "Speed and reverb (E)", isOn: player.showsSound || player.effects != .normal) {
            player.showsSound.toggle()
        }
    }

    private var queueButton: some View {
        IconButton(symbol: "list.bullet", help: "Queue (Q)", isOn: player.showsQueue) { player.showsQueue.toggle() }
    }

    @ViewBuilder private var fillButton: some View {
        if player.info.hasVideo {
            IconButton(symbol: player.fills ? "rectangle.center.inset.filled" : "rectangle.inset.filled",
                       help: player.fills ? "Show the whole picture (Z)" : "Fill the window (Z)", isOn: player.fills) { player.toggleFill() }
        }
    }

    private func time(_ value: Double) -> some View {
        Text(MediaName.clock(value)).font(.system(size: 12, weight: .medium)).monospacedDigit().fixedSize()
    }
}

struct VolumeControl: View {
    let player: Player

    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: player.volumeSymbol, help: "Mute (M)") { player.toggleMute() }
            GeometryReader { space in
                let level = player.isMuted ? 0 : CGFloat(player.volume)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.24)).frame(height: 4)
                    Capsule().fill(.white).frame(width: max(4, space.size.width * level), height: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    player.isMuted = false
                    player.volume = Float(min(1, max(0, $0.location.x / space.size.width)))
                })
            }
            .frame(width: 64, height: 22)
            .accessibilityElement()
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int(player.volume * 100)) percent")
            .accessibilityAdjustableAction { player.changeVolume(by: $0 == .increment ? 0.05 : -0.05) }
        }
        .padding(.trailing, 6)
    }
}

struct TracksMenu: View {
    let player: Player
    let chooseSubtitles: () -> Void
    @State private var isHovered = false

    var body: some View {
        Menu {
            if player.info.hasVideo {
                Section("Subtitles") {
                    choice("Off", player.subtitleTrack == nil && player.subtitleFile == nil) { player.selectSubtitle(nil) }
                    ForEach(player.info.subtitleTracks) { track in
                        choice(track.label, player.subtitleTrack == track.id) { player.selectSubtitle(track) }
                    }
                    ForEach(player.subtitleFiles, id: \.self) { file in
                        choice(file.lastPathComponent, player.subtitleFile == file) { player.loadSubtitles(file) }
                    }
                    Button("Add a subtitle file…", action: chooseSubtitles)
                }
            }
            if player.info.audioTracks.count > 1 {
                Section("Audio") {
                    ForEach(player.info.audioTracks) { track in
                        choice(track.label, player.audioTrack == track.id) { player.selectAudio(track) }
                    }
                }
            }
        } label: {
            Image(systemName: player.info.hasVideo ? "captions.bubble.fill" : "waveform")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(.white.opacity(isHovered ? 0.16 : 0), in: .circle)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help("Subtitles and audio")
        .accessibilityLabel("Subtitles and audio")
    }

    private func choice(_ name: String, _ isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { isOn }, set: { _ in action() }))
    }
}

struct PlayModeMenu: View {
    let player: Player
    @State private var isHovered = false

    private var isShuffled: Bool { player.queue.isShuffled }
    private var isOn: Bool { isShuffled || player.playMode != .queue }

    var body: some View {
        Menu {
            Picker("When this ends", selection: Binding(get: { player.playMode }, set: { player.setPlayMode($0) })) {
                ForEach(PlayMode.allCases, id: \.self) { Label($0.name, systemImage: $0.symbol) }
            }
            .pickerStyle(.inline)
            Toggle(isOn: Binding(get: { isShuffled }, set: { _ in player.toggleShuffle() })) {
                Label("Shuffle", systemImage: "shuffle")
            }
        } label: {
            Image(systemName: isShuffled && player.playMode == .queue ? "shuffle" : player.playMode.symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(.white.opacity(isHovered ? 0.16 : isOn ? 0.1 : 0), in: .circle)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help("Repeat (R) and shuffle (X)")
        .accessibilityLabel("Repeat and shuffle")
        .accessibilityValue(player.playMode.name + (isShuffled ? ", shuffled" : ""))
    }
}
