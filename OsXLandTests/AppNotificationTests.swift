import XCTest
@testable import OsXLand

final class AppNotificationTests: XCTestCase {
    private func record(_ request: [String: Any], app: String? = "net.whatsapp.WhatsApp") throws -> Data {
        var plist: [String: Any] = ["req": request]
        if let app { plist["app"] = app }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    func testARecordGivesTheAppTitleAndBody() throws {
        let data = try record(["titl": "Ama", "subt": "", "body": " See you at 6 \n"])
        let note = AppNotification.parse(id: 7, bundleID: "net.whatsapp.WhatsApp", data: data, delivered: 100)
        XCTAssertEqual(note, AppNotification(id: 7, bundleID: "net.whatsapp.WhatsApp", title: "Ama", subtitle: "",
                                             body: "See you at 6", delivered: Date(timeIntervalSinceReferenceDate: 100)))
    }

    func testTheAppComesFromTheRecordWhenTheTableHasNone() throws {
        let data = try record(["titl": "New mail"], app: "com.microsoft.Outlook")
        XCTAssertEqual(AppNotification.parse(id: 1, bundleID: nil, data: data, delivered: nil)?.bundleID,
                       "com.microsoft.Outlook")
    }

    func testEmptyOrUnreadableRecordsAreSkipped() throws {
        XCTAssertNil(AppNotification.parse(id: 1, bundleID: "x", data: try record([:]), delivered: nil))
        XCTAssertNil(AppNotification.parse(id: 1, bundleID: "x", data: Data("junk".utf8), delivered: nil))
        XCTAssertNil(AppNotification.parse(id: 1, bundleID: nil, data: try record(["titl": "Hi"], app: nil), delivered: nil))
    }

    func testOldNotificationsAreNotReplayed() {
        let now = Date()
        func note(_ age: TimeInterval?) -> AppNotification {
            AppNotification(id: 1, bundleID: "x", title: "t", subtitle: "", body: "", delivered: age.map { now - $0 })
        }
        XCTAssertTrue(note(2).isFresh(now: now))
        XCTAssertFalse(note(120).isFresh(now: now))
        XCTAssertTrue(note(nil).isFresh(now: now))
    }

    func testANotificationUsesTheNoticeSpaceAndClicksThrough() {
        var n = NotchInteraction()
        _ = n.handle(.noticeShown(NotchSurface.notificationLifetime))
        XCTAssertEqual(n.presentation(hasContent: true), .notice)
    }
}
