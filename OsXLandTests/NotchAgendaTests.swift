import XCTest
@testable import OsXLand

final class NotchAgendaTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testTheStripCentresOnToday() {
        let days = NotchAgenda.days(around: date(15, 13), calendar: calendar, busy: [date(16)])
        XCTAssertEqual(days.map { calendar.component(.day, from: $0.date) }, [13, 14, 15, 16, 17])
        XCTAssertEqual(days.map(\.isToday), [false, false, true, false, false])
        XCTAssertEqual(days.map(\.hasEvents), [false, false, false, true, false])
    }

    func testUpcomingSkipsWhatHasEndedAndPutsAllDayLast() {
        func event(_ id: String, _ start: Int, _ end: Int, allDay: Bool = false) -> NotchAgenda.Event {
            NotchAgenda.Event(id: id, title: id, start: date(15, start), end: date(15, end), allDay: allDay, color: .red)
        }
        let events = [event("holiday", 0, 23, allDay: true), event("later", 16, 17), event("done", 9, 10), event("now", 13, 15)]
        XCTAssertEqual(NotchAgenda.upcoming(events, now: date(15, 14)).map(\.id), ["now", "later"])
        XCTAssertEqual(NotchAgenda.upcoming([events[0], events[2]], now: date(15, 14)).map(\.id), ["holiday"])
    }
}
