// The screenshot card: a print that drops out of the camera and develops,
// older prints fanned behind it, the file's details, and its actions.
// Animations are plain state changes, so they run on macOS 13.

import AppKit
import SwiftUI

struct NotchCaptureCard: View {
    let captures: [NotchCapture]
    let countdown: NotchViewModel.Countdown?
    let onAction: (NotchCaptureAction, NotchCapture) -> Void

    /// the print flying into the bin, by id
    @State private var trashing: UUID?
    @State private var copiedID: UUID?

    static let printSize = CGSize(width: 150, height: 96)

    var body: some View {
        if let front = captures.first {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 18) {
                    stack(front: front)
                        .frame(width: Self.printSize.width + 24, height: Self.printSize.height + 14)
                    VStack(alignment: .leading, spacing: 10) {
                        CaptureDetails(capture: front)
                            .id(front.id)
                        HStack(spacing: 6) {
                            ActionPill(symbol: copiedID == front.id ? "checkmark" : "doc.on.doc",
                                       title: copiedID == front.id ? "Copied" : "Copy",
                                       tint: copiedID == front.id ? .green : nil, order: 0) {
                                copy(front)
                            }
                            ActionPill(symbol: "pencil.tip.crop.circle", title: "Edit", order: 1) {
                                onAction(.open, front)
                            }
                            ActionPill(symbol: "folder", title: "Show", order: 2) {
                                onAction(.reveal, front)
                            }
                            ActionPill(symbol: "trash", title: nil, tint: .red, order: 3) {
                                trash(front)
                            }
                            .help("Move to the Trash")
                        }
                        .id(front.id)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 22)
                .frame(maxHeight: .infinity)
                CountdownLine(countdown: countdown)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 9)
            }
        }
    }

    /// The newest print on top, up to two older ones fanned out behind it.
    private func stack(front: NotchCapture) -> some View {
        ZStack {
            ForEach(Array(captures.enumerated().reversed()), id: \.element.id) { index, capture in
                CapturePrint(capture: capture, isFront: index == 0, rippleToken: copiedID == capture.id ? 1 : 0) {
                    onAction(.open, capture)
                }
                .rotationEffect(.degrees(index == 0 ? -2.5 : Double(index) * 5 + 2))
                .offset(x: CGFloat(index) * 9, y: CGFloat(index) * -3)
                .scaleEffect(index == 0 ? 1 : 1 - CGFloat(index) * 0.07)
                .opacity(index == 0 ? 1 : 0.55 - Double(index) * 0.15)
                .zIndex(Double(-index))
                // the bin: shrink, spin and drop toward the delete button
                .scaleEffect(trashing == capture.id ? 0.08 : 1)
                .rotationEffect(.degrees(trashing == capture.id ? 40 : 0))
                .offset(x: trashing == capture.id ? 250 : 0, y: trashing == capture.id ? 40 : 0)
                .opacity(trashing == capture.id ? 0 : 1)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: captures)
    }

    private func copy(_ capture: NotchCapture) {
        onAction(.copy, capture)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { copiedID = capture.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            withAnimation(.easeOut(duration: 0.25)) {
                if copiedID == capture.id { copiedID = nil }
            }
        }
    }

    private func trash(_ capture: NotchCapture) {
        withAnimation(.easeIn(duration: 0.38)) { trashing = capture.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
            onAction(.delete, capture)
            trashing = nil
        }
    }
}

/// One screenshot as a small photo print. A new front print drops from the
/// camera and develops: grey, bright and soft at first, then full colour,
/// with a glint of light across it.
private struct CapturePrint: View {
    let capture: NotchCapture
    let isFront: Bool
    let rippleToken: Int
    let onOpen: () -> Void

    @State private var dropped = false
    @State private var developed = false
    @State private var glint: CGFloat = -1.2
    @State private var hovering = false
    @State private var ripple = false

    private var size: CGSize { NotchCaptureCard.printSize }

