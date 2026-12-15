import XCTest
@testable import OsXLand

final class NotchLevelsTests: XCTestCase {
    func testVolumeAndBrightnessMoveInSixteenthsAndStayInRange() {
        XCTAssertEqual(LevelStep.step(0.5, up: true, fine: false), 0.5625, accuracy: 0.0001)
        XCTAssertEqual(LevelStep.step(0.5, up: false, fine: true), 0.484375, accuracy: 0.0001)
        XCTAssertEqual(LevelStep.step(0.98, up: true, fine: false), 1, accuracy: 0.0001)
        XCTAssertEqual(LevelStep.step(0.01, up: false, fine: false), 0, accuracy: 0.0001)
        XCTAssertEqual(LevelStep.step(0.53, up: true, fine: false), 0.5625, accuracy: 0.0001, "snaps to the grid first")
    }

    func testMediaKeysAreReadFromTheEventData() {
        func data(_ code: Int, down: Bool, repeating: Bool = false) -> Int {
            (code << 16) | ((down ? 0x0A : 0x0B) << 8) | (repeating ? 1 : 0)
        }
        XCTAssertEqual(MediaKey.decode(data1: data(0, down: true))?.key, .volumeUp)
        XCTAssertEqual(MediaKey.decode(data1: data(1, down: true))?.key, .volumeDown)
        XCTAssertEqual(MediaKey.decode(data1: data(7, down: true))?.key, .mute)
        XCTAssertEqual(MediaKey.decode(data1: data(2, down: true))?.key, .brightnessUp)
        XCTAssertEqual(MediaKey.decode(data1: data(3, down: true))?.key, .brightnessDown)
        XCTAssertEqual(MediaKey.decode(data1: data(0, down: false))?.down, false)
        XCTAssertEqual(MediaKey.decode(data1: data(0, down: true, repeating: true))?.repeating, true)
        XCTAssertNil(MediaKey.decode(data1: data(16, down: true)), "play/pause stays with macOS")
    }

    func testBatteryEvents() {
        let low = BatteryState(percent: 21, onAC: false, charging: false, charged: false)
        func with(_ s: BatteryState, _ change: (inout BatteryState) -> Void) -> BatteryState {
            var s = s; change(&s); return s
        }
        XCTAssertNil(BatteryEvent.change(from: nil, to: low), "nothing at launch")
        XCTAssertEqual(BatteryEvent.change(from: low, to: with(low) { $0.onAC = true; $0.charging = true }), .pluggedIn)
        XCTAssertEqual(BatteryEvent.change(from: low, to: with(low) { $0.percent = 20 }), .low)
        XCTAssertNil(BatteryEvent.change(from: with(low) { $0.percent = 19 }, to: with(low) { $0.percent = 18 }))
        XCTAssertEqual(BatteryEvent.change(from: with(low) { $0.percent = 11 }, to: with(low) { $0.percent = 10 }), .low)
        let charging = BatteryState(percent: 99, onAC: true, charging: true, charged: false)
        XCTAssertEqual(BatteryEvent.change(from: charging, to: with(charging) { $0.percent = 100; $0.charged = true }), .charged)
        XCTAssertNil(BatteryEvent.change(from: charging, to: with(charging) { $0.onAC = false }), "unplugging is quiet")
        XCTAssertNil(BatteryEvent.change(from: with(low) { $0.onAC = true; $0.percent = 21 },
                                         to: with(low) { $0.onAC = true; $0.percent = 20 }), "no low warning on power")
    }

    func testALevelShowsInTheEarsThenGoesAway() {
        var n = NotchInteraction()
        let before = n.presentation(hasContent: true)
        XCTAssertEqual(n.handle(.hudShown(1.6)), [.cancel(.peekEnd), .start(.hudEnd, after: 1.6)])
        XCTAssertEqual(n.presentation(hasContent: true), .hud)
        XCTAssertEqual(n.handle(.hudShown(1.6)), [.cancel(.peekEnd), .start(.hudEnd, after: 1.6)], "another press restarts the timer")
        _ = n.handle(.timerFired(.hudEnd))
        XCTAssertEqual(n.presentation(hasContent: true), before)
    }

