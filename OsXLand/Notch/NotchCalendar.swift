import AppKit
import EventKit

struct NotchAgenda: Equatable {
    enum Access: Equatable {
        case unknown
        case granted
        case denied
    }

    struct Day: Equatable, Identifiable {
        let date: Date
        let isToday: Bool
        let hasEvents: Bool
        var id: Date { date }
    }

    struct Event: Equatable, Identifiable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool
        let color: NSColor
    }

    var access: Access
    var month: String
    var days: [Day]
    var events: [Event]

    static let daysAround = 2
    static let shownEvents = 2

    static func days(around today: Date, calendar: Calendar, busy: Set<Date>) -> [Day] {
        let start = calendar.startOfDay(for: today)
        return (-daysAround...daysAround).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            return Day(date: date, isToday: offset == 0, hasEvents: busy.contains(date))
        }
    }

    static func upcoming(_ events: [Event], now: Date) -> [Event] {
        let timed = events.filter { !$0.allDay && $0.end > now }.sorted { $0.start < $1.start }
        let allDay = events.filter(\.allDay)
        return Array((timed + allDay).prefix(shownEvents))
    }
}

final class NotchCalendar {
    var onChange: (NotchAgenda) -> Void = { _ in }

    private let store = EKEventStore()
    private var observers: [NSObjectProtocol] = []
    private var requested = false
    private(set) var agenda = NotchAgenda(access: .unknown, month: "", days: [], events: [])

    func start() {
        mainThreadOnly()
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in self?.refresh() })
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        refresh()
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    func noteOpened() {
        mainThreadOnly()
        if Self.access() == .unknown, !requested {
            requested = true
            hyprLog(.notice, .notch, "asking for Calendar access")
            let done: (Bool, Error?) -> Void = { [weak self] granted, _ in
                hyprLog(.notice, .notch, "Calendar access \(granted ? "granted" : "refused")")
                DispatchQueue.main.async { self?.refresh() }
            }
            if #available(macOS 14.0, *) {
                store.requestFullAccessToEvents(completion: done)
            } else {
                store.requestAccess(to: .event, completion: done)
            }
            return
        }
        refresh()
    }

    static func access() -> NotchAgenda.Access {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            switch status {
            case .fullAccess: return .granted
            case .notDetermined: return .unknown
            default: return .denied
            }
        }
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    func refresh() {
        mainThreadOnly()
        let calendar = Calendar.current
        let now = Date()
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM")
        let access = Self.access()
        var busy = Set<Date>()
        var today: [NotchAgenda.Event] = []
        if access == .granted {
            let first = calendar.date(byAdding: .day, value: -NotchAgenda.daysAround, to: calendar.startOfDay(for: now))!
            let last = calendar.date(byAdding: .day, value: NotchAgenda.daysAround + 1, to: calendar.startOfDay(for: now))!
            let predicate = store.predicateForEvents(withStart: first, end: last, calendars: nil)
            let todayStart = calendar.startOfDay(for: now)
            for event in store.events(matching: predicate) {
                var day = calendar.startOfDay(for: event.startDate)
                while day < event.endDate && day < last {
                    busy.insert(day)
                    day = calendar.date(byAdding: .day, value: 1, to: day)!
                }
                if event.startDate < calendar.date(byAdding: .day, value: 1, to: todayStart)!, event.endDate > todayStart {
                    today.append(NotchAgenda.Event(id: event.eventIdentifier ?? UUID().uuidString,
                                                   title: event.title ?? "Untitled", start: event.startDate,
                                                   end: event.endDate, allDay: event.isAllDay,
                                                   color: event.calendar?.color ?? .systemBlue))
                }
            }
        }
        let next = NotchAgenda(access: access, month: formatter.string(from: now),
                               days: NotchAgenda.days(around: now, calendar: calendar, busy: busy),
                               events: NotchAgenda.upcoming(today, now: now))
        guard next != agenda else { return }
        agenda = next
        onChange(next)
    }
}
