import Cocoa
import XCTest
@testable import OsXLand

final class WorkspaceRevealRepairTests: XCTestCase {
    private var screen: RevealScreen!
    private var workspaceManager: WorkspaceManager!
    private var stateCache: WindowStateCache!
    private var orchestrator: WorkspaceOrchestrator!
    private var revealMissed = 0
    private var marked: [[CGWindowID]] = []
    private var retries: [() -> Void] = []
    private var appAnswers = false
    private var appAsks = 0
    private var parked: [CGWindowID: RevealWindow] = [:]
    private var visible: Int!
    private var hidden: Int!
    private var display: DisplayManager!
    private var border: FocusBorder!
    private var focus: FocusStateController!
    private var suppressions: SuppressionRegistry!
    private var engine: TilingEngine!
    private let tileWrites = TileWrites()
    private let saved = CGRect(x: 100, y: 120, width: 600, height: 400)

    override func setUpWithError() throws {
        let screen = RevealScreen()
        self.screen = screen
        let display = DisplayManager(screenSource: { [screen] })
        self.display = display
        suppressions = SuppressionRegistry()
        workspaceManager = WorkspaceManager(displayManager: display)
        workspaceManager.initializeMonitors()
        stateCache = WindowStateCache()
        let border = FocusBorder()
        self.border = border
        focus = FocusStateController(focusBorder: border)
        engine = TilingEngine(displayManager: display,
                              frameSizingIOFactory: { [tileWrites] _, generation in tileWrites.io(generation) })
        orchestrator = WorkspaceOrchestrator(
            workspaceManager: workspaceManager, tilingEngine: engine,
            accessibility: AccessibilityManager(), displayManager: display,
            cursorManager: CursorManager(), stateCache: stateCache,
            focusController: focus, focusBorder: border,
            dimmingOverlay: DimmingOverlay(), suppressions: suppressions,
            revalidation: MinimaRevalidation())
        orchestrator.screenUnderCursor = { [unowned self] in self.screen }
        orchestrator.onRevealMissed = { [unowned self] in self.revealMissed += 1 }
        orchestrator.onFloatersRevealed = { [unowned self] in self.marked.append($0.map(\.windowID)) }
        orchestrator.scheduleRevealRetry = { [unowned self] _, retry in self.retries.append(retry) }
        orchestrator.revealRetryWindows = { [unowned self] ids, _ in
            self.appAsks += 1
            return self.appAnswers ? ids.compactMap { self.parked[$0] } : nil
        }

        visible = workspaceManager.workspaceForScreen(screen)
        let others = workspaceManager.workspacesAnchoredTo(screen).filter { $0 != visible }.sorted()
        try XCTSkipIf(others.isEmpty, "needs another workspace anchored to this screen")
        hidden = others[0]
    }

    private func parkedFloater(id: CGWindowID, on workspace: Int) -> RevealWindow {
        let window = RevealWindow(id: id, frame: CGRect(origin: workspaceManager.hidePosition(),
                                                       size: saved.size))
        workspaceManager.assignWindow(id, toWorkspace: workspace)
        workspaceManager.setSavedFloatingFrame(saved, for: id)
        stateCache.floatingWindowIDs.insert(id)
        stateCache.windowOwners[id] = window.ownerPID
        window.isFloating = true
        parked[id] = window
        return window
    }

    private func stepRetry(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(retries.count, 1, "one retry pending", file: file, line: line)
        retries.removeFirst()()
    }

    func testAFloaterTheSwitchCannotReadIsRevealedOnceItsAppAnswers() {
        let floater = parkedFloater(id: 7311, on: hidden)
        orchestrator.allWindows = { [] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(appAsks, 0, "the walk that just failed is not repeated inside the switch")
        stepRetry()
        XCTAssertEqual(appAsks, 1)
        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved, "still busy")

        appAnswers = true
        stepRetry()

        XCTAssertNil(workspaceManager.savedFloatingFrame(for: floater.windowID),
                     "revealed on the first retry its app answered")
        XCTAssertTrue(retries.isEmpty, "nothing left to retry")
        XCTAssertEqual(marked, [[floater.windowID]], "outlined the moment it came back")
    }

    func testTheRetryDoesNotReadTheTitleOfTheWindowItReveals() {
        let floater = parkedFloater(id: 7314, on: hidden)
        orchestrator.allWindows = { [] }
        orchestrator.switchWorkspace(hidden)

        appAnswers = true
        stepRetry()

        XCTAssertNil(workspaceManager.savedFloatingFrame(for: floater.windowID))
        XCTAssertEqual(floater.titleReads, 0)
    }

