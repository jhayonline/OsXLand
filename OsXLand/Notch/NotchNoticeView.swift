import SwiftUI

struct NotchNotice: Equatable {
    let kind: ConfigNoticeController.Kind
    let text: String

    var lifetime: TimeInterval { ConfigNoticeController.lifetime(kind) }

    var symbol: String {
        switch kind {
        case .info: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch kind {
        case .info: return Color(red: 0.2, green: 0.86, blue: 0.4)
        case .warning: return Color(red: 1, green: 0.85, blue: 0.04)
        case .error: return Color(red: 1, green: 0.27, blue: 0.23)
        }
    }

    var title: String {
        switch kind {
        case .info: return "Done"
        case .warning: return "Warning"
        case .error: return "Error"
        }
    }
}

struct NotchNoticeRow: View {
    let notice: NotchNotice

    @State private var pulse = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: notice.symbol)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(notice.tint)
                .shadow(color: notice.tint.opacity(pulse ? 0.8 : 0.2), radius: pulse ? 10 : 3)
                .scaleEffect(pulse ? 1.08 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundStyle(notice.tint.opacity(0.75))
                Text(notice.text)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(notice.tint)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .onAppear {
            guard notice.kind != .info else { return }
            withAnimation(.easeInOut(duration: 0.45).repeatCount(3, autoreverses: true)) { pulse = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeOut(duration: 0.3)) { pulse = false }
            }
        }
    }
}
