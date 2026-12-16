import XCTest
@testable import OsXLand

final class UpdateChannelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "UpdateChannelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testBuildNumberSortsBetasBelowTheirFinal() {
        XCTAssertEqual(UpdateChannel.buildNumber(for: "0.29.1"), 290199)
        XCTAssertEqual(UpdateChannel.buildNumber(for: "0.30.0-beta.1"), 300001)
        XCTAssertEqual(UpdateChannel.buildNumber(for: "0.30.0-beta.2"), 300002)
        XCTAssertEqual(UpdateChannel.buildNumber(for: "0.30.0"), 300099)
        XCTAssertEqual(UpdateChannel.buildNumber(for: "0.30.1"), 300199)
        XCTAssertEqual(UpdateChannel.buildNumber(for: "0.31.0-beta.1"), 310001)
        XCTAssertEqual(UpdateChannel.buildNumber(for: "1.2.3"), 1020399)
        XCTAssertGreaterThan(UpdateChannel.buildNumber(for: "0.29.1")!, 117)
        for bad in ["0.30", "0.30.0-beta.0", "0.30.0-beta.99", "0.30.0-beta.01", "0.30.0-rc.1",
                    "0.100.0", "0.30.100", "01.2.3", "0.08.0", "v0.30.0", "0.30.0-beta.1-beta.2", ""] {
            XCTAssertNil(UpdateChannel.buildNumber(for: bad), bad)
        }
    }

    func testBetaVersionsAndTheirBase() {
        XCTAssertTrue(UpdateChannel.isBeta("0.30.0-beta.1"))
        XCTAssertFalse(UpdateChannel.isBeta("0.30.0"))
        XCTAssertFalse(UpdateChannel.isBeta("0.30.0-rc.1"))
        XCTAssertEqual(UpdateChannel.baseVersion("0.30.0-beta.12"), "0.30.0")
        XCTAssertEqual(UpdateChannel.baseVersion("0.30.0"), "0.30.0")
    }

    func testStableBuildStartsOffTheBetaChannel() {
        let channel = UpdateChannel(defaults: defaults, runningVersion: "0.29.1")
        channel.adoptBetaBuild()
        XCTAssertFalse(channel.getsBetaUpdates)
        XCTAssertEqual(channel.allowedChannels, [])
        XCTAssertNil(defaults.object(forKey: UpdateChannel.betaUpdatesKey))
    }

    func testSwitchSetsTheChannelsAndResetsTheCycle() {
        let channel = UpdateChannel(defaults: defaults, runningVersion: "0.29.1")
        var resets = 0
        channel.onChange = { resets += 1 }
        channel.getsBetaUpdates = true
        XCTAssertEqual(channel.allowedChannels, ["beta"])
        XCTAssertEqual(resets, 1)
        channel.getsBetaUpdates = false
        XCTAssertEqual(channel.allowedChannels, [])
        XCTAssertEqual(resets, 2)
    }

    func testBetaBuildCountsAsOnUntilTheUserChanges() {
        let beta = UpdateChannel(defaults: defaults, runningVersion: "0.30.0-beta.1")
        XCTAssertTrue(beta.getsBetaUpdates)
        beta.adoptBetaBuild()
        let final = UpdateChannel(defaults: defaults, runningVersion: "0.30.0")
        XCTAssertTrue(final.getsBetaUpdates)
        XCTAssertEqual(final.allowedChannels, ["beta"])
    }

    func testTurningItOffOnABetaStaysOff() {
        let beta = UpdateChannel(defaults: defaults, runningVersion: "0.30.0-beta.3")
        beta.getsBetaUpdates = false
        beta.adoptBetaBuild()
        XCTAssertFalse(beta.getsBetaUpdates)
        XCTAssertEqual(beta.allowedChannels, [])
        let nextBeta = UpdateChannel(defaults: defaults, runningVersion: "0.30.0-beta.4")
        nextBeta.adoptBetaBuild()
        XCTAssertFalse(nextBeta.getsBetaUpdates)
    }

    func testDownloadStableTurnsBetasOffAndOpensTheLatestStable() {
        let channel = UpdateChannel(defaults: defaults, runningVersion: "0.30.0-beta.2")
        channel.adoptBetaBuild()
        var opened: [URL] = []
        channel.downloadStable { opened.append($0) }
        XCTAssertFalse(channel.getsBetaUpdates)
        XCTAssertEqual(opened.map(\.absoluteString),
                       ["https://github.com/jhayonline/OsXLand/releases/latest/download/OsXLand.dmg"])
    }

}
