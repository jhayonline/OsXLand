import XCTest
import Carbon
import IOKit
@testable import OsXLand

final class PhysicalKeyHoldStateTests: XCTestCase {
    func testOneKeyboardDownThenUpReleases() {
        var hold = PhysicalKeyHoldState()
        XCTAssertFalse(hold.keyChanged(device: 1, isDown: true))
        XCTAssertTrue(hold.isHeld)
        XCTAssertTrue(hold.keyChanged(device: 1, isDown: false))
        XCTAssertFalse(hold.isHeld)
    }

    func testHeldOnTwoKeyboardsStaysHeldUntilBothAreUp() {
        var hold = PhysicalKeyHoldState()
        hold.keyChanged(device: 1, isDown: true)
        hold.keyChanged(device: 2, isDown: true)
        XCTAssertFalse(hold.keyChanged(device: 1, isDown: false))
        XCTAssertTrue(hold.isHeld)
        XCTAssertTrue(hold.keyChanged(device: 2, isDown: false))
        XCTAssertFalse(hold.isHeld)
    }

    func testRemovingTheHoldingKeyboardReleases() {
        var hold = PhysicalKeyHoldState()
        hold.keyChanged(device: 7, isDown: true)
        XCTAssertTrue(hold.deviceRemoved(7))
        XCTAssertFalse(hold.isHeld)
    }

    func testRemovingAnotherKeyboardKeepsTheHold() {
        var hold = PhysicalKeyHoldState()
        hold.keyChanged(device: 1, isDown: true)
        hold.keyChanged(device: 2, isDown: true)
        XCTAssertFalse(hold.deviceRemoved(2))
        XCTAssertFalse(hold.deviceRemoved(3))
        XCTAssertEqual(hold.holders, [1])
    }

    func testUpWithoutDownIsNotARelease() {
        var hold = PhysicalKeyHoldState()
        XCTAssertFalse(hold.keyChanged(device: 1, isDown: false))
        XCTAssertFalse(hold.deviceRemoved(1))
    }

    func testRepeatedDownFromOneKeyboardNeedsOneUp() {
        var hold = PhysicalKeyHoldState()
        hold.keyChanged(device: 1, isDown: true)
        hold.keyChanged(device: 1, isDown: true)
        XCTAssertTrue(hold.keyChanged(device: 1, isDown: false))
    }

    func testResetForgetsEveryHolder() {
        var hold = PhysicalKeyHoldState()
        hold.keyChanged(device: 1, isDown: true)
        hold.keyChanged(device: 2, isDown: true)
        hold.reset()
        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(hold.keyChanged(device: 1, isDown: false))
    }
}

private final class FakePhysicalCapsLock: PhysicalCapsLockReading {
    var isActive = false
    var isCapsLockDown = false
    var onRelease: (() -> Void)?
    var onPress: (() -> Void)?
    var startResult = kIOReturnSuccess
    var startCount = 0
    var stopCount = 0
    var resetCount = 0

    func start(on runLoop: CFRunLoop) -> IOReturn {
        startCount += 1
        if startResult == kIOReturnSuccess { isActive = true }
        return startResult
    }

    func stop() {
        stopCount += 1
        isActive = false
        isCapsLockDown = false
    }

    func reset() {
        resetCount += 1
        isCapsLockDown = false
    }

    func press() {
        isCapsLockDown = true
        onPress?()
    }

    func release() {
        isCapsLockDown = false
        onRelease?()
    }
}

final class HotkeyManagerPhysicalCapsLockTests: XCTestCase {
    private var physical: FakePhysicalCapsLock!
    private var granted = true
    private var manager: HotkeyManager!
    private let chordKey = UInt16(kVK_ANSI_H)
    private var clock: TimeInterval = 100
    private var toggles = 0

    override func setUp() {
        super.setUp()
        physical = FakePhysicalCapsLock()
        granted = true
        clock = 100
        toggles = 0
        manager = HotkeyManager(physicalKeys: physical, hasKeyboardAccess: { [unowned self] in self.granted },
                                now: { [unowned self] in self.clock },
                                toggleCapsLock: { [unowned self] in self.toggles += 1 })
        manager.updateKeybinds([Keybind(keyCode: chordKey, modifiers: .superKey, action: .toggleFloating)])
        manager.updateSuperKey(.capsLock)
    }

    override func tearDown() {
        manager = nil
        physical = nil
        super.tearDown()
    }

