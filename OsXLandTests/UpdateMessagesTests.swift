import XCTest
@testable import OsXLand

final class UpdateMessagesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "UpdateMessagesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testAFirstLaunchAnnouncesNothing() {
        XCTAssertNil(UpdateLaunchMemory.updatedVersion(current: "0.30.1", defaults: defaults))
        XCTAssertNil(UpdateLaunchMemory.updatedVersion(current: "0.30.1", defaults: defaults))
    }

    func testANewerVersionIsAnnouncedOnce() {
        _ = UpdateLaunchMemory.updatedVersion(current: "0.30.1", defaults: defaults)
        XCTAssertEqual(UpdateLaunchMemory.updatedVersion(current: "0.31.0", defaults: defaults), "0.31.0")
        XCTAssertNil(UpdateLaunchMemory.updatedVersion(current: "0.31.0", defaults: defaults))
    }

    func testABetaToItsFinalIsAnUpdateButAGoingBackIsNot() {
        _ = UpdateLaunchMemory.updatedVersion(current: "0.31.0-beta.2", defaults: defaults)
        XCTAssertEqual(UpdateLaunchMemory.updatedVersion(current: "0.31.0", defaults: defaults), "0.31.0")
        XCTAssertNil(UpdateLaunchMemory.updatedVersion(current: "0.30.1", defaults: defaults))
    }

    func testStatusLineNamesHowUpdatesArrive() {
        XCTAssertEqual(UpdateMessages.statusLine(beta: false, managedElsewhere: false, debugBuild: false),
                       "automatic, stable channel")
        XCTAssertEqual(UpdateMessages.statusLine(beta: true, managedElsewhere: false, debugBuild: false,
                                                 onSchedule: false),
                       "only with osxlandctl update (development build), beta channel")
        XCTAssertEqual(UpdateMessages.statusLine(beta: false, managedElsewhere: true, debugBuild: false),
                       "from Nix or a package manager")
        XCTAssertEqual(UpdateMessages.statusLine(beta: false, managedElsewhere: false, debugBuild: true),
                       "off (Debug build)")
    }

    func testNoMessageNamesTheUpdateFramework() {
        let texts = [UpdateMessages.ready("1.0.0"), UpdateMessages.installing("1.0.0"), UpdateMessages.found("1.0.0"),
                     UpdateMessages.installed("1.0.0"), UpdateMessages.upToDate("1.0.0"),
                     UpdateMessages.informationOnly("1.0.0", URL(string: "https://example.com")),
                     UpdateMessages.busy, UpdateMessages.debugBuild, UpdateMessages.managedElsewhere]
        for text in texts { XCTAssertFalse(text.lowercased().contains("sparkle"), text) }
    }
}
