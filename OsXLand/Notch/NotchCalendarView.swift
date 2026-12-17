import AppKit
import SwiftUI

struct NotchCalendarPanel: View {
    let agenda: NotchAgenda?

    static let width: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let agenda {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(agenda.month)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    HStack(spacing: 2) {
                        ForEach(agenda.days) { day in
                            DayCell(day: day)
                        }
                    }
                }
                events(agenda)
            }
        }
        .padding(.vertical, 6)
        .padding(.trailing, 14)
        .frame(width: Self.width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func events(_ agenda: NotchAgenda) -> some View {
        switch agenda.access {
        case .unknown:
            note(symbol: "calendar", text: "Calendar access is needed")
        case .denied:
            Button {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            } label: {
                note(symbol: "calendar.badge.exclamationmark", text: "Allow Calendar in System Settings")
            }
            .buttonStyle(.plain)
        case .granted:
            if agenda.events.isEmpty {
                note(symbol: "calendar.badge.checkmark", text: "Nothing for today")
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(agenda.events) { event in
                        EventRow(event: event)
                    }
                }
            }
        }
    }

    private func note(symbol: String, text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(2)
        }
        .foregroundStyle(.white.opacity(0.45))
        .padding(.top, 2)
    }
}

private struct DayCell: View {
    let day: NotchAgenda.Day

    private static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEE")
        return f
    }()

    var body: some View {
        VStack(spacing: 1) {
            Text(Self.weekday.string(from: day.date))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(day.isToday ? 0.9 : 0.4))
            Text(String(Calendar.current.component(.day, from: day.date)))
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(day.isToday ? Color.accentColor : .white.opacity(0.7))
            Circle()
                .fill(day.isToday ? Color.accentColor : Color.white.opacity(0.5))
                .frame(width: 3, height: 3)
                .opacity(day.hasEvents ? 1 : 0)
        }
        .frame(width: 20)
    }
}

private struct EventRow: View {
    let event: NotchAgenda.Event

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Capsule()
                .fill(Color(nsColor: event.color))
                .frame(width: 3, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(event.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Text(event.allDay ? "All day" : Self.time.string(from: event.start) + " – " + Self.time.string(from: event.end))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }
        }
    }
}