    func testTheKeyOpensAndClosesTheNotch() {
        var n = NotchInteraction()
        _ = n.handle(.toggled)
        XCTAssertEqual(n.presentation(hasContent: true), .expanded)
        _ = n.handle(.toggled)
        XCTAssertEqual(n.presentation(hasContent: true), .compact)
        _ = n.handle(.hudShown(1.6))
        XCTAssertEqual(n.handle(.toggled), [.cancel(.hoverDwell), .cancel(.peekEnd), .cancel(.exitGrace), .cancel(.hudEnd)])
        XCTAssertEqual(n.presentation(hasContent: true), .expanded)
    }

    func testAKeyOpenedNotchStaysOpenUntilClosed() {
        var n = NotchInteraction()
        let effects = n.handle(.toggled)
        XCTAssertFalse(effects.contains { if case .start = $0 { return true }; return false }, "no timer closes it")
        _ = n.handle(.clickedOutside)
        XCTAssertEqual(n.presentation(hasContent: true), .compact)
    }

    func testALevelNeverCoversTheOpenNotch() {
        var n = NotchInteraction()
        _ = n.handle(.clicked)
        let open = n.presentation(hasContent: true)
        XCTAssertEqual(n.handle(.hudShown(1.6)), [])
        XCTAssertEqual(n.presentation(hasContent: true), open)
    }
}

final class NotchNoticeTests: XCTestCase {
    func testANoticeOpensTheNotchAndLeavesOnItsOwn() {
        var n = NotchInteraction()
        let before = n.presentation(hasContent: true)
        XCTAssertEqual(n.handle(.noticeShown(8)).last, .start(.noticeEnd, after: 8))
        XCTAssertEqual(n.presentation(hasContent: true), .notice)
        XCTAssertEqual(n.presentation(hasContent: false), .notice, "shows on a screen with no content too")
        _ = n.handle(.timerFired(.noticeEnd))
        XCTAssertEqual(n.presentation(hasContent: true), before)
    }

    func testANoticeWaitsWhileThePointerIsOnIt() {
        var n = NotchInteraction()
        _ = n.handle(.noticeShown(8))
        XCTAssertEqual(n.handle(.pointerEntered), [.cancel(.noticeEnd)])
        XCTAssertEqual(n.handle(.timerFired(.noticeEnd)), [])
        XCTAssertEqual(n.presentation(hasContent: true), .notice)
        XCTAssertEqual(n.handle(.pointerExited), [.start(.noticeEnd, after: NotchInteraction.noticeLinger)])
        XCTAssertEqual(n.handle(.clicked), [.cancel(.noticeEnd)], "a click dismisses it")
        XCTAssertEqual(n.presentation(hasContent: true), .compact)
    }

    func testANoticeTakesOverTheOpenNotchButNotADrop() {
        var n = NotchInteraction()
        _ = n.handle(.toggled)
        _ = n.handle(.noticeShown(8))
        XCTAssertEqual(n.phase, .noticing)
        var d = NotchInteraction()
        _ = d.handle(.fileDragEntered)
        _ = d.handle(.noticeShown(8))
        XCTAssertEqual(d.phase, .dropping)
    }

    func testOnlyWarningsAndErrorsMakeASound() {
        XCTAssertNil(ConfigNoticeController.soundName(.info))
        XCTAssertNotNil(ConfigNoticeController.soundName(.warning))
        XCTAssertNotNil(ConfigNoticeController.soundName(.error))
        for kind in [ConfigNoticeController.Kind.warning, .error] {
            XCTAssertNotNil(NSSound(named: NSSound.Name(ConfigNoticeController.soundName(kind)!)), "a system sound")
        }
    }
}
