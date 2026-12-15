import XCTest
@testable import OsXLand

final class SuppressionRegistryTests: XCTestCase {
    func testNewKeyIsNotSuppressed() {
        let r = SuppressionRegistry()
        XCTAssertFalse(r.isSuppressed(.mouseFocus))
    }

    func testSuppressedKeyReadsTrue() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: 1.0)
        XCTAssertTrue(r.isSuppressed(.mouseFocus))
    }

    func testClearedKeyReadsFalse() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: 1.0)
        r.clear(.mouseFocus)
        XCTAssertFalse(r.isSuppressed(.mouseFocus))
    }

    func testClearAllRemovesEveryKey() {
        let r = SuppressionRegistry()
        r.suppress(.activationSwitch, for: 1.0)
        r.suppress(.workspaceTransition, for: 1.0)
        r.clearAll()
        XCTAssertFalse(r.isSuppressed(.activationSwitch))
        XCTAssertFalse(r.isSuppressed(.workspaceTransition))
    }

    func testASwitchAloneHoldsTheTransitionAsASwitch() {
        let r = SuppressionRegistry()
        XCTAssertFalse(r.isHeldOnlyByWorkspaceSwitch(.workspaceTransition), "not held at all")
        r.suppress(.workspaceTransition, for: 1.0, source: .workspaceSwitch)
        XCTAssertTrue(r.isHeldOnlyByWorkspaceSwitch(.workspaceTransition))
    }

    func testAnyOtherHolderMakesItNotTheSwitchsAlone() {
        let r = SuppressionRegistry()
        r.suppress(.workspaceTransition, for: 1.0)
        r.suppress(.workspaceTransition, for: 1.0, source: .workspaceSwitch)
        XCTAssertFalse(r.isHeldOnlyByWorkspaceSwitch(.workspaceTransition))
    }

    func testAShorterOtherHoldUnderALongerSwitchHoldStillCounts() {
        let r = SuppressionRegistry()
        r.suppress(.workspaceTransition, for: 1.0, source: .workspaceSwitch)
        r.suppress(.workspaceTransition, for: 0.05)
        XCTAssertFalse(r.isHeldOnlyByWorkspaceSwitch(.workspaceTransition))
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertTrue(r.isHeldOnlyByWorkspaceSwitch(.workspaceTransition), "the other hold ran out")
    }

    func testClearDropsTheOtherHolderToo() {
        let r = SuppressionRegistry()
        r.suppress(.workspaceTransition, for: 1.0)
        r.clear(.workspaceTransition)
        r.suppress(.workspaceTransition, for: 1.0, source: .workspaceSwitch)
        XCTAssertTrue(r.isHeldOnlyByWorkspaceSwitch(.workspaceTransition))
    }

    func testExpiredKeyReadsFalse() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: -1.0)
        XCTAssertFalse(r.isSuppressed(.mouseFocus))
    }

    func testZeroDurationExpiresImmediately() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: 0)
        XCTAssertFalse(r.isSuppressed(.mouseFocus))
    }

    func testExtendingWithLaterExpiryPersists() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: 0.05)
        r.suppress(.mouseFocus, for: 5.0)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(r.isSuppressed(.mouseFocus))
    }

    func testShorterDurationDoesNotShortenExistingSuppression() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: 5.0)
        r.suppress(.mouseFocus, for: 0.001)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertTrue(r.isSuppressed(.mouseFocus))
    }

    func testKeysAreIndependent() {
        let r = SuppressionRegistry()
        r.suppress(.activationSwitch, for: 5.0)
        XCTAssertTrue(r.isSuppressed(.activationSwitch))
        XCTAssertFalse(r.isSuppressed(.workspaceTransition))
        r.clear(.activationSwitch)
        r.suppress(.workspaceTransition, for: 5.0)
        XCTAssertFalse(r.isSuppressed(.activationSwitch))
        XCTAssertTrue(r.isSuppressed(.workspaceTransition))
    }

    func testReasonOverloadDoesNotCrash() {
        let r = SuppressionRegistry()
        r.suppress(.mouseFocus, for: 0.1, reason: "test reason")
        XCTAssertTrue(r.isSuppressed(.mouseFocus))
    }
}

final class ExpectedActivationTests: XCTestCase {
    func testANotedActivationIsConsumedOnce() {
        let r = SuppressionRegistry()
        r.expectActivation(of: 4242)
        XCTAssertTrue(r.consumeExpectedActivation(of: 4242))
        XCTAssertFalse(r.consumeExpectedActivation(of: 4242), "spent")
        XCTAssertFalse(r.consumeExpectedActivation(of: 4243), "another app's activation is the user's")
    }

    func testNoNoteIsKeptForTheAppAlreadyInFront() {
        let r = SuppressionRegistry()
        r.frontmostPID = { 4242 }
        r.expectActivation(of: 4242)
        XCTAssertFalse(r.consumeExpectedActivation(of: 4242))
        r.expectActivation(of: 4243)
        XCTAssertTrue(r.consumeExpectedActivation(of: 4243), "another app's focus is noted")
    }

    func testAnExpiredNoteIsNotOsXLands() {
        let r = SuppressionRegistry()
        r.expectActivation(of: 4242, ttl: -1)
        XCTAssertFalse(r.consumeExpectedActivation(of: 4242))
    }

    func testClearAllDropsTheNotes() {
        let r = SuppressionRegistry()
        r.expectActivation(of: 4242)
        r.clearAll()
        XCTAssertFalse(r.consumeExpectedActivation(of: 4242))
    }

    func testRemainingReportsTheTimeLeftOnlyWhileActive() {
        let r = SuppressionRegistry()
        XCTAssertNil(r.remaining(.workspaceTransition))
        r.suppress(.workspaceTransition, for: 1.5)
        let left = r.remaining(.workspaceTransition)
        XCTAssertNotNil(left)
        XCTAssertLessThanOrEqual(left ?? 0, 1.5)
        XCTAssertGreaterThan(left ?? 0, 1.0)
        r.suppress(.workspaceTransition, for: -1)
        r.clear(.workspaceTransition)
        XCTAssertNil(r.remaining(.workspaceTransition))
    }
}
