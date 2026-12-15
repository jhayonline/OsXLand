import Cocoa
import XCTest
@testable import OsXLand

final class LayoutFitGateTests: XCTestCase {
    private let screen = GateTestScreen()
    private var io: FloorIO!
    private var engine: TilingEngine!
    private var glides: [[TeleportMove]] = []

    override func setUp() {
        io = FloorIO()
        let io = io!
        engine = TilingEngine(displayManager: DisplayManager(screenSource: { [screen] in [screen] }),
                              frameSizingIOFactory: { _, generation in io.io(generation) })
        glides = []
        engine.onTeleportWillWrite = { [unowned self] in glides.append($0) }
    }

    private var rect: CGRect { engine.displayManager.cgRect(for: screen) }

    private func tree(_ workspace: Int = 1) -> BSPTree? {
        engine.existingTree(forWorkspace: workspace, screen: screen)
    }

    @discardableResult
    private func seed(_ ids: [CGWindowID], workspace: Int = 1) -> [HyprWindow] {
        let windows = ids.map { makeWindow(id: $0) }
        for (window, frame) in engine.seedTree(windows, onWorkspace: workspace, screen: screen) {
            io.frames[window.windowID] = frame
        }
        return windows
    }

    private func floor(_ window: HyprWindow, _ size: CGSize) {
        window.observedMinSize = size
        window.minSizeProvenance = .observed
        engine.primeMinimumSizes([window])
        io.floors[window.windowID] = size
    }

    func testTheBatchMoveOutlookStaysLeafOnly() throws {
        let windows = seed([1, 2], workspace: 2)
        let root = try XCTUnwrap(tree(2)?.root)
        root.splitOverride = .horizontal
        root.splitOverrideIsAutomatic = false
        let incoming = makeWindow(id: 3)
        floor(windows[0], CGSize(width: 900, height: 700))
        floor(windows[1], CGSize(width: 600, height: 400))
        floor(incoming, CGSize(width: 750, height: 400))

        XCTAssertEqual(engine.projectedAdmissionOutlook(windows + [incoming], incoming: [3],
                                                        onWorkspace: 2, screen: screen), .fits)
        XCTAssertEqual(io.sizeWriteCount, 0)
    }

    func testAnArrivalNeverFloatsOrReshapesTheIncumbents() throws {
        let windows = seed([1, 2])
        let root = try XCTUnwrap(tree()?.root)
        root.splitOverride = .horizontal
        root.splitOverrideIsAutomatic = false
        floor(windows[0], CGSize(width: 900, height: 900))
        floor(windows[1], CGSize(width: 650, height: 900))
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 200, y: 200, width: 700, height: 500)
        floor(arrival, CGSize(width: 700, height: 400))

        let result = engine.tileWindows(windows + [arrival], onWorkspace: 1, screen: screen)