    private func key(_ code: UInt16, down: Bool) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = []
        return event
    }

    private func pressSuper(_ superKey: SuperKey = .capsLock, down: Bool) {
        XCTAssertNil(manager.handleEvent(down ? .keyDown : .keyUp, key(superKey.keyCode, down: down)),
                     "the SUPER key is always swallowed")
    }

    private func chordFires() -> Bool {
        manager.handleEvent(.keyDown, key(chordKey, down: true)) == nil
    }

    private func startMonitor() {
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertTrue(physical.isActive)
    }

    func testF18ReleaseIsIgnoredWhileCapsLockIsPhysicallyHeld() {
        startMonitor()
        physical.isCapsLockDown = true
        pressSuper(down: true)
        XCTAssertTrue(chordFires())
        pressSuper(down: false)
        XCTAssertTrue(chordFires(), "SUPER should still be held")
    }

    func testPhysicalReleaseEndsSuperAfterAnIgnoredRelease() {
        startMonitor()
        physical.isCapsLockDown = true
        pressSuper(down: true)
        pressSuper(down: false)
        physical.release()
        XCTAssertFalse(chordFires(), "SUPER should end on the physical release")
    }

    func testNormalPressEndsOnThePhysicalReleaseFirst() {
        startMonitor()
        physical.isCapsLockDown = true
        pressSuper(down: true)
        physical.release()
        XCTAssertFalse(chordFires())
        pressSuper(down: false)
        XCTAssertFalse(chordFires())
    }

    func testSuperKeyUpCallbackFiresOnceForAnIgnoredThenPhysicalRelease() {
        startMonitor()
        var ups = 0
        manager.onSuperKeyUp = { ups += 1 }
        physical.isCapsLockDown = true
        pressSuper(down: true)
        pressSuper(down: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(ups, 0)
        physical.release()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(ups, 1)
    }

    func testWithoutTheMonitorF18ReleaseEndsSuperAsBefore() {
        granted = false
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertFalse(physical.isActive)
        XCTAssertEqual(physical.startCount, 0, "no keyboard is opened without access")
        physical.isCapsLockDown = true
        pressSuper(down: true)
        pressSuper(down: false)
        XCTAssertFalse(chordFires())
    }

    func testNonCapsLockSuperKeyIgnoresPhysicalState() {
        manager.updateSuperKey(.rightCommand)
        physical.isActive = true
        physical.isCapsLockDown = true
        let command = UInt16(kVK_RightCommand)
        func setCommand(down: Bool) {
            let event = key(command, down: down)
            event.flags = down ? .maskCommand : []
            XCTAssertNil(manager.handleEvent(.flagsChanged, event))
        }
        func chordWithCommand() -> Bool {
            let event = key(chordKey, down: true)
            event.flags = .maskCommand
            return manager.handleEvent(.keyDown, event) == nil
        }
        setCommand(down: true)
        XCTAssertTrue(chordWithCommand())
        setCommand(down: false)
        XCTAssertFalse(chordFires(), "the held Caps Lock answer must not keep Command held")

        setCommand(down: true)
        physical.release()
        XCTAssertTrue(chordWithCommand())
    }

    private func assertChordsWhileHeld(_ plain: SuperKey, file: StaticString = #filePath, line: UInt = #line) {
        manager.updateSuperKey(plain)
        var fired: [Action] = []
        manager.onAction = { fired.append($0) }

        pressSuper(plain, down: true)
        XCTAssertTrue(chordFires(), "\(plain.rawValue)+H must be swallowed as a chord", file: file, line: line)
        XCTAssertTrue(chordFires(), "\(plain.rawValue) is still held", file: file, line: line)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(fired, [.toggleFloating, .toggleFloating], file: file, line: line)

        pressSuper(plain, down: false)
        XCTAssertFalse(chordFires(), "the keyUp ends \(plain.rawValue) as SUPER", file: file, line: line)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(fired.count, 2, "a plain H runs nothing", file: file, line: line)
    }

    func testF13SuperKeyChordFiresAndKeyUpEndsIt() {
        assertChordsWhileHeld(.f13)
    }

    func testBackslashSuperKeyChordFiresAndKeyUpEndsIt() {
        assertChordsWhileHeld(.backslash)
    }

    func testEveryOtherPlainSuperKeyChordFires() {
        for plain in [SuperKey.f14, .f15, .f16, .f17, .f18, .f19, .f20, .tab, .grave] {
            assertChordsWhileHeld(plain)
        }
    }

    func testTapInterruptionResetEndsAPlainSuperKeyPress() {
        manager.updateSuperKey(.f13)
        pressSuper(.f13, down: true)
        manager.resetTrackingAfterTapInterruption()
        XCTAssertFalse(chordFires())
    }

    func testTapInterruptionResetClearsHeldState() {
        startMonitor()
        physical.isCapsLockDown = true
        pressSuper(down: true)
        pressSuper(down: false)
        manager.resetTrackingAfterTapInterruption()
        XCTAssertEqual(physical.resetCount, 1)
        XCTAssertFalse(physical.isCapsLockDown)
        XCTAssertFalse(chordFires())
    }

    func testRevokedAccessStopsTheMonitorAndEndsAnIgnoredPress() {
        startMonitor()
        physical.isCapsLockDown = true
        pressSuper(down: true)
        pressSuper(down: false)
        granted = false
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertFalse(physical.isActive)
        XCTAssertFalse(chordFires(), "no physical up is coming, so SUPER must not stay held")
    }

    func testMonitorRunsOnlyWhileCapsLockIsTheSuperKey() {
        startMonitor()
        XCTAssertEqual(physical.startCount, 1)
        manager.updateSuperKey(.tab)
        XCTAssertFalse(physical.isActive)
        XCTAssertEqual(physical.stopCount, 1)

        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertFalse(physical.isActive, "Tab never opens the keyboards")

        manager.updateSuperKey(.capsLock)
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertTrue(physical.isActive)
        XCTAssertEqual(physical.startCount, 2)
    }

    func testGrantAfterLaunchStartsTheMonitorOnTheNextRefresh() {
        granted = false
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertFalse(physical.isActive)
        granted = true
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertTrue(physical.isActive)
    }

    func testOpenFailureKeepsTheOldBehaviorAndRetries() {
        physical.startResult = IOReturn(bitPattern: 0xE000_02E2)
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertFalse(physical.isActive)
        physical.isCapsLockDown = true
        pressSuper(down: true)
        pressSuper(down: false)
        XCTAssertFalse(chordFires(), "a failed open must not hold SUPER")

        physical.startResult = kIOReturnSuccess
        manager.refreshPhysicalKeyMonitor(runLoop: CFRunLoopGetCurrent())
        XCTAssertTrue(physical.isActive)
        XCTAssertEqual(physical.startCount, 2)
    }

    private func passes(_ type: CGEventType, _ code: UInt16, flags: CGEventFlags = []) -> Bool {
        let event = key(code, down: type != .keyUp)
        event.flags = flags
        return manager.handleEvent(type, event) != nil
    }

    private func bindPause() {
        manager.updateKeybinds([Keybind(keyCode: chordKey, modifiers: .superKey, action: .toggleTiling)])
    }

    func testPausedCapsLockSuperKeyIsNotSuper() {
        bindPause()
        manager.updateTilingEnabled(false)
        XCTAssertTrue(passes(.keyDown, SuperKey.capsLock.keyCode))
        XCTAssertFalse(chordFires(), "nothing may resume tiling behind a plain key")
        XCTAssertTrue(passes(.keyUp, SuperKey.capsLock.keyCode))
    }

    func testPausingMidPressDropsTheHeldSuper() {
        bindPause()
        pressSuper(down: true)
        manager.updateTilingEnabled(false)
        XCTAssertFalse(chordFires(), "a stuck SUPER would turn a typed key into a resume")
    }

    func testPausedTypingSuperKeyTypesAgain() {
        bindPause()
        for typing in [SuperKey.backslash, .tab, .grave] {
            manager.updateSuperKey(typing)
            manager.updateTilingEnabled(true)
            XCTAssertFalse(passes(.keyDown, typing.keyCode), "\(typing.rawValue) is swallowed while tiling is on")
            XCTAssertFalse(passes(.keyUp, typing.keyCode))

            manager.updateTilingEnabled(false)
            XCTAssertTrue(passes(.keyDown, typing.keyCode), "\(typing.rawValue) types while paused")
            XCTAssertFalse(chordFires(), "\(typing.rawValue) is not SUPER while paused")
            XCTAssertTrue(passes(.keyUp, typing.keyCode))
        }
    }

    func testPausedModifierSuperKeyPassesThroughAndStillResumes() {
        bindPause()
        manager.updateSuperKey(.rightCommand)
        let command = UInt16(kVK_RightCommand)

        XCTAssertFalse(passes(.flagsChanged, command, flags: .maskCommand), "swallowed while tiling is on")
        XCTAssertFalse(passes(.flagsChanged, command))

        manager.updateTilingEnabled(false)
        XCTAssertTrue(passes(.flagsChanged, command, flags: .maskCommand), "paused: macOS gets the key back")
        XCTAssertFalse(passes(.keyDown, chordKey, flags: .maskCommand), "SUPER+P still resumes")
        XCTAssertTrue(passes(.flagsChanged, command))
        XCTAssertTrue(passes(.keyDown, chordKey), "released: a plain key again")
    }

    private func tap(_ superKey: SuperKey = .capsLock, hold: TimeInterval = 0.05, gap: TimeInterval = 0.1) {
        pressSuper(superKey, down: true)
        clock += hold
        pressSuper(superKey, down: false)
        clock += gap
    }

    func testDoubleTapTogglesCapsLockOnlyWhenTheSettingIsOn() {
        tap(); tap()
        XCTAssertEqual(toggles, 0, "off by default")

        manager.updateDoubleTapCapsLock(true)
        tap(); tap()
        XCTAssertEqual(toggles, 1)
    }

    func testOneTapOrSlowTapsDoNotToggle() {
        manager.updateDoubleTapCapsLock(true)
        tap()
        XCTAssertEqual(toggles, 0)
        clock += 1
        tap(gap: 0.31)
        tap()
        XCTAssertEqual(toggles, 0, "the second tap came too late; it starts a new pair")
        tap()
        XCTAssertEqual(toggles, 1)
    }

    func testAHoldIsNotATap() {
        manager.updateDoubleTapCapsLock(true)
        tap(hold: 0.4); tap()
        XCTAssertEqual(toggles, 0)
        clock += 1
        tap(); tap(hold: 0.4)
        XCTAssertEqual(toggles, 0)
    }

    func testFastChordsDoNotToggle() {
        manager.updateDoubleTapCapsLock(true)
        for _ in 0..<2 {
            pressSuper(down: true)
            XCTAssertTrue(chordFires())
            clock += 0.05
            pressSuper(down: false)
            clock += 0.05
        }
        tap()
        pressSuper(down: true)
        XCTAssertTrue(chordFires())
        pressSuper(down: false)
        XCTAssertEqual(toggles, 0)
    }

    func testAKeyBetweenTheTapsStartsOver() {
        manager.updateDoubleTapCapsLock(true)
        tap()
        XCTAssertFalse(chordFires(), "a plain H")
        tap()
        XCTAssertEqual(toggles, 0)
        tap()
        XCTAssertEqual(toggles, 1, "the tap after the key was the first of a new pair")
    }

    func testFourTapsToggleTwice() {
        manager.updateDoubleTapCapsLock(true)
        tap(); tap(); tap(); tap()
        XCTAssertEqual(toggles, 2)
    }

    func testAResetBetweenTheTapsStartsOver() {
        manager.updateDoubleTapCapsLock(true)
        tap()
        pressSuper(down: true)
        manager.resetTrackingAfterTapInterruption()
        XCTAssertEqual(toggles, 0)
        tap()
        XCTAssertEqual(toggles, 0)
    }

    func testThePhysicalReleaseCountsOnce() {
        manager.updateDoubleTapCapsLock(true)
        startMonitor()
        for _ in 0..<2 {
            physical.isCapsLockDown = true
            pressSuper(down: true)
            clock += 0.05
            physical.release()
            pressSuper(down: false)
            clock += 0.05
        }
        XCTAssertEqual(toggles, 1)
    }

    func testDoubleTapWorksForAModifierSuperKey() {
        manager.updateDoubleTapCapsLock(true)
        manager.updateSuperKey(.rightCommand)
        let command = UInt16(kVK_RightCommand)
        for step in 0..<4 {
            let down = step.isMultiple(of: 2)
            let event = key(command, down: down)
            event.flags = down ? .maskCommand : []
            XCTAssertNil(manager.handleEvent(.flagsChanged, event))
            clock += 0.05
        }
        XCTAssertEqual(toggles, 1)
    }

    func testDoubleTapDoesNothingWhilePaused() {
        manager.updateDoubleTapCapsLock(true)
        manager.updateSuperKey(.rightCommand)
        manager.updateTilingEnabled(false)
        let command = UInt16(kVK_RightCommand)
        for step in 0..<4 {
            let down = step.isMultiple(of: 2)
            let event = key(command, down: down)
            event.flags = down ? .maskCommand : []
            _ = manager.handleEvent(.flagsChanged, event)
            clock += 0.05
        }
        XCTAssertEqual(toggles, 0)
    }

    func testResumingMakesTheSuperKeySuperAgain() {
        manager.updateTilingEnabled(false)
        manager.updateTilingEnabled(true)
        pressSuper(down: true)
        XCTAssertTrue(chordFires())
        pressSuper(down: false)
    }
}

