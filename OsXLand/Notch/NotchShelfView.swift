import AppKit
import SwiftUI

enum NotchTimerCommand: Equatable {
    case start(TimeInterval)
    case add(TimeInterval)
    case cancel
}

struct NotchShelf: View {
    let timer: NotchTimerState?
    let showsTimer: Bool
    let tray: FileTray
    let showsTray: Bool
    let onTimer: (NotchTimerCommand) -> Void
    let onTray: (FileTrayCommand) -> Void

    var body: some View {
        HStack(spacing: 14) {
            if showsTimer {
                TimerShelf(timer: timer, onCommand: onTimer)
            }
            if showsTimer && showsTray {
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1).padding(.vertical, 10)
            }
            if showsTray {
                TrayShelf(tray: tray, onCommand: onTray)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ShelfButton: View {
    let title: String
    var symbol: String?
    var tint: Color = .white
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)) }
                if !title.isEmpty { Text(title).font(.system(size: 11, weight: .semibold, design: .rounded)) }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(Color.white.opacity(hovering ? 0.2 : 0.1)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct TimerShelf: View {
    let timer: NotchTimerState?
    let onCommand: (NotchTimerCommand) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let timer {
                TimerRing(timer: timer, size: 22)
                TimelineView(.periodic(from: timer.start, by: 1)) { timeline in
                    Text(timer.clockText(at: timeline.date))
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ActivityColor.timer)
                        .contentTransition(.numericText(countsDown: true))
                }
                .frame(minWidth: 52, alignment: .leading)
                ShelfButton(title: "1 min", symbol: "plus") { onCommand(.add(60)) }
                ShelfButton(title: "", symbol: "xmark", tint: ActivityColor.recordingText) { onCommand(.cancel) }
            } else {
                Image(systemName: "timer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                ForEach(NotchTimerState.presets, id: \.self) { seconds in
                    ShelfButton(title: "\(Int(seconds / 60))m") { onCommand(.start(seconds)) }
                }
            }
        }
        .fixedSize()
    }
}

private struct TrayShelf: View {
    let tray: FileTray
    let onCommand: (FileTrayCommand) -> Void

    var body: some View {
        if tray.items.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: "tray")
                    .font(.system(size: 13, weight: .semibold))
                Text("Drop files on the notch's right half to keep them here")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white.opacity(0.45))
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tray.items, id: \.self) { url in
                            TrayTile(url: url, onCommand: onCommand)
                        }
                    }
                }
                ShelfButton(title: "Clear") { onCommand(.clear) }
            }
        }
    }
}

private struct TrayTile: View {
    let url: URL
    let onCommand: (FileTrayCommand) -> Void

    @State private var hovering = false

    var body: some View {
        VStack(spacing: 2) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)
            Text(url.lastPathComponent)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 54)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.white.opacity(hovering ? 0.12 : 0)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { onCommand(.remove(url)) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white, Color.black.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { onCommand(.open(url)) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help(url.path)
    }
}