        XCTAssertTrue(result.refusedIDs.contains(3), "the arrival is the one refused")
        XCTAssertEqual(result.publishedIDs, [1, 2])
        XCTAssertEqual(tree()?.allWindows.map(\.windowID).sorted(), [1, 2])
        XCTAssertEqual(tree()?.root.splitOverride, .horizontal, "the user's pin stands")
        XCTAssertEqual(tree()?.root.splitOverrideIsAutomatic, false)
        XCTAssertTrue(io.sizesWritten(3).isEmpty, "the arrival was never written")
        XCTAssertEqual(io.frames[3], CGRect(x: 200, y: 200, width: 700, height: 500))
    }

    func testANewcomerOnlyDropKeepsTheIncumbentsSlotMemory() throws {
        let windows = seed([1, 2])
        let root = try XCTUnwrap(tree()?.root)
        root.splitOverride = .horizontal
        root.splitOverrideIsAutomatic = false
        let memory = try XCTUnwrap(root.left)
        memory.savedSplitRatio = 0.6
        memory.savedChildWasLeft = true
        floor(windows[0], CGSize(width: 900, height: 0))
        floor(windows[1], CGSize(width: 0, height: 400))
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 200, y: 200, width: 700, height: 500)
        floor(arrival, CGSize(width: 750, height: 400))

        let result = engine.tileWindows(windows + [arrival], onWorkspace: 1, screen: screen)

        XCTAssertEqual(result.refusedIDs, [3])
        XCTAssertEqual(result.fitRefusedIDs, [3], "the fit check turned it away, not smart insert")
        XCTAssertTrue(io.sizesWritten(3).isEmpty, "the gate dropped it, not the readback")
        let leaf = try XCTUnwrap(tree()?.root.left)
        XCTAssertEqual(leaf.window?.windowID, 1)
        XCTAssertEqual(leaf.savedSplitRatio, 0.6, "the reopen memory survives")
        XCTAssertEqual(leaf.savedChildWasLeft, true)
    }

    func testAGapChangeRejudgesTheIncumbents() throws {
        let windows = seed([1, 2])
        floor(windows[0], CGSize(width: 780, height: 0))
        floor(windows[1], CGSize(width: 780, height: 0))

        engine.gapSize = 40
        let result = engine.tileWindows(windows, onWorkspace: 1, screen: screen)

        XCTAssertNil(result.failure)
        try assertStackedAtFullWidth()
    }

    func testASmallerRectOnTheSameKeyRejudgesTheIncumbents() throws {
        let windows = seed([1, 2])
        floor(windows[0], CGSize(width: 780, height: 0))
        floor(windows[1], CGSize(width: 780, height: 0))

        screen.width = 1500
        let result = engine.tileWindows(windows, onWorkspace: 1, screen: screen)

        XCTAssertNil(result.failure)
        try assertStackedAtFullWidth()
    }

    func testAMovePassIsJudgedBeforeItWrites() throws {
        let windows = seed([1, 2])
        floor(windows[0], CGSize(width: 800, height: 0))
        floor(windows[1], CGSize(width: 800, height: 0))
        io.frames[1] = CGRect(x: 100, y: 100, width: 820, height: 500)
        io.frames[2] = CGRect(x: 300, y: 300, width: 820, height: 500)
        let mover = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 200, y: 200, width: 600, height: 500)

        let result = engine.tileWindows(windows + [mover], onWorkspace: 1, screen: screen)

        XCTAssertFalse(engine.isKeepingPreShape)
        XCTAssertEqual(result.refusedIDs, [3], "smart insert left the mover out, as before")
        XCTAssertNil(result.failure)
        try assertStackedAtFullWidth()
    }

    func testARetestNeverWritesARefusedLayoutAgain() throws {
        let windows = seed([1, 2])
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 200, y: 200, width: 600, height: 500)
        io.floors[2] = CGSize(width: 0, height: 600)
        io.floors[3] = CGSize(width: 0, height: 450)

        let result = engine.revalidateAdmission(windows + [arrival], incoming: [3], onWorkspace: 1, screen: screen)

        XCTAssertFalse(result.published)
        XCTAssertEqual(io.sizesWritten(3), [
            CGSize(width: 788, height: 488), CGSize(width: 788, height: 488),
            CGSize(width: 788, height: 376), CGSize(width: 788, height: 376),
            CGSize(width: 600, height: 500), CGSize(width: 600, height: 500)
        ])
        XCTAssertEqual(result.failure, .outsideUsableFrame(3))
    }

    func testAPressRetestTheScreenRefusesRollsBackWithNoOverlap() throws {
        let windows = seed([1, 2])
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 50, y: 200, width: 1500, height: 500)
        floor(arrival, CGSize(width: 1500, height: 0))
        let before = io.frames

        let result = engine.revalidateAdmission(windows + [arrival], incoming: [3], onWorkspace: 1, screen: screen)

        XCTAssertFalse(result.publishedIDs.contains(3))
        XCTAssertNotNil(result.failure)
        XCTAssertFalse(io.sizesWritten(3).isEmpty, "the press got its one visible retest")
        XCTAssertEqual(io.frames, before, "every window went back")
        XCTAssertEqual(tree()?.allWindows.map(\.windowID).sorted(), [1, 2])
        assertNoTileOverlap()
    }

    func testARevealRetestWhoseRollbackIsRefusedEndsWithNoOverlap() throws {
        let windows = seed([1, 2])
        floor(windows[0], CGSize(width: 900, height: 200))
        floor(windows[1], CGSize(width: 900, height: 200))
        io.frames[1] = CGRect(x: 1595, y: 995, width: 900, height: 400)
        io.frames[2] = CGRect(x: 1596, y: 996, width: 900, height: 400)
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 1597, y: 997, width: 600, height: 900)
        floor(arrival, CGSize(width: 0, height: 900))

        let result = engine.revalidateAdmission(windows + [arrival], incoming: [3], onWorkspace: 1, screen: screen)

        let inner = rect.insetBy(dx: engine.outerPadding, dy: engine.outerPadding)
        for id in try XCTUnwrap(tree()).allWindows.map(\.windowID) {
            let frame = try XCTUnwrap(io.frames[id])
            XCTAssertTrue(inner.insetBy(dx: -1, dy: -1).contains(frame), "\(id) is on the screen: \(frame)")
        }
        XCTAssertFalse(engine.unverifiedLayouts.contains { $0.workspace == 1 },
                       "never a degraded overlap: \(String(describing: result.failure))")
        assertNoTileOverlap()
    }

    func testARevealThatRefusesTheMoverFloatsItWithACause() throws {
        screen.width = 1920
        screen.height = 970
        let windows = [makeWindow(id: 1), makeWindow(id: 2)]
        for window in windows {
            io.frames[window.windowID] = CGRect(x: 8, y: 8, width: 1904, height: 473)
            floor(window, CGSize(width: 1000, height: 448))
        }
        engine.tileWindows(windows, onWorkspace: 1, screen: screen)
        let corner = CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)
        io.frames[1]?.origin = corner
        io.frames[2]?.origin = corner
        let mover = makeWindow(id: 3)
        io.frames[3] = CGRect(origin: corner, size: CGSize(width: 1904, height: 954))
        io.floors[3] = CGSize(width: 1000, height: 448)
        mover.observedMinSize = CGSize(width: 1000, height: 0)
        mover.minSizeProvenance = .appHint
        engine.primeMinimumSizes([mover])
        let rig = wiredRecovery(windows + [mover])

        let result = engine.revalidateAdmission(windows + [mover], incoming: [3], onWorkspace: 1, screen: screen)
        rig.recovery.note(result)
        for _ in 0..<4 { rig.fire() }

        XCTAssertEqual(rig.floated, [3])
        let reason = try XCTUnwrap(rig.reasons.first)
        XCTAssertFalse(reason.contains("first=none"), "a float with no cause: \(reason)")
        XCTAssertTrue(reason.contains("first=noFittingSlot(3)"), "the cause names the mover: \(reason)")
        XCTAssertEqual(tree()?.allWindows.map(\.windowID).sorted(), [1, 2])
        assertNoTileOverlap()
    }

    func testAnAcceptedRetestKeepsAFloorInsideTheLoweringDelta() throws {
        let windows = seed([1, 2])
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 200, y: 200, width: 600, height: 500)
        arrival.observedMinSize = CGSize(width: 795, height: 0)
        arrival.minSizeProvenance = .observed
        engine.primeMinimumSizes([arrival])
        guard case .revalidatable = engine.admissionOutlook(arrival, onWorkspace: 1, screen: screen) else {
            return XCTFail("precondition: only 3's learned floor is in the way")
        }

        var result: TilingEngine.AdmissionResult?
        let lines = loggedLines {
            result = engine.revalidateAdmission(windows + [arrival], incoming: [3], onWorkspace: 1, screen: screen)
        }

        XCTAssertNil(try XCTUnwrap(result).failure)
        XCTAssertTrue(try XCTUnwrap(result).publishedIDs.contains(3))
        XCTAssertLessThanOrEqual(io.frames[3]?.width ?? 0, 789, "3 took the slot")
        XCTAssertEqual(engine.knownMinimumSizes[3]?.size.width, 795, "7 pt under: the floor stays")
        XCTAssertFalse(lines.contains { $0.contains("learned floor was stale") }, "\(lines)")
        guard case .revalidatable = engine.admissionOutlook(arrival, onWorkspace: 1, screen: screen) else {
            return XCTFail("the next press retests, as next")
        }
    }

    func testAUserPassGetsNoReaskAndRollsBack() throws {
        let windows = seed([1, 2])
        let tiles = io.frames
        io.floors[1] = CGSize(width: 0, height: 600)
        io.floors[2] = CGSize(width: 0, height: 600)
        let pins = try userPins()

        let outcome = engine.toggleSplit(windows[0], onWorkspace: 1, screen: screen)

        try assertRefusedAndShakes(outcome, focused: 1)
        XCTAssertEqual(try userPins(), pins)
        XCTAssertTrue(io.sizesWritten(1).allSatisfy { $0.height < 600 || $0 == tiles[1]?.size },
                      "only the stacked candidate and the rollback: \(io.sizesWritten(1))")
        XCTAssertEqual(io.frames, tiles)
    }

    func testAnAutomaticParkedFollowUpStillAsksAgainAndIsAccepted() throws {
        let windows = seed([1, 2])
        let root = try XCTUnwrap(tree()?.root)
        root.splitOverride = .vertical
        root.splitOverrideIsAutomatic = true
        io.frames[2] = CGRect(x: 1595, y: 995, width: 788, height: 984)
        let arrival = makeWindow(id: 3)
        io.frames[3] = CGRect(x: 1597, y: 997, width: 500, height: 500)
        for id in [CGWindowID(1), 2] { io.floors[id] = CGSize(width: 0, height: 600) }
        floor(arrival, CGSize(width: 0, height: 600))

        let result = engine.revalidateAdmission(windows + [arrival], incoming: [3], onWorkspace: 1, screen: screen)

        XCTAssertNil(result.failure, "the automatic follow-up was accepted")
        XCTAssertTrue(result.publishedIDs.contains(3))
        XCTAssertFalse(engine.unverifiedLayouts.contains { $0.workspace == 1 })
        XCTAssertNotEqual(tree()?.root.splitOverride, .vertical, "the automatic pin gave way")
        assertNoTileOverlap()
    }

    func testTheTimeoutRetryWritesTheUsersOwnTree() throws {
        let windows = seed([1, 2])
        io.slowFailures[2] = 1

        var outcome: TilingEngine.LayoutApplicationOutcome?
        let lines = loggedLines { outcome = engine.toggleSplit(windows[0], onWorkspace: 1, screen: screen) }

        XCTAssertTrue(lines.contains { $0.contains("verified layout AX timeout recovery:") },
                      "reached the timeout retry: \(lines)")
        XCTAssertFalse(lines.contains { $0.contains("layout attempt:") && $0.contains("preShape=false") },
                       "every pass of the toggle is next's own: \(lines)")
        guard case .accepted = try XCTUnwrap(outcome) else { return XCTFail("the retry lands: \(String(describing: outcome))") }
        XCTAssertEqual(try userPins(), ["=vertical"], "the toggle's pin, as pressed")
        XCTAssertEqual(io.frames[1]?.width ?? 0, rect.width - 2 * engine.outerPadding, accuracy: 1, "stacked")
    }

    func testTheUndoOfASwapAcrossScreensKeepsTheUserPolicy() throws {
        let side = SideGateScreen()
        let left = screen
        engine = TilingEngine(displayManager: DisplayManager(screenSource: { [left, side] in [left, side] as [NSScreen] }),
                              frameSizingIOFactory: { [io] _, generation in io!.io(generation) })
        let a = seed([1, 2])
        let windowsB = [makeWindow(id: 3), makeWindow(id: 4)]
        for (window, frame) in engine.seedTree(windowsB, onWorkspace: 2, screen: side) {
            io.frames[window.windowID] = frame
        }
        for key in [(1, left), (2, side as NSScreen)] {
            let root = try XCTUnwrap(engine.existingTree(forWorkspace: key.0, screen: key.1)?.root)
            root.splitOverride = .horizontal
            root.splitOverrideIsAutomatic = false
        }
        let tiles = io.frames
        io.floors[1] = CGSize(width: 1000, height: 0)
        io.floors[4] = CGSize(width: 700, height: 0)

        var outcome: TilingEngine.LayoutApplicationOutcome?
        let lines = loggedLines {
            outcome = engine.swapWindowsOutcome(a[0], onWorkspace: 1, screen: left,
                                                with: windowsB[0], onWorkspace: 2, screen: side)
        }

        XCTAssertTrue(lines.contains { $0.contains("source=swapUndo preShape=true") }, "reached the undo: \(lines)")
        XCTAssertFalse(lines.contains { $0.contains("layout attempt:") && $0.contains("preShape=false") },
                       "every pass of the swap is next's own: \(lines)")
        try assertRefusedAndShakes(try XCTUnwrap(outcome), focused: 1)
        XCTAssertEqual(engine.existingTree(forWorkspace: 1, screen: left)?.allWindows.map(\.windowID), [1, 2])
        XCTAssertEqual(engine.existingTree(forWorkspace: 2, screen: side)?.allWindows.map(\.windowID), [3, 4])
        for key in [(1, left), (2, side as NSScreen)] {
            let root = try XCTUnwrap(engine.existingTree(forWorkspace: key.0, screen: key.1)?.root)
            XCTAssertEqual(root.splitOverride, .horizontal)
            XCTAssertFalse(root.splitOverrideIsAutomatic, "ws\(key.0) keeps the user's pin")
        }
        XCTAssertEqual(io.frames[3], tiles[3], "3 is back on its tile")
        for (workspace, ids) in [(1, [CGWindowID(1), 2]), (2, [3, 4])] {
            let a = try XCTUnwrap(io.frames[ids[0]]), b = try XCTUnwrap(io.frames[ids[1]])
            XCTAssertTrue(a.insetBy(dx: 1, dy: 1).intersection(b.insetBy(dx: 1, dy: 1)).isEmpty,
                          "ws\(workspace): \(a) overlaps \(b)")
        }
    }

    private func wiredRecovery(_ windows: [HyprWindow]) -> RecoveryRig {
        let rig = RecoveryRig()
        let live = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })
        let recovery = rig.recovery
        recovery.schedule = { [rig] _, body in rig.scheduled.append(body) }
        recovery.liveWindow = { live[$0] }
        recovery.workspaceFor = { live[$0] != nil ? 1 : nil }
        recovery.homeScreenForWorkspace = { [screen] _ in screen }
        recovery.isWorkspaceVisible = { _ in true }
        recovery.isReadable = { _ in true }
        recovery.isTiled = { [unowned self] id in tree()?.allWindows.contains { $0.windowID == id } == true }
        recovery.floatInPlace = { [rig] window, reason in
            rig.floated.append(window.windowID)
            rig.reasons.append(reason)
        }
        let engine = engine!
        engine.fitDropsQueued = { [unowned engine] in recovery.noteDropped(engine.takeFitDrops()) }
        engine.pendingRecoverySource = { recovery.pendingWindowIDs }
        return rig
    }

    private func userPins() throws -> [String] {
        var pins: [String] = []
        func walk(_ node: BSPNode?, _ path: String) {
            guard let node, node.window == nil else { return }
            if let pin = node.splitOverride, !node.splitOverrideIsAutomatic { pins.append("\(path)=\(pin)") }
            walk(node.left, path + "L")
            walk(node.right, path + "R")
        }
        walk(try XCTUnwrap(tree()?.root), "")
        return pins
    }

    private func assertRefusedAndShakes(_ outcome: TilingEngine.LayoutApplicationOutcome, focused: CGWindowID,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
        if case .accepted = outcome {
            return XCTFail("a user action that cannot fit was accepted: \(outcome)", file: file, line: line)
        }
        XCTAssertNotNil(ActionDispatcher.refusalTarget(outcome, focused), "the press shakes: \(outcome)",
                        file: file, line: line)
    }

    private func assertNoTileOverlap(file: StaticString = #filePath, line: UInt = #line) {
        let ids = tree()?.allWindows.map(\.windowID) ?? []
        for (i, a) in ids.enumerated() {
            for b in ids.dropFirst(i + 1) {
                guard let fa = io.frames[a], let fb = io.frames[b] else { continue }
                let overlap = fa.insetBy(dx: 1, dy: 1).intersection(fb.insetBy(dx: 1, dy: 1))
                XCTAssertTrue(overlap.isNull || overlap.isEmpty, "\(a) \(fa) overlaps \(b) \(fb)",
                              file: file, line: line)
            }
        }
    }

    private func assertStackedAtFullWidth(file: StaticString = #filePath, line: UInt = #line) throws {
        let root = try XCTUnwrap(tree()?.root, file: file, line: line)
        XCTAssertEqual(root.splitOverride, .vertical, file: file, line: line)
        XCTAssertTrue(root.splitOverrideIsAutomatic, file: file, line: line)
        let inner = rect.insetBy(dx: engine.outerPadding, dy: engine.outerPadding)
        for id in [CGWindowID(1), 2] {
            XCTAssertEqual(io.frames[id]?.width ?? 0, inner.width, accuracy: 1, "\(id)", file: file, line: line)
            XCTAssertTrue(io.sizesWritten(id).allSatisfy { $0.width >= 780 },
                          "\(id) was never written side by side", file: file, line: line)
        }
    }
}