final class HotkeyManagerMissedPressTests: XCTestCase {
    private var physical: FakePhysicalCapsLock!
    private var manager: HotkeyManager!
    private var clock: TimeInterval = 100
    private var scheduled: [(delay: TimeInterval, work: () -> Void)] = []
    private var misses: [SuperMissWatch.Miss] = []

    override func setUp() {
        super.setUp()
        physical = FakePhysicalCapsLock()
        clock = 100
        scheduled = []
        misses = []
        manager = HotkeyManager(physicalKeys: physical, hasKeyboardAccess: { true },
                                now: { [unowned self] in self.clock },
                                toggleCapsLock: {},
                                scheduleMissCheck: { [unowned self] delay, work in
                                    self.scheduled.append((delay, work))
                                })
        manager.updateSuperKey(.capsLock)
        manager.onSuperMiss = { [unowned self] in self.misses.append($0) }
    }

    override func tearDown() {
        manager = nil
        physical = nil
        super.tearDown()
    }

    private func pressSuper(down: Bool) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(SuperKey.capsLock.keyCode), keyDown: down)!
        event.flags = []
        _ = manager.handleEvent(down ? .keyDown : .keyUp, event)
    }

    private func runChecks(after seconds: TimeInterval = SuperMissWatch.grace) {
        clock += seconds
        let due = scheduled
        scheduled = []
        due.forEach { $0.work() }
    }

    func testPressFollowedByF18IsNoMiss() {
        physical.press()
        XCTAssertEqual(scheduled.map(\.delay), [SuperMissWatch.grace])
        clock += 0.01
        pressSuper(down: true)
        runChecks()
        XCTAssertTrue(misses.isEmpty)
    }

    func testF18BeforeTheKeyboardCallbackIsNoMiss() {
        pressSuper(down: true)
        physical.press()
        XCTAssertTrue(scheduled.isEmpty, "a key already held as SUPER can't miss")
    }

    func testPressWithNoF18IsAMiss() {
        physical.press()
        runChecks()
        XCTAssertEqual(misses.count, 1)
        XCTAssertTrue(misses[0].startsEpisode)
        XCTAssertTrue(misses[0].log)
    }

    func testPausedPressIsNotWatched() {
        manager.updateTilingEnabled(false)
        physical.press()
        XCTAssertTrue(scheduled.isEmpty, "paused, Caps Lock has no remap to wait for")
    }

    func testOtherSuperKeyIsNotWatched() {
        manager.updateSuperKey(.f18)
        manager.onSuperMiss = { [unowned self] in self.misses.append($0) }
        physical.press()
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testPauseBeforeTheCheckDropsIt() {
        physical.press()
        manager.updateTilingEnabled(false)
        runChecks()
        XCTAssertTrue(misses.isEmpty)
    }

    func testSecureInputNoticeOncePerRun() {
        physical.press()
        runChecks()
        XCTAssertTrue(manager.claimSecureInputNotice())
        physical.press()
        runChecks(after: 0.5)
        XCTAssertEqual(misses.count, 2)
        XCTAssertFalse(misses[1].startsEpisode)
        XCTAssertFalse(manager.claimSecureInputNotice(), "one notice per run of misses")
        pressSuper(down: true)
        pressSuper(down: false)
        clock += 5
        physical.isCapsLockDown = false
        physical.press()
        runChecks()
        XCTAssertTrue(misses[2].startsEpisode)
        XCTAssertTrue(manager.claimSecureInputNotice())
    }
}