    func testTheRetryIsBoundedAndLeavesTheRestToTheRepairPoll() {
        let floater = parkedFloater(id: 7312, on: hidden)
        orchestrator.allWindows = { [] }

        orchestrator.switchWorkspace(hidden)
        for _ in 0..<WorkspaceOrchestrator.revealRetryAttempts { stepRetry() }

        XCTAssertEqual(appAsks, WorkspaceOrchestrator.revealRetryAttempts)
        XCTAssertTrue(retries.isEmpty, "gave up")
        XCTAssertTrue(marked.isEmpty, "nothing revealed, nothing to mark")
        XCTAssertEqual(revealMissed, 2, "the repair poll was asked for all along, and again on giving up")
        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved)
    }

    func testASwitchDropsTheOutlineOfAFloaterItParksAtOnce() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["OSXLAND_HEADLESS_TESTS"] == "1",
                      "hostless run excludes tests that create AppKit panels")
        let floater = RevealWindow(id: 7320, frame: saved)
        workspaceManager.assignWindow(floater.windowID, toWorkspace: visible)
        stateCache.floatingWindowIDs.insert(floater.windowID)
        stateCache.windowOwners[floater.windowID] = floater.ownerPID
        floater.isFloating = true
        orchestrator.allWindows = { [floater] }
        border.primaryScreenHeight = screen.frame.height
        border.setFloaterMarks(.outline)
        border.updateFloatingBorders([floater.windowID: saved], color: NSColor.systemPink.cgColor)
        let glow = try XCTUnwrap(border.currentFloaterGlowLayer(for: floater.windowID))

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(floater.storedFrame.origin, workspaceManager.hidePosition(), "parked")
        XCTAssertNil(border.currentFloaterOutline(for: floater.windowID))
        XCTAssertNil(glow.animation(forKey: "fade"), "gone at once, no fade on the new workspace")
    }

    func testASwitchToAWorkspaceWithWindowsTakesTheOutgoingChromeBeforeThePark() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["OSXLAND_HEADLESS_TESTS"] == "1",
                      "hostless run excludes tests that create AppKit panels")
        let floater = shownWindow(id: 7340, on: visible, floating: true)
        let incoming = shownWindow(id: 7341, on: hidden, floating: false)
        orchestrator.allWindows = { [floater, incoming] }
        border.primaryScreenHeight = screen.frame.height
        border.setFloaterMarks(.outline)
        border.updateFloatingBorders([floater.windowID: saved], color: NSColor.systemPink.cgColor)
        var atPark: (ids: Set<CGWindowID>, parked: Bool, outline: Bool)?
        orchestrator.willParkOutgoing = { [unowned self] ids in
            atPark = (ids, floater.storedFrame.origin == self.workspaceManager.hidePosition(),
                      self.border.currentFloaterOutline(for: floater.windowID) != nil)
        }

        orchestrator.switchWorkspace(hidden)

        let seen = try XCTUnwrap(atPark, "the switch told the stand-ins before the park")
        XCTAssertTrue(seen.ids.contains(floater.windowID))
        XCTAssertFalse(seen.parked, "told before the floater parks")
        XCTAssertFalse(seen.outline, "its outline was already gone")
        XCTAssertEqual(floater.storedFrame.origin, workspaceManager.hidePosition(), "parked")
    }

    func testASwitchTakesTheBracketsOffTheOutgoingTileBeforeTheRetile() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["OSXLAND_HEADLESS_TESTS"] == "1",
                      "hostless run excludes tests that create AppKit panels")
        let outgoing = shownWindow(id: 7350, on: visible, floating: false)
        let incoming = shownWindow(id: 7351, on: hidden, floating: false)
        orchestrator.allWindows = { [outgoing, incoming] }
        let brackets = FocusBrackets()
        brackets.primaryScreenHeight = screen.frame.height
        orchestrator.focusBrackets = brackets
        brackets.show(around: saved, windowID: outgoing.windowID)
        var atRetile: Bool?
        var atFocus: (visible: Bool, pick: CGWindowID)?
        orchestrator.tileAllVisibleSpaces = { _ in atRetile = brackets.isVisible }
        orchestrator.updateFocusBorder = { atFocus = (brackets.isVisible, $0.windowID) }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(atRetile, false, "gone before the retile")
        XCTAssertEqual(atFocus?.visible, false, "nothing left on the old corners")
        XCTAssertEqual(atFocus?.pick, incoming.windowID, "the focus step draws them on the new pick")
    }

    func testASwitchLeavesBracketsOnAWindowThatIsNotLeaving() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["OSXLAND_HEADLESS_TESTS"] == "1",
                      "hostless run excludes tests that create AppKit panels")
        let outgoing = shownWindow(id: 7352, on: visible, floating: false)
        let incoming = shownWindow(id: 7353, on: hidden, floating: false)
        orchestrator.allWindows = { [outgoing, incoming] }
        let brackets = FocusBrackets()
        brackets.primaryScreenHeight = screen.frame.height
        orchestrator.focusBrackets = brackets
        let elsewhere: CGWindowID = 7354
        brackets.show(around: saved, windowID: elsewhere)
        var atRetile: CGWindowID?
        orchestrator.tileAllVisibleSpaces = { _ in atRetile = brackets.trackedWindowID }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(atRetile, elsewhere)
    }

    private func shownWindow(id: CGWindowID, on workspace: Int, floating: Bool) -> RevealWindow {
        let window = RevealWindow(id: id, frame: saved)
        workspaceManager.assignWindow(id, toWorkspace: workspace)
        stateCache.windowOwners[id] = window.ownerPID
        if floating {
            stateCache.floatingWindowIDs.insert(id)
            window.isFloating = true
        }
        return window
    }

    func testComingBackFocusesTheFloaterThatHadFocusWhenTheWorkspaceWasLeft() {
        let tile = shownWindow(id: 7330, on: visible, floating: false)
        let floater = shownWindow(id: 7331, on: visible, floating: true)
        orchestrator.allWindows = { [tile, floater] }
        focus.recordFocus(floater.windowID, reason: "test")

        orchestrator.switchWorkspace(hidden)
        orchestrator.switchWorkspace(visible)

        XCTAssertEqual(focus.lastFocusedID, floater.windowID)
        XCTAssertTrue(orchestrator.departedFocusedFloater.isEmpty, "used once")
    }

    func testComingBackFocusesTheTileThatHadFocusWhenTheWorkspaceWasLeft() {
        let first = shownWindow(id: 7340, on: visible, floating: false)
        let second = shownWindow(id: 7341, on: visible, floating: false)
        orchestrator.allWindows = { [first, second] }
        focus.recordFocus(second.windowID, reason: "test")

        orchestrator.switchWorkspace(hidden)
        orchestrator.switchWorkspace(visible)

        XCTAssertEqual(focus.lastFocusedID, second.windowID)
        XCTAssertTrue(orchestrator.departedFocusedTile.isEmpty, "used once")
    }

    func testSwitchingToTheWorkspaceAlreadyShowingKeepsTheFocusedTile() {
        let first = shownWindow(id: 7342, on: visible, floating: false)
        let second = shownWindow(id: 7343, on: visible, floating: false)
        orchestrator.allWindows = { [first, second] }
        focus.recordFocus(second.windowID, reason: "test")

        orchestrator.switchWorkspace(visible)

        XCTAssertEqual(focus.lastFocusedID, second.windowID)
    }

    func testComingBackDoesNotFocusADepartedFloaterThatIsStillParked() {
        let tile = shownWindow(id: 7334, on: visible, floating: false)
        let floater = shownWindow(id: 7335, on: visible, floating: true)
        orchestrator.allWindows = { [floater, tile] }
        focus.recordFocus(floater.windowID, reason: "test")
        orchestrator.switchWorkspace(hidden)
        XCTAssertNotNil(workspaceManager.savedFloatingFrame(for: floater.windowID), "parked with its frame")

        workspaceManager.isInNativeFullScreen = { $0.windowID == floater.windowID ? nil : false }
        orchestrator.switchWorkspace(visible)

        XCTAssertNotNil(workspaceManager.savedFloatingFrame(for: floater.windowID), "reveal deferred")
        XCTAssertEqual(focus.lastFocusedID, tile.windowID)
        XCTAssertEqual(workspaceManager.pendingRevealFloaters(floating: stateCache.floatingWindowIDs),
                       [floater.windowID], "a quit now puts it back")
    }

    func testComingBackWithATileFocusedKeepsTheUsualPick() {
        let tile = shownWindow(id: 7332, on: visible, floating: false)
        let floater = shownWindow(id: 7333, on: visible, floating: true)
        orchestrator.allWindows = { [floater, tile] }
        focus.recordFocus(floater.windowID, reason: "test")
        orchestrator.switchWorkspace(hidden)
        orchestrator.switchWorkspace(visible)
        focus.recordFocus(tile.windowID, reason: "test")

        orchestrator.switchWorkspace(hidden)
        orchestrator.switchWorkspace(visible)

        XCTAssertEqual(focus.lastFocusedID, tile.windowID)
    }

    func testTheRetryDropsAFloaterWhoseWorkspaceWasHiddenAgain() {
        let floater = parkedFloater(id: 7313, on: hidden)
        orchestrator.allWindows = { [] }
        orchestrator.switchWorkspace(hidden)

        orchestrator.switchWorkspace(visible)
        appAnswers = true
        stepRetry()

        XCTAssertEqual(appAsks, 0, "its app is not asked")
        XCTAssertTrue(retries.isEmpty)
        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved)
    }

    func testAGhostFloaterStartsNoRetry() {
        let floater = parkedFloater(id: 7315, on: hidden)
        stateCache.hiddenWindowIDs.insert(floater.windowID)
        orchestrator.allWindows = { [] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(revealMissed, 0)
        XCTAssertTrue(retries.isEmpty)
    }

    func testAReservedHiddenFloaterStillRetries() {
        let floater = parkedFloater(id: 7316, on: hidden)
        stateCache.hiddenWindowIDs.insert(floater.windowID)
        stateCache.reservedHiddenWindowIDs.insert(floater.windowID)
        orchestrator.allWindows = { [] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(revealMissed, 1)
        XCTAssertEqual(retries.count, 1)
    }

    func testAFloaterTheSwitchCannotReadIsRevealedByTheNextPoll() {
        appAnswers = false
        let floater = parkedFloater(id: 7301, on: hidden)
        orchestrator.allWindows = { [] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(revealMissed, 1, "the missed reveal asks for a repair poll")
        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved,
                       "nothing revealed it: still parked, saved frame kept")

        orchestrator.repairUnrevealedFloaters([floater])

        XCTAssertNil(workspaceManager.savedFloatingFrame(for: floater.windowID),
                     "the reveal repair restored the saved frame")
        XCTAssertEqual(marked, [[floater.windowID]], "outlined by the poll that revealed it")
    }

    func testAFloaterTheSwitchCanReadIsRevealedWithoutARepairPoll() {
        let floater = parkedFloater(id: 7302, on: hidden)
        orchestrator.allWindows = { [floater] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(revealMissed, 0)
        XCTAssertTrue(retries.isEmpty, "no retry for a floater the switch revealed")
        XCTAssertNil(workspaceManager.savedFloatingFrame(for: floater.windowID))
    }

    func testTheRepairLeavesAFloaterThatReadsOnScreenAlone() {
        let floater = parkedFloater(id: 7303, on: visible)
        floater.storedFrame = CGRect(x: 400, y: 300, width: 600, height: 400)

        orchestrator.repairUnrevealedFloaters([floater])

        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved)
        XCTAssertTrue(marked.isEmpty)
    }

    func testTheSwitchIsNotSettledWhileItsRetileRuns() {
        var settledDuringRetile: Bool?
        orchestrator.tileAllVisibleSpaces = { [unowned self] _ in
            settledDuringRetile = self.orchestrator.isSwitchSettled
        }
        XCTAssertTrue(orchestrator.isSwitchSettled)

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(settledDuringRetile, false)
        XCTAssertTrue(orchestrator.isSwitchSettled)
        XCTAssertTrue(suppressions.isHeldOnlyByWorkspaceSwitch(.workspaceTransition),
                      "the switch's hold is its own")
    }

    func testTheSwitchIsNotSettledWhileAFloaterRevealIsRetried() {
        _ = parkedFloater(id: 7320, on: hidden)
        orchestrator.allWindows = { [] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertFalse(orchestrator.isSwitchSettled, "the retry still writes a frame")
        appAnswers = true
        stepRetry()
        XCTAssertTrue(orchestrator.isSwitchSettled)
    }

    func testACreateDuringTheSwitchHoldIsAdmittedAfterTheSwitchAndBeforeTheHoldEnds() {
        let floater = parkedFloater(id: 7321, on: hidden)
        stateCache.knownWindowIDs.insert(floater.windowID)
        orchestrator.allWindows = { [] }
        let discovery = WindowDiscoveryService(
            stateCache: stateCache, accessibility: AccessibilityManager(), displayManager: display,
            workspaceManager: workspaceManager, bundleIDForPID: { _ in nil }, isWindowSizeSettable: { _ in true })
        let clock = StepClock()
        var polls = 0
        var admitted: [CGWindowID] = []
        let scheduler = PollingScheduler(periodicInterval: 1000) { polls += 1 }
        clock.install(on: scheduler)
        scheduler.isSuppressed = { [unowned self] in self.suppressions.isSuppressed(.workspaceTransition) }
        scheduler.admitsNewWindowsDuringHold = { [unowned self] in
            SwitchHoldAdmission.allows(
                heldOnlyBySwitch: self.suppressions.isHeldOnlyByWorkspaceSwitch(.workspaceTransition),
                switchSettled: self.orchestrator.isSwitchSettled, mouseButtonDown: false,
                finishingDrag: false, displayTransitionPending: false, sessionInterrupted: false)
        }
        let newcomer = makeWindow(id: 8101, pid: 9877)
        scheduler.onAdmitDuringHold = {
            let changes = discovery.computeAdmissions(snapshot: [floater, newcomer], excludedBundleIDs: [])
            admitted += changes.newWindows.map(\.windowID)
        }
        scheduler.start()
        defer { scheduler.stop() }

        orchestrator.switchWorkspace(hidden)
        scheduler.schedule(after: 0.2, trigger: .create, trailing: true)
        clock.advance(by: 0.6)
        XCTAssertTrue(admitted.isEmpty, "the switch is still revealing a floater")

        appAnswers = true
        stepRetry()
        clock.advance(by: 0.3)

        XCTAssertEqual(admitted, [8101])
        XCTAssertTrue(suppressions.isSuppressed(.workspaceTransition), "before the hold ended")
        XCTAssertEqual(polls, 0, "the full poll still waits out the hold")
        XCTAssertEqual(workspaceManager.workspaceFor(floater.windowID), hidden)
        XCTAssertEqual(stateCache.knownWindowIDs, [floater.windowID, 8101])
        XCTAssertTrue(stateCache.hiddenWindowIDs.isEmpty)

        suppressions.clear(.workspaceTransition)
        clock.advance(by: 0.4)
        XCTAssertEqual(polls, 1, "the full poll runs once the hold ends")
        XCTAssertEqual(admitted, [8101])
    }

    private func heldTileSetup(walkReadsHeld: @escaping () -> Bool = { true })
        -> (answering: RevealWindow, busy: RevealWindow) {
        let answering = RevealWindow(id: 7401, frame: CGRect(origin: workspaceManager.hidePosition(),
                                                             size: saved.size))
        let busy = RevealWindow(id: 7402, frame: CGRect(origin: workspaceManager.hidePosition(),
                                                        size: saved.size))
        for w in [answering, busy] {
            workspaceManager.assignWindow(w.windowID, toWorkspace: hidden)
            stateCache.windowOwners[w.windowID] = w.ownerPID
            tileWrites.frames[w.windowID] = w.storedFrame
        }
        parked[busy.windowID] = busy
        XCTAssertTrue(engine.tileWindows([answering, busy], onWorkspace: hidden, screen: screen).published)
        for w in [answering, busy] { tileWrites.frames[w.windowID] = w.storedFrame }
        tileWrites.written = []

        let readsBusy = { [unowned self] in self.appAnswers && walkReadsHeld() }
        orchestrator.allWindows = { readsBusy() ? [answering, busy] : [answering] }
        orchestrator.unreadableWindowIDs = { readsBusy() ? [] : [busy.windowID] }
        engine.heldWindowIDsSource = { [unowned self] in
            self.orchestrator.unreadableWindowIDs().subtracting(self.stateCache.hiddenWindowIDs)
        }
        orchestrator.tileAllVisibleSpaces = { [unowned self] walk in
            let ws = self.workspaceManager.workspaceForScreen(self.screen)
            let ids = self.workspaceManager.windowIDs(onWorkspace: ws)
            self.engine.tileWindows((walk ?? []).filter { ids.contains($0.windowID) },
                                    onWorkspace: ws, screen: self.screen)
        }
        orchestrator.keepsCursorOnSwitch = { true }
        return (answering, busy)
    }

    func testAHeldTileIsRetiledOnTheFirstAttemptItsAppAnswers() {
        let (answering, busy) = heldTileSetup()

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(tileWrites.written, [answering.windowID], "the busy app's tile got no frame")
        XCTAssertEqual(engine.heldMembers(onWorkspace: hidden), [busy.windowID])
        XCTAssertEqual(revealMissed, 1, "the repair poll is asked for")
        XCTAssertFalse(orchestrator.isSwitchSettled, "the retry still writes a frame")
        tileWrites.written = []

        appAnswers = true
        stepRetry()

        XCTAssertEqual(appAsks, 1)
        XCTAssertTrue(tileWrites.written.contains(busy.windowID), "the engine gave it its frame")
        XCTAssertTrue(engine.heldMembers(onWorkspace: hidden).isEmpty, "the hold is released")
        XCTAssertTrue(retries.isEmpty, "nothing left to retry")
        XCTAssertTrue(orchestrator.isSwitchSettled)
        XCTAssertTrue(marked.isEmpty, "only floaters are marked")
    }

    func testAHeldTileWaitsOutABusyAppThenIsRetiled() {
        let (_, busy) = heldTileSetup()
        orchestrator.switchWorkspace(hidden)
        tileWrites.written = []

        for _ in 0..<3 { stepRetry() }
        XCTAssertEqual(appAsks, 3)
        XCTAssertTrue(tileWrites.written.isEmpty, "nothing written while its app is busy")
        XCTAssertEqual(engine.heldMembers(onWorkspace: hidden), [busy.windowID])

        appAnswers = true
        stepRetry()

        XCTAssertEqual(appAsks, 4)
        XCTAssertTrue(tileWrites.written.contains(busy.windowID))
        XCTAssertTrue(engine.heldMembers(onWorkspace: hidden).isEmpty)
        XCTAssertTrue(retries.isEmpty)
        XCTAssertEqual(revealMissed, 1, "no second poll request when the retry succeeds")
    }

    func testAHeldTileTheWalkStillCannotReadStaysPending() {
        var walkReads = false
        let (_, busy) = heldTileSetup(walkReadsHeld: { walkReads })
        orchestrator.switchWorkspace(hidden)
        tileWrites.written = []

        appAnswers = true
        stepRetry()

        XCTAssertFalse(tileWrites.written.contains(busy.windowID))
        XCTAssertEqual(engine.heldMembers(onWorkspace: hidden), [busy.windowID])
        XCTAssertEqual(retries.count, 1, "asked again")

        walkReads = true
        stepRetry()

        XCTAssertTrue(tileWrites.written.contains(busy.windowID))
        XCTAssertTrue(retries.isEmpty)
    }

    func testAHeldTileRetryGivesUpAndRequestsThePoll() {
        let (_, busy) = heldTileSetup()
        orchestrator.switchWorkspace(hidden)
        tileWrites.written = []

        for _ in 0..<WorkspaceOrchestrator.revealRetryAttempts { stepRetry() }

        XCTAssertEqual(appAsks, WorkspaceOrchestrator.revealRetryAttempts)
        XCTAssertTrue(retries.isEmpty, "gave up")
        XCTAssertEqual(revealMissed, 2, "a poll is asked for again on giving up")
        XCTAssertTrue(tileWrites.written.isEmpty)
        XCTAssertEqual(engine.heldMembers(onWorkspace: hidden), [busy.windowID],
                       "still held, for the poll that reads it to release")
        XCTAssertTrue(orchestrator.isSwitchSettled)
    }

    func testSwitchingAwayCancelsAHeldTileRetry() {
        let (_, busy) = heldTileSetup()
        orchestrator.switchWorkspace(hidden)

        orchestrator.switchWorkspace(visible)
        tileWrites.written = []
        appAnswers = true
        stepRetry()

        XCTAssertEqual(appAsks, 0, "its app is not asked")
        XCTAssertTrue(retries.isEmpty)
        XCTAssertFalse(tileWrites.written.contains(busy.windowID), "not revealed onto a hidden workspace")
    }

    func testAGhostTileStartsNoRetry() {
        let (_, busy) = heldTileSetup()
        stateCache.hiddenWindowIDs.insert(busy.windowID)

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(revealMissed, 0)
        XCTAssertTrue(retries.isEmpty)
    }

    func testAHeldTileWhoseAppAnsweredTheWalkStartsNoRetry() {
        let (_, busy) = heldTileSetup()
        engine.heldWindowIDsSource = { [busy.windowID] }
        orchestrator.unreadableWindowIDs = { [] }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(engine.heldMembers(onWorkspace: hidden), [busy.windowID])
        XCTAssertEqual(revealMissed, 0)
        XCTAssertTrue(retries.isEmpty)
    }

    func testAFloaterAndAHeldTileOfTheSameSwitchShareOneRetry() {
        let (_, busy) = heldTileSetup()
        let floater = parkedFloater(id: 7403, on: hidden)
        orchestrator.switchWorkspace(hidden)
        tileWrites.written = []

        appAnswers = true
        stepRetry()

        XCTAssertEqual(appAsks, 1, "one read for the app of both")
        XCTAssertNil(workspaceManager.savedFloatingFrame(for: floater.windowID))
        XCTAssertTrue(tileWrites.written.contains(busy.windowID))
        XCTAssertTrue(retries.isEmpty)
    }

    private func onScreenWindow(id: CGWindowID, on workspace: Int, floating: Bool = false) -> RevealWindow {
        let window = RevealWindow(id: id, frame: CGRect(x: 0, y: 0, width: 800, height: 1000))
        workspaceManager.assignWindow(id, toWorkspace: workspace)
        stateCache.windowOwners[id] = window.ownerPID
        if floating {
            stateCache.floatingWindowIDs.insert(id)
            window.isFloating = true
        }
        window.onWritePosition = { [unowned self] point in
            if point == self.workspaceManager.hidePosition() { self.order.append("park:\(id)") }
        }
        return window
    }

    private var order: [String] = []

    func testTheIncomingWorkspaceIsTiledBeforeTheOutgoingOneIsParked() {
        let outgoing = onScreenWindow(id: 7401, on: visible)
        let incoming = RevealWindow(id: 7402, frame: CGRect(origin: workspaceManager.hidePosition(),
                                                            size: CGSize(width: 800, height: 1000)))
        workspaceManager.assignWindow(incoming.windowID, toWorkspace: hidden)
        orchestrator.allWindows = { [outgoing, incoming] }
        orchestrator.tileAllVisibleSpaces = { [unowned self] _ in self.order.append("retile") }
        orchestrator.windowsParked = { [unowned self] in self.order.append("list dropped") }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(order, ["retile", "park:7401", "list dropped"],
                       "the outgoing window is the backdrop until the incoming one is placed")
        XCTAssertEqual(outgoing.storedFrame.origin, workspaceManager.hidePosition(), "parked all the same")
    }

    func testAnIncomingFloaterIsRestoredBeforeTheOutgoingFloaterIsParked() {
        let outgoing = onScreenWindow(id: 7403, on: visible, floating: true)
        let incoming = parkedFloater(id: 7404, on: hidden)
        orchestrator.allWindows = { [outgoing, incoming] }
        var incomingRestoredAtPark: Bool?
        outgoing.onWritePosition = { [unowned self] point in
            guard point == self.workspaceManager.hidePosition() else { return }
            incomingRestoredAtPark = self.workspaceManager.savedFloatingFrame(for: incoming.windowID) == nil
        }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(incomingRestoredAtPark, true)
        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: outgoing.windowID),
                       CGRect(x: 0, y: 0, width: 800, height: 1000),
                       "the outgoing floater's frame was saved before it was parked")
    }

    func testSwitchingToAnEmptyWorkspaceParksBeforeTheRetile() {
        let outgoing = onScreenWindow(id: 7405, on: visible)
        orchestrator.allWindows = { [outgoing] }
        orchestrator.tileAllVisibleSpaces = { [unowned self] _ in self.order.append("retile") }
        orchestrator.windowsParked = { [unowned self] in self.order.append("list dropped") }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(order, ["park:7405", "list dropped", "retile"])
    }

    func testAnOutgoingFloaterTheWalkMissedIsStillParkedAndComesBack() {
        let original = CGRect(x: 0, y: 0, width: 800, height: 1000)
        let floater = onScreenWindow(id: 7408, on: visible, floating: true)
        stateCache.cachedWindows[floater.windowID] = floater
        let incoming = RevealWindow(id: 7409, frame: CGRect(origin: workspaceManager.hidePosition(),
                                                            size: CGSize(width: 800, height: 1000)))
        workspaceManager.assignWindow(incoming.windowID, toWorkspace: hidden)
        orchestrator.allWindows = { [incoming] }
        orchestrator.tileAllVisibleSpaces = { [unowned self] walk in
            self.order.append("retile")
            self.stateCache.cachedWindows.removeAll()
            for w in walk ?? [] where self.workspaceManager.isWindowVisible(w.windowID) {
                self.stateCache.cachedWindows[w.windowID] = w
            }
        }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(order, ["retile", "park:7408"], "parked after the retile all the same")
        XCTAssertEqual(floater.storedFrame.origin, workspaceManager.hidePosition())
        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), original)

        orchestrator.allWindows = { [floater, incoming] }
        orchestrator.switchWorkspace(visible)

        XCTAssertNil(workspaceManager.savedFloatingFrame(for: floater.windowID), "restored")
    }

    func testAWorkspaceWithOnlyHiddenWindowsCountsAsEmpty() {
        let outgoing = onScreenWindow(id: 7406, on: visible)
        workspaceManager.assignWindow(7407, toWorkspace: hidden)
        stateCache.hiddenWindowIDs.insert(7407)
        orchestrator.allWindows = { [outgoing] }
        orchestrator.tileAllVisibleSpaces = { [unowned self] _ in self.order.append("retile") }

        orchestrator.switchWorkspace(hidden)

        XCTAssertEqual(order, ["park:7406", "retile"])
    }

    func testTheRepairLeavesAScratchpadFloaterAloneWhileTheLayerIsUp() {
        repairLeavesItParked(on: ScratchpadID.main.workspace, id: 7305)
    }

    private func repairLeavesItParked(on workspace: Int, id: CGWindowID,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let floater = parkedFloater(id: id, on: workspace)
        workspaceManager.visibleScratchpad = ScratchpadID(workspace: workspace)
        defer { workspaceManager.visibleScratchpad = nil }
        XCTAssertTrue(workspaceManager.isWorkspaceVisible(workspace), file: file, line: line)

        orchestrator.repairUnrevealedFloaters([floater])

        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved, file: file, line: line)
        XCTAssertTrue(marked.isEmpty, file: file, line: line)
    }

    func testTheRepairLeavesACustomScratchpadFloaterAloneWhileItsLayerIsUp() {
        repairLeavesItParked(on: ScratchpadID.firstCustom, id: 7306)
    }

    func testTheRepairLeavesAFloaterOnAHiddenWorkspaceParked() {
        let floater = parkedFloater(id: 7304, on: hidden)

        orchestrator.repairUnrevealedFloaters([floater])

        XCTAssertEqual(workspaceManager.savedFloatingFrame(for: floater.windowID), saved)
    }
}

