import SwiftUI

struct KeybadgeView: View {
    let bind: Keybind
    var fontSize: CGFloat = 13
    var softKeys = false

    private var otherLabels: [String] {
        let labels = bind.badgeLabels()
        return bind.modifiers.contains(.superKey) ? Array(labels.dropFirst()) : labels
    }

    var body: some View {
        HStack(spacing: 3) {
            if bind.modifiers.contains(.superKey) { SuperKeyChip(fontSize: fontSize) }
            ForEach(Array(otherLabels.enumerated()), id: \.offset) { _, label in
                KeyChip(label, fontSize: fontSize, onGlass: softKeys)
            }
        }
        .fixedSize()
    }
}

struct KeyChip: View {
    let label: String
    var fontSize: CGFloat = 13
    let onGlass: Bool
    init(_ label: String, fontSize: CGFloat = 13, onGlass: Bool = false) {
        self.label = label
        self.fontSize = fontSize
        self.onGlass = onGlass
    }

    var body: some View {
        Text(label)
            .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minWidth: 28)
            .background(
                RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                    .fill(onGlass ? Color.primary.opacity(0.07) : Color.hyprSurfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.hyprSeparator, Color.hyprTextPrimary.opacity(0.25)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
            .foregroundStyle(Color.hyprTextPrimary)
    }
}
