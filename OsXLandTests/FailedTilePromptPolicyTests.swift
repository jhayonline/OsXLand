import XCTest
@testable import OsXLand

final class FailedTilePromptPolicyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "FailedTilePromptPolicyTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testAskedOncePerApp() {
        let policy = FailedTilePromptPolicy(defaults: defaults)
        XCTAssertTrue(policy.shouldPrompt(bundleID: "com.example.app", isFloating: true,
                                          coveredByRule: false, hasManualChoice: false))
        policy.markAsked("com.example.app")
        XCTAssertFalse(policy.shouldPrompt(bundleID: "com.example.app", isFloating: true,
                                           coveredByRule: false, hasManualChoice: false))
        XCTAssertTrue(policy.shouldPrompt(bundleID: "com.example.other", isFloating: true,
                                          coveredByRule: false, hasManualChoice: false))
        XCTAssertFalse(FailedTilePromptPolicy(defaults: defaults)
            .shouldPrompt(bundleID: "com.example.app", isFloating: true, coveredByRule: false, hasManualChoice: false))
    }

    func testNeverWhenItTiledOrARuleOrTheUserPlacedIt() {
        let policy = FailedTilePromptPolicy(defaults: defaults)
        XCTAssertFalse(policy.shouldPrompt(bundleID: "a", isFloating: false, coveredByRule: false, hasManualChoice: false),
                       "it tiled after all")
        XCTAssertFalse(policy.shouldPrompt(bundleID: "a", isFloating: true, coveredByRule: true, hasManualChoice: false))
        XCTAssertFalse(policy.shouldPrompt(bundleID: "a", isFloating: true, coveredByRule: false, hasManualChoice: true))
        XCTAssertFalse(policy.shouldPrompt(bundleID: nil, isFloating: true, coveredByRule: false, hasManualChoice: false))
    }
}
