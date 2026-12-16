import SwiftUI

struct NotchNotice: Equatable {
    enum Style: Equatable {
        case timer
        case download
        case tray
    }

    let kind: ConfigNoticeController.Kind
    let text: String
    var style: Style? = nil

    var lifetime: TimeInterval {
        switch style {
        case .timer: return 8
        case .download, .tray: return 2.5
        case nil: return ConfigNoticeController.lifetime(kind)
        }
    }

    var symbol: String {
        switch style {
        case .timer: return "timer"
        case .download: return "arrow.down.circle.fill"
        case .tray: return "tray.and.arrow.down.fill"
        case nil: break
        }
        switch kind {
        case .info: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch style {
        case .timer: return ActivityColor.timer
        case .download: return ActivityColor.download
        case .tray, nil: break
        }
        switch kind {
        case .info: return Color(red: 0.2, green: 0.86, blue: 0.4)
        case .warning: return Color(red: 1, green: 0.85, blue: 0.04)
        case .error: return Color(red: 1, green: 0.27, blue: 0.23)
        }
    }

    var title: String {
        switch style {
        case .timer: return "Timer done"
        case .download: return "Downloaded"
        case .tray: return "In the tray"
        case nil: break
        }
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: notice.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .shadow(color: notice.tint.opacity(pulse ? 0.9 : 0), radius: pulse ? 8 : 0)
                    .scaleEffect(pulse ? 1.15 : 1)
                Text(notice.title)
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
            }
            .foregroundStyle(notice.tint)
            Text(notice.text)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(notice.tint)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            guard notice.kind != .info || notice.style == .timer else { return }
            withAnimation(.easeInOut(duration: 0.45).repeatCount(3, autoreverses: true)) { pulse = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeOut(duration: 0.3)) { pulse = false }
            }
        }
    }
}
