import AppKit
import SwiftUI

enum GooeyGeometry {
    static let gap: CGFloat = 8
    static let blur: CGFloat = 4
    static let margin: CGFloat = 10

    static func bubbleCenterX(pillWidth: CGFloat, diameter: CGFloat, progress: CGFloat) -> CGFloat {
        let start = pillWidth - diameter / 2
        let end = pillWidth + gap + diameter / 2
        return start + (end - start) * progress
    }

    static func canvasSize(pill: CGSize, diameter: CGFloat) -> CGSize {
        CGSize(width: pill.width + gap + diameter + 2 * margin, height: max(pill.height, diameter) + 2 * margin)
    }
}

struct GooeyBubble: View, Animatable {
    var progress: CGFloat
    let pill: CGSize
    let diameter: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let size = GooeyGeometry.canvasSize(pill: pill, diameter: diameter)
        Canvas { context, canvas in
            context.addFilter(.alphaThreshold(min: 0.5, color: .black))
            context.addFilter(.blur(radius: GooeyGeometry.blur))
            context.drawLayer { layer in
                let m = GooeyGeometry.margin
                let midY = canvas.height / 2
                let pillRect = CGRect(x: m, y: midY - pill.height / 2, width: pill.width, height: pill.height)
                layer.fill(Path(roundedRect: pillRect, cornerRadius: pill.height / 2), with: .color(.black))
                let x = m + GooeyGeometry.bubbleCenterX(pillWidth: pill.width, diameter: diameter, progress: progress)
                let circle = CGRect(x: x - diameter / 2, y: midY - diameter / 2, width: diameter, height: diameter)
                layer.fill(Path(ellipseIn: circle), with: .color(.black))
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

struct NotchBubble: View {
    let secondary: EarItem?
    let pill: CGSize
    let artwork: NSImage?

    @State private var shown: EarItem?
    @State private var progress: CGFloat = 0

    private var diameter: CGFloat { pill.height }

    var body: some View {
        let size = GooeyGeometry.canvasSize(pill: pill, diameter: diameter)
        ZStack(alignment: .topLeading) {
            if shown != nil || progress > 0 {
                GooeyBubble(progress: progress, pill: pill, diameter: diameter)
            }
            if let shown {
                let x = GooeyGeometry.margin
                    + GooeyGeometry.bubbleCenterX(pillWidth: pill.width, diameter: diameter, progress: progress)
                Group {
                    switch shown {
                    case .activity(let activity):
                        ActivityMinimal(activity: activity, size: diameter)
                    case .media:
                        ArtworkTile(artwork: artwork, appBundleID: nil, size: diameter * 0.66)
                    }
                }
                    .frame(width: diameter, height: diameter)
                    .position(x: x, y: size.height / 2)
                    .opacity(Double(max(0, progress - 0.55) / 0.45))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .onAppear { follow(secondary) }
        .onChange(of: secondary) { follow($0) }
    }

    private func follow(_ next: EarItem?) {
        if let next {
            let emerging = shown == nil
            shown = next
            if emerging {
                progress = 0
                withAnimation(.spring(response: 0.7, dampingFraction: 0.62)) { progress = 1 }
            }
        } else if shown != nil {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { progress = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                if secondary == nil { shown = nil }
            }
        }
    }
}
