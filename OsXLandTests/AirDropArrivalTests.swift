import XCTest
@testable import OsXLand

final class AirDropArrivalTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testOnlySharingdsQuarantineCountsAsAirDrop() {
        XCTAssertTrue(AirDropArrival.isFromAirDrop(quarantine: "0081;6b2174d8;sharingd;F4196B15-C39A-4BBF-A201-618A58F5EF8D"))
        XCTAssertFalse(AirDropArrival.isFromAirDrop(quarantine: "0083;6b2174d8;Safari;9A1C"))
        XCTAssertFalse(AirDropArrival.isFromAirDrop(quarantine: "0081;6b2174d8;;"))
        XCTAssertFalse(AirDropArrival.isFromAirDrop(quarantine: nil))
    }

    func testAFreshAirDropFileIsPickedByWhenItArrived() {
        let entries = [
            AirDropArrival.Entry(name: "IMG_1.PNG", added: now.addingTimeInterval(-2), fromAirDrop: true),
            AirDropArrival.Entry(name: "video.MP4", added: now.addingTimeInterval(-1), fromAirDrop: true),
            AirDropArrival.Entry(name: "download.zip", added: now, fromAirDrop: false),
            AirDropArrival.Entry(name: ".partial", added: now, fromAirDrop: true),
        ]
        let fresh = AirDropArrival.fresh(in: entries, known: [], since: now.addingTimeInterval(-10), now: now)
        XCTAssertEqual(fresh.map(\.name), ["IMG_1.PNG", "video.MP4"])
    }

    func testKnownAndOldFilesAreLeftOut() {
        let entries = [
            AirDropArrival.Entry(name: "seen.PNG", added: now, fromAirDrop: true),
            AirDropArrival.Entry(name: "before-launch.PNG", added: now.addingTimeInterval(-20), fromAirDrop: true),
            AirDropArrival.Entry(name: "ancient.PNG", added: now.addingTimeInterval(-500), fromAirDrop: true),
        ]
        let fresh = AirDropArrival.fresh(in: entries, known: ["seen.PNG"], since: now.addingTimeInterval(-10), now: now)
        XCTAssertEqual(fresh, [])
    }
}
