import SwiftUI

struct NotchAirDropTarget: View {
    static let symbol = "dot.radiowaves.up.forward"

    let count: Int
    let targeted: Bool

    @State private var shown = false
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                ForEach(0..<2) { ring in
                    Circle()
                        .stroke(Color.white.opacity(targeted ? 0.35 : 0.18), lineWidth: 1.5)
                        .scaleEffect(pulse ? 1.55 + CGFloat(ring) * 0.35 : 1)
                        .opacity(pulse ? 0 : 1)
                        .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)
                            .delay(Double(ring) * 0.45), value: pulse)
                }
                Circle()
                    .fill(targeted ? Color.accentColor : Color.white.opacity(0.12))
                Image(systemName: Self.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .scaleEffect(targeted ? 1.12 : 1)
            }
            .frame(width: 52, height: 52)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: targeted)

            VStack(alignment: .leading, spacing: 3) {
                Text(targeted ? "Release to send" : "Drop for AirDrop")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.opacity)
                Text(count == 1 ? "1 file" : "\(count) files")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.55))
            }
            .animation(.easeOut(duration: 0.15), value: targeted)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(targeted ? 0.4 : 0.14),
                              style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [5, 4]))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        )
        .scaleEffect(shown ? 1 : 0.94)
        .opacity(shown ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { shown = true }
            pulse = true
        }
    }
}