    var body: some View {
        let inner = CGSize(width: size.width - 8, height: size.height - 8)
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(white: 0.93))
            Image(nsImage: capture.thumbnail)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: inner.width, height: inner.height)
                .saturation(developed ? 1 : 0)
                .brightness(developed ? 0 : 0.35)
                .blur(radius: developed ? 0 : 6)
                .overlay(glintBand(width: inner.width))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            // the copy ripple
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.green, lineWidth: 2)
                .scaleEffect(ripple ? 1.25 : 1)
                .opacity(ripple ? 0 : (rippleToken > 0 ? 0.9 : 0))
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(0.5), radius: hovering ? 10 : 5, y: hovering ? 6 : 3)
        .scaleEffect(hovering && isFront ? 1.05 : 1)
        .offset(y: dropped ? 0 : -70)
        .scaleEffect(dropped ? 1 : 0.35, anchor: .top)
        .rotationEffect(.degrees(dropped ? 0 : -16))
        .opacity(dropped ? 1 : 0)
        .onHover { inside in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = inside }
        }
        .onTapGesture(perform: onOpen)
        .onDrag { NSItemProvider(contentsOf: capture.url) ?? NSItemProvider() }
        .help("Click to edit, or drag it into any app")
        .onAppear(perform: develop)
        .onChange(of: rippleToken) { token in
            guard token > 0 else { return }
            ripple = false
            withAnimation(.easeOut(duration: 0.6)) { ripple = true }
        }
    }

    private func glintBand(width: CGFloat) -> some View {
        LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: width * 0.35)
            .rotationEffect(.degrees(20))
            .offset(x: glint * width)
            .blendMode(.screen)
            .allowsHitTesting(false)
    }

    private func develop() {
        withAnimation(.spring(response: 0.55, dampingFraction: 0.62)) { dropped = true }
        withAnimation(.easeOut(duration: 1.0).delay(0.18)) { developed = true }
        withAnimation(.easeInOut(duration: 0.85).delay(0.45)) { glint = 1.2 }
    }
}

/// Name, size and format, sliding in one line after the other.
private struct CaptureDetails: View {
    let capture: NotchCapture
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Screenshot")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .offset(x: shown ? 0 : 14)
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.4, dampingFraction: 0.8).delay(0.12), value: shown)
            Text(subtitle)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .offset(x: shown ? 0 : 14)
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.4, dampingFraction: 0.8).delay(0.18), value: shown)
        }
        .onAppear { shown = true }
    }

    private var subtitle: String {
        var parts: [String] = []
        if capture.pixelSize.width > 0 {
            parts.append("\(Int(capture.pixelSize.width)) × \(Int(capture.pixelSize.height))")
        }
        if capture.byteCount > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: capture.byteCount, countStyle: .file))
        }
        parts.append(capture.format)
        return parts.joined(separator: "  ·  ")
    }
}

/// A rounded action button that pops in after the ones before it.
private struct ActionPill: View {
    let symbol: String
    let title: String?
    var tint: Color?
    let order: Int
    let action: () -> Void

    @State private var shown = false
    @State private var hovering = false

    init(symbol: String, title: String?, tint: Color? = nil, order: Int, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.tint = tint
        self.order = order
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .transition(.scale.combined(with: .opacity))
                    .id(symbol)
                if let title {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .fixedSize()
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, title == nil ? 9 : 11)
            .frame(height: 26)
            .background(Capsule().fill(background))
            .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.25 : 0.1), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .scaleEffect(shown ? (hovering ? 1.06 : 1) : 0.6)
        .opacity(shown ? 1 : 0)
        .onHover { inside in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { hovering = inside }
        }
        .onAppear {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.66).delay(0.22 + Double(order) * 0.05)) {
                shown = true
            }
        }
    }

    private var foreground: Color {
        if let tint, tint == .green { return .green }
        if let tint, hovering { return tint }
        return .white.opacity(0.92)
    }

    private var background: Color {
        if let tint, tint == .green { return Color.green.opacity(0.18) }
        if let tint, hovering { return tint.opacity(0.2) }
        return Color.white.opacity(hovering ? 0.16 : 0.09)
    }
}

/// A hairline that drains toward the middle as the card's time runs out, and
/// fills back up while the pointer holds it open.
private struct CountdownLine: View {
    let countdown: NotchViewModel.Countdown?

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(paused: countdown == nil)) { timeline in
                let fraction = remaining(at: timeline.date)
                Capsule()
                    .fill(Color.white.opacity(countdown == nil ? 0.32 : 0.22))
                    .frame(width: max(0, proxy.size.width * fraction), height: 2)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 2)
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: countdown == nil)
    }

    private func remaining(at date: Date) -> CGFloat {
        guard let countdown, countdown.duration > 0 else { return 1 }
        let left = 1 - date.timeIntervalSince(countdown.start) / countdown.duration
        return CGFloat(min(1, max(0, left)))
    }
}