final class HotkeyManagerNativeModifierTests: XCTestCase {
    private var manager: HotkeyManager!
    private let leftOption = UInt16(kVK_Option)
    private let rightOption = UInt16(kVK_RightOption)
    private let oneKey = UInt16(kVK_ANSI_1)

    private var leftOptionFlags: CGEventFlags {
        CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICELALTKEYMASK))
    }

    private var rightOptionFlags: CGEventFlags {
        CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
    }

    private var bothOptionFlags: CGEventFlags {
        CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue
            | UInt64(NX_DEVICELALTKEYMASK)
            | UInt64(NX_DEVICERALTKEYMASK))
    }

    override func setUp() {
        super.setUp()
        manager = HotkeyManager(physicalKeys: FakePhysicalCapsLock(), hasKeyboardAccess: { false })
        manager.updateKeybinds([
            Keybind(keyCode: oneKey, modifiers: .superKey, action: .switchWorkspace(1)),
            Keybind(keyCode: oneKey, modifiers: [.superKey, .option], action: .switchWorkspace(2))
        ])
        manager.updateSuperKey(.leftOption)
    }

    override func tearDown() {
        manager = nil
        super.tearDown()
    }

    private func send(_ type: CGEventType, _ keyCode: UInt16, flags: CGEventFlags) -> CGEvent? {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: type != .keyUp)!
        event.flags = flags
        return manager.handleEvent(type, event)
    }

    func testStaleKeyDownClearDoesNotInvertNextLeftOptionPress() {
        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: []), "plain 1 passes through")

        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNil(send(.keyDown, oneKey, flags: leftOptionFlags), "Left Option+1 must still match SUPER+1")

        XCTAssertNil(send(.flagsChanged, leftOption, flags: []))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: []), "plain 1 passes through after release")
    }

    func testDroppedReleaseFollowedImmediatelyByPressDoesNotInvert() {
        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNil(send(.keyDown, oneKey, flags: leftOptionFlags), "SUPER must stay down on a second press")

        XCTAssertNil(send(.flagsChanged, leftOption, flags: []))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: []))
    }

    func testDroppedPressFollowedByReleaseDoesNotEngageSuper() {
        XCTAssertNil(send(.flagsChanged, leftOption, flags: []))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: []), "an orphan release must not set superKeyDown")

        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNil(send(.keyDown, oneKey, flags: leftOptionFlags))
    }

    func testBothOptionKeysDistinguishLeftSuperFromRightOption() {
        var fired: [Action] = []
        manager.onAction = { fired.append($0) }

        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNil(send(.keyDown, oneKey, flags: leftOptionFlags))

        XCTAssertNotNil(send(.flagsChanged, rightOption, flags: bothOptionFlags))
        XCTAssertNil(send(.keyDown, oneKey, flags: bothOptionFlags))

        XCTAssertNil(send(.flagsChanged, leftOption, flags: rightOptionFlags))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: rightOptionFlags), "Right Option+1 belongs to macOS")

        XCTAssertNotNil(send(.flagsChanged, rightOption, flags: []))

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(fired, [.switchWorkspace(1), .switchWorkspace(2)])
    }

    func testDroppedSiblingReleaseDoesNotPoisonLeftOptionChords() {
        var fired: [Action] = []
        manager.onAction = { fired.append($0) }

        XCTAssertNotNil(send(.flagsChanged, rightOption, flags: rightOptionFlags))

        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNil(send(.keyDown, oneKey, flags: leftOptionFlags))

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(fired, [.switchWorkspace(1)])
    }

    func testSiblingFlagsChangedClearsStaleSuperKeyDown() {
        XCTAssertNil(send(.flagsChanged, leftOption, flags: leftOptionFlags))
        XCTAssertNotNil(send(.flagsChanged, rightOption, flags: rightOptionFlags))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: rightOptionFlags), "Right Option+1 passes through, not SUPER+Option+1")
    }

    func testSyntheticFlagsWithoutDeviceBitsSurviveDroppedRelease() {
        XCTAssertNil(send(.flagsChanged, leftOption, flags: .maskAlternate))
        XCTAssertNil(send(.flagsChanged, leftOption, flags: .maskAlternate))
        XCTAssertNil(send(.keyDown, oneKey, flags: .maskAlternate), "must stay down when generic flag is set")

        XCTAssertNil(send(.flagsChanged, leftOption, flags: []))
        XCTAssertNotNil(send(.keyDown, oneKey, flags: []))
    }
}