private final class GateTestScreen: SyntheticScreen {
    var width: CGFloat = 1600
    var height: CGFloat = 1000
    override var frame: NSRect { NSRect(x: 0, y: 0, width: width, height: height) }
    override var visibleFrame: NSRect { frame }
}

private final class RecoveryRig {
    let recovery = AdmissionRecovery()
    var scheduled: [() -> Void] = []
    var floated: [CGWindowID] = []
    var reasons: [String] = []
    func fire() {
        let due = scheduled
        scheduled = []
        due.forEach { $0() }
    }
}

private final class SideGateScreen: SyntheticScreen {
    override var frame: NSRect { NSRect(x: 1600, y: 0, width: 1600, height: 1000) }
    override var visibleFrame: NSRect { frame }
}

private final class FloorIO {
    var frames: [CGWindowID: CGRect] = [:]
    var floors: [CGWindowID: CGSize] = [:]
    var caps: [CGWindowID: CGSize] = [:]
    var slowFailures: [CGWindowID: Int] = [:]
    private var sizes: [(CGWindowID, CGSize)] = []
    private(set) var positionWriteCount = 0
    private var now: TimeInterval = 0

    var sizeWriteCount: Int { sizes.count }
    func sizesWritten(_ id: CGWindowID) -> [CGSize] { sizes.filter { $0.0 == id }.map(\.1) }

    func io(_ generation: @escaping () -> UInt64) -> FrameSizingIO {
        FrameSizingIO(
            setMessagingTimeout: { _, _ in .success },
            writeSize: { [self] id, size, timeout in
                sizes.append((id, size))
                if let left = slowFailures[id], left > 0 {
                    slowFailures[id] = left - 1
                    now += timeout
                    return .cannotComplete
                }
                let floor = floors[id] ?? .zero
                let cap = caps[id] ?? CGSize(width: CGFloat.greatestFiniteMagnitude,
                                             height: CGFloat.greatestFiniteMagnitude)
                frames[id]?.size = CGSize(width: min(max(size.width, floor.width), cap.width),
                                          height: min(max(size.height, floor.height), cap.height))
                return .success
            },
            writePosition: { [self] id, position, _ in
                positionWriteCount += 1
                frames[id]?.origin = position
                return .success
            },
            readPosition: { [self] id, _ in (.success, frames[id]?.origin) },
            readSize: { [self] id, _ in (.success, frames[id]?.size) },
            now: { [self] in now }, sleep: { [self] in now += $0 },
            currentGeneration: generation)
    }
}