private final class StepClock {
    private var nowNS: UInt64 = 1_000_000_000
    private var queue: [(at: UInt64, seq: Int, block: () -> Void)] = []
    private var seq = 0

    func install(on scheduler: PollingScheduler) {
        scheduler.now = { [unowned self] in DispatchTime(uptimeNanoseconds: self.nowNS) }
        scheduler.arm = { [unowned self] delay, block in
            self.seq += 1
            self.queue.append((self.nowNS + UInt64((delay * 1e9).rounded()), self.seq, block))
        }
    }

    func advance(by seconds: TimeInterval) {
        let end = nowNS + UInt64((seconds * 1e9).rounded())
        while let next = queue.enumerated()
            .filter({ $0.element.at <= end })
            .min(by: { ($0.element.at, $0.element.seq) < ($1.element.at, $1.element.seq) }) {
            queue.remove(at: next.offset)
            nowNS = max(nowNS, next.element.at)
            next.element.block()
        }
        nowNS = end
    }
}

private final class TileWrites {
    var frames: [CGWindowID: CGRect] = [:]
    var written: Set<CGWindowID> = []

    func io(_ generation: @escaping () -> UInt64) -> FrameSizingIO {
        FrameSizingIO(
            setMessagingTimeout: { _, _ in .success },
            writeSize: { [self] id, size, _ in
                written.insert(id); frames[id, default: .zero].size = size; return .success
            },
            writePosition: { [self] id, position, _ in
                written.insert(id); frames[id, default: .zero].origin = position; return .success
            },
            readPosition: { [self] id, _ in (.success, frames[id]?.origin) },
            readSize: { [self] id, _ in (.success, frames[id]?.size) },
            now: { 0 }, sleep: { _ in }, currentGeneration: generation)
    }
}

private final class RevealScreen: SyntheticScreen {
    override var frame: NSRect { CGRect(x: 0, y: 0, width: 1600, height: 1000) }
    override var visibleFrame: NSRect { frame }
}

private final class RevealWindow: HyprWindow {
    var storedFrame: CGRect
    var titleReads = 0
    init(id: CGWindowID, frame: CGRect) {
        storedFrame = frame
        super.init(element: AXUIElementCreateApplication(9877), windowID: id, ownerPID: 9877)
    }
    override var title: String? {
        titleReads += 1
        return "reveal"
    }
    override func readPosition() -> (AXError, CGPoint?) { (.success, storedFrame.origin) }
    override func readSize() -> (AXError, CGSize?) { (.success, storedFrame.size) }
    var onWritePosition: (CGPoint) -> Void = { _ in }
    override func writePosition(_ point: CGPoint) -> AXError {
        storedFrame.origin = point
        onWritePosition(point)
        return .success
    }
}
