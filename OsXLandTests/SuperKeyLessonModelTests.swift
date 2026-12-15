import XCTest
@testable import OsXLand

// the super key lesson's checklist: what counts, in which order
final class SuperKeyLessonModelTests: XCTestCase {
    private var dir: URL!
    private var config: UserConfig!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigStore(localConfigURL: dir.appendingPathComponent("config.json"),
                                monitorConfigURL: dir.appendingPathComponent("monitors.json"),
                                iCloudRootURL: dir.appendingPathComponent("icloud"))
        config = UserConfig(store: store, iCloudSyncEnabled: false, showDockIcon: false, repairsOnLaunch: false)
        config.superKey = .capsLock
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testCapsLockWithDoubleTapNeedsHoldThenOnThenOff() {
        config.doubleTapSuperTogglesCapsLock = true
        let model = SuperKeyLessonModel(config: config)
        XCTAssertEqual(model.taskCount, 3)

        model.heldOnce = true
        model.noteCapsLock(false)   // no change, nothing counts
        XCTAssertEqual(model.tasksDone, 1)

        model.noteCapsLock(true)
        XCTAssertTrue(model.capsTurnedOn)
        XCTAssertFalse(model.isDone)

        model.noteCapsLock(false)
        XCTAssertTrue(model.capsTurnedOff)
        XCTAssertTrue(model.isDone)
    }

    func testTurningCapitalsOffBeforeOnDoesNotCount() {
        config.doubleTapSuperTogglesCapsLock = true
        let model = SuperKeyLessonModel(config: config)
        model.capsLockOn = true
        model.noteCapsLock(false)
        XCTAssertFalse(model.capsTurnedOff)
    }

    func testSkippingDoubleTapLeavesOnlyTheHold() {
        config.doubleTapSuperTogglesCapsLock = true
        let model = SuperKeyLessonModel(config: config)
        model.skipDoubleTap()
        XCTAssertEqual(model.taskCount, 1)
        model.heldOnce = true
        XCTAssertTrue(model.isDone)
    }

    func testDoubleTapOffTeachesOnlyTheHold() {
        config.doubleTapSuperTogglesCapsLock = false
        let model = SuperKeyLessonModel(config: config)
        XCTAssertEqual(model.taskCount, 1)
        model.heldOnce = true
        XCTAssertTrue(model.isDone)
    }

    func testOtherSuperKeysTeachOnlyTheHold() {
        config.superKey = .f18
        let model = SuperKeyLessonModel(config: config)
        XCTAssertFalse(model.teachesDoubleTap)
        XCTAssertEqual(model.taskCount, 1)
    }
}
