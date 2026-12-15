import XCTest
import Cocoa
@testable import OsXLand

final class ForceInsertWindowFallbackTests: XCTestCase {
    private var displayManager: DisplayManager!
    private var engine: TilingEngine!
    private var screen: NSScreen!

    override func setUpWithError() throws {
        displayManager = DisplayManager()
        engine = TilingEngine(displayManager: displayManager,
                              frameSizingIOFactory: acceptingFrameSizingIOFactory())
        screen = ForceInsertTestScreen()
    }

    private func tree() -> BSPTree? {
        engine.existingTree(forWorkspace: 1, screen: screen)
    }

    func testForceInsertOnEmptyTreeFillsRoot() {
        let w = makeWindow(id: 1)
        XCTAssertEqual(engine.forceInsertWindow(w, toWorkspace: 1, on: screen), .inserted)
        XCTAssertEqual(tree()?.allWindows.map(\.windowID), [1])
        XCTAssertTrue(tree()?.root.isLeaf ?? false)
    }

    func testForceInsertAlreadyContainedReportsAlreadyPresentAndDoesNothing() {
        let w = makeWindow(id: 1)
        engine.forceInsertWindow(w, toWorkspace: 1, on: screen)
        XCTAssertEqual(tree()?.allWindows.count, 1)

        XCTAssertEqual(engine.forceInsertWindow(w, toWorkspace: 1, on: screen), .alreadyPresent)
        XCTAssertEqual(tree()?.allWindows.map(\.windowID), [1])
    }

    func testForceInsertTakesAFreeSlotWhenSpaceAllows() {
        let w1 = makeWindow(id: 1)
        let w2 = makeWindow(id: 2)
        engine.forceInsertWindow(w1, toWorkspace: 1, on: screen)

        XCTAssertEqual(engine.forceInsertWindow(w2, toWorkspace: 1, on: screen), .inserted)
        XCTAssertEqual(Set(tree()?.allWindows.map(\.windowID) ?? []), [1, 2])
    }

    func testForceInsertKeepsEveryIncumbentWhenAtMaxDepth() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 1

        let w1 = makeWindow(id: 1)
        let w2 = makeWindow(id: 2)
        let w3 = makeWindow(id: 3)
        engine.forceInsertWindow(w1, toWorkspace: 1, on: screen)
        engine.forceInsertWindow(w2, toWorkspace: 1, on: screen)
        XCTAssertEqual(tree()?.allWindows.count, 2)

        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen), .failed(.noFittingSlot))
        XCTAssertEqual(Set(tree()?.allWindows.map(\.windowID) ?? []), [1, 2])
    }

    func testForceInsertReportsFailureAndLeavesTheTreeAloneWhenIncomingDoesNotFit() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 1

        let w1 = makeWindow(id: 1)
        let w2 = makeWindow(id: 2)
        engine.forceInsertWindow(w1, toWorkspace: 1, on: screen)
        engine.forceInsertWindow(w2, toWorkspace: 1, on: screen)
        let before = tree()?.structuralFingerprint()

        let w3 = makeWindow(id: 3)
        w3.observedMinSize = CGSize(width: 100_000, height: 100_000)

        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen),
                       .failed(.noFittingSlot))
        XCTAssertEqual(Set(tree()?.allWindows.map(\.windowID) ?? []), [1, 2])
        XCTAssertEqual(tree()?.structuralFingerprint(), before)
        XCTAssertFalse(tree()?.contains(w3) ?? true)
    }

    private func engineWithFloors(_ floors: @escaping () -> [CGWindowID: CGFloat],
                                  failingFirstWriteOf failing: CGWindowID? = nil) -> TilingEngine {
        var positions: [CGWindowID: CGPoint] = [:]
        var sizes: [CGWindowID: CGSize] = [:]
        var failed = false
        return TilingEngine(displayManager: displayManager, frameSizingIOFactory: { _, generation in
            FrameSizingIO(
                setMessagingTimeout: { _, _ in .success },
                writeSize: { id, size, _ in
                    if id == failing, !failed {
                        failed = true
                        return .failure
                    }
                    sizes[id] = CGSize(width: size.width, height: max(size.height, floors()[id] ?? 0))
                    return .success
                },
                writePosition: { id, position, _ in positions[id] = position; return .success },
                readPosition: { id, _ in (.success, positions[id] ?? .zero) },
                readSize: { id, _ in (.success, sizes[id] ?? CGSize(width: 100, height: 100)) },
                now: { 0 }, sleep: { _ in }, currentGeneration: generation)
        })
    }

    private func sideBySide(_ engine: TilingEngine, rightTenantFloor: CGFloat)
        -> (left: HyprWindow, right: HyprWindow, height: CGFloat) {
        let left = makeWindow(id: 1)
        let right = makeWindow(id: 2)
        engine.forceInsertWindow(left, toWorkspace: 1, on: screen)
        engine.forceInsertWindow(right, toWorkspace: 1, on: screen)
        let usable = engine.displayManager.cgRect(for: screen)
        let height = usable.height - 2 * engine.outerPadding
        right.observedMinSize = CGSize(width: 0, height: rightTenantFloor)
        right.minSizeProvenance = .observed
        engine.primeMinimumSizes([right])
        return (left, right, height)
    }

    func testARefusedSlotMovesTheWindowToTheNextOne() throws {
        var floors: [CGWindowID: CGFloat] = [:]
        let engine = engineWithFloors({ floors })
        let usable = engine.displayManager.cgRect(for: screen)
        let height = usable.height - 2 * engine.outerPadding
        let tenantFloor = (height * 0.53).rounded()
        let (left, right, _) = sideBySide(engine, rightTenantFloor: tenantFloor)
        floors[2] = tenantFloor
        floors[3] = height - tenantFloor - engine.gapSize + 15

        let incoming = makeWindow(id: 3)
        XCTAssertEqual(engine.forceInsertWindow(incoming, toWorkspace: 1, on: screen), .inserted)

        let tree = try XCTUnwrap(engine.existingTree(forWorkspace: 1, screen: screen))
        let parent = try XCTUnwrap(tree.root.find(incoming)?.parent)
        XCTAssertTrue(parent.left?.window === left || parent.right?.window === left,
                      "the left tenant had the room")
        XCTAssertEqual(tree.root.find(right)?.parent === tree.root, true, "the right tenant keeps its slot")
    }

    func testEverySlotRefusedLeavesTheTreeAloneAndReportsTheRefusal() throws {
        var floors: [CGWindowID: CGFloat] = [:]
        let engine = engineWithFloors({ floors })
        let usable = engine.displayManager.cgRect(for: screen)
        let height = usable.height - 2 * engine.outerPadding
        let tenantFloor = (height * 0.53).rounded()
        _ = sideBySide(engine, rightTenantFloor: tenantFloor)
        let left = try XCTUnwrap(engine.existingTree(forWorkspace: 1, screen: screen)?.allWindows.first)
        left.observedMinSize = CGSize(width: 0, height: tenantFloor)
        left.minSizeProvenance = .observed
        engine.primeMinimumSizes([left])
        floors[1] = tenantFloor
        floors[2] = tenantFloor
        floors[3] = height - tenantFloor - engine.gapSize + 15
        let before = engine.existingTree(forWorkspace: 1, screen: screen)?.structuralFingerprint()

        let incoming = makeWindow(id: 3)
        guard case .failed(.layoutRejected) = engine.forceInsertWindow(incoming, toWorkspace: 1, on: screen) else {
            return XCTFail("the screen refused both slots, and that is what to report")
        }
        XCTAssertEqual(engine.existingTree(forWorkspace: 1, screen: screen)?.structuralFingerprint(), before)
    }

    func testAWriteFailureDoesNotTryAnotherSlot() {
        let engine = engineWithFloors({ [:] }, failingFirstWriteOf: 3)
        _ = sideBySide(engine, rightTenantFloor: 0)

        let incoming = makeWindow(id: 3)
        guard case .failed(.layoutRejected) = engine.forceInsertWindow(incoming, toWorkspace: 1, on: screen) else {
            return XCTFail("a second try would have landed, so this one must not run")
        }
        XCTAssertFalse(engine.existingTree(forWorkspace: 1, screen: screen)?.contains(incoming) ?? true)
    }

    private func seedTwoTenants() {
        engine.forceInsertWindow(makeWindow(id: 1), toWorkspace: 1, on: screen)
        engine.forceInsertWindow(makeWindow(id: 2), toWorkspace: 1, on: screen)
    }

    private func windowRefusedByItsOwnBound(id: CGWindowID,
                                            provenance: MinSizeProvenance) -> HyprWindow {
        let w = makeWindow(id: id)
        let usable = engine.displayManager.cgRect(for: screen)
        w.observedMinSize = CGSize(width: usable.width * 1.2, height: 0)
        w.minSizeProvenance = provenance
        engine.primeMinimumSizes([w])
        return w
    }

    func testBypassingLearnedMinimaTakesASlotAStaleBoundRefused() throws {
        seedTwoTenants()
        let w3 = windowRefusedByItsOwnBound(id: 3, provenance: .observed)
        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen),
                       .failed(.noFittingSlot))

        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen,
                                                bypassingLearnedMinima: true),
                       .inserted)
        XCTAssertEqual(Set(tree()?.allWindows.map(\.windowID) ?? []), [1, 2, 3],
                       "both incumbents keep their slots: the room was there"
                       + " once the bound was set aside")
    }

    func testBypassingLearnedMinimaLeavesASeededHintStanding() throws {
        seedTwoTenants()
        let w3 = windowRefusedByItsOwnBound(id: 3, provenance: .seeded)

        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen,
                                                bypassingLearnedMinima: true),
                       .failed(.noFittingSlot))
        XCTAssertFalse(tree()?.contains(w3) ?? true)
        XCTAssertEqual(Set(tree()?.allWindows.map(\.windowID) ?? []), [1, 2],
                       "the refusal discards the candidate whole")
    }

    func testBypassingLearnedMinimaStillObeysTheDepthCeiling() throws {
        engine.maxSplitsPerMonitor[screen.localizedName] = 1
        let w1 = makeWindow(id: 1)
        let w2 = makeWindow(id: 2)
        engine.forceInsertWindow(w1, toWorkspace: 1, on: screen)
        engine.forceInsertWindow(w2, toWorkspace: 1, on: screen)
        let before = tree()?.structuralFingerprint()

        let w3 = windowRefusedByItsOwnBound(id: 3, provenance: .observed)

        let result = engine.forceInsertWindow(w3, toWorkspace: 1, on: screen,
                                              bypassingLearnedMinima: true)
        XCTAssertEqual(result, .failed(.noFittingSlot))
        XCTAssertEqual(Set(tree()?.allWindows.map(\.windowID) ?? []), [1, 2])
        XCTAssertEqual(tree()?.structuralFingerprint(), before)
    }

    func testTheBypassDoesNotOutlastTheOneAttempt() throws {
        seedTwoTenants()
        let w3 = windowRefusedByItsOwnBound(id: 3, provenance: .observed)
        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen,
                                                bypassingLearnedMinima: true),
                       .inserted)

        let w4 = windowRefusedByItsOwnBound(id: 4, provenance: .observed)
        XCTAssertEqual(engine.forceInsertWindow(w4, toWorkspace: 1, on: screen),
                       .failed(.noFittingSlot),
                       "the next insert is a new request and gets no bypass of its own")
    }

    func testARefusedForceInsertDoesNotCancelAnInFlightLayout() throws {
        let w1 = makeWindow(id: 1)
        let w2 = makeWindow(id: 2)
        engine.forceInsertWindow(w1, toWorkspace: 1, on: screen)
        engine.forceInsertWindow(w2, toWorkspace: 1, on: screen)
        engine.maxSplitsPerMonitor[screen.localizedName] = 1
        let generation = engine.beginLayoutGeneration()

        let w3 = makeWindow(id: 3)
        w3.observedMinSize = CGSize(width: 100_000, height: 100_000)
        XCTAssertEqual(engine.forceInsertWindow(w3, toWorkspace: 1, on: screen),
                       .failed(.noFittingSlot))

        XCTAssertEqual(engine.beginLayoutGeneration(), generation &+ 1,
                       "nothing was applied, so nothing in flight was cancelled")
    }

    func testRefusedLayoutKeepsTheOldTree() throws {
        let trace = ForceInsertTrace()
        let engine = TilingEngine(displayManager: DisplayManager(),
                                  frameSizingIOFactory: { _, generation in trace.io(generation) })
        engine.maxSplitsPerMonitor[screen.localizedName] = 2
        let w1 = makeWindow(id: 401)
        let w2 = makeWindow(id: 402)
        let usable = engine.displayManager.cgRect(for: screen)
        for (index, window) in [w1, w2].enumerated() {
            trace.frames[window.windowID] = CGRect(x: usable.minX + 20 + CGFloat(index) * 150,
                                                   y: usable.minY + 20, width: 120, height: 120)
        }
        XCTAssertEqual(engine.forceInsertWindow(w1, toWorkspace: 1, on: screen), .inserted)
        XCTAssertEqual(engine.forceInsertWindow(w2, toWorkspace: 1, on: screen), .inserted)
        let live = try XCTUnwrap(engine.existingTree(forWorkspace: 1, screen: screen))
        let before = live.structuralFingerprint()

        let w3 = makeWindow(id: 403)
        trace.frames[w3.windowID] = CGRect(x: usable.minX + 20, y: usable.minY + 20,
                                           width: 120, height: 120)
        trace.rejectReadsFor = [w1.windowID]

        let result = engine.forceInsertWindow(w3, toWorkspace: 1, on: screen)

        guard case .failed(.layoutRejected) = result else {
            return XCTFail("expected a layout refusal, got \(result)")
        }
        XCTAssertEqual(engine.existingTree(forWorkspace: 1, screen: screen)?.structuralFingerprint(),
                       before, "the old tree survives untouched")
        XCTAssertEqual(Set(engine.windowIDs(inTreeForWorkspace: 1, screen: screen)), [401, 402])
    }
}

private final class ForceInsertTrace {
    var frames: [CGWindowID: CGRect] = [:]
    var rejectReadsFor: Set<CGWindowID> = []
    private var wrote = false
    private var now: TimeInterval = 0

    func io(_ generation: @escaping () -> UInt64) -> FrameSizingIO {
        FrameSizingIO(
            setMessagingTimeout: { _, _ in .success },
            writeSize: { [self] id, size, _ in wrote = true; frames[id]?.size = size; return .success },
            writePosition: { [self] id, position, _ in wrote = true; frames[id]?.origin = position; return .success },
            readPosition: { [self] id, _ in
                if wrote && rejectReadsFor.contains(id) { return (.cannotComplete, nil) }
                return (.success, frames[id]?.origin)
            },
            readSize: { [self] id, _ in (.success, frames[id]?.size) },
            now: { [self] in now }, sleep: { [self] in now += $0 },
            currentGeneration: generation)
    }
}

private final class ForceInsertTestScreen: SyntheticScreen {
    override var frame: NSRect { NSRect(x: 0, y: 0, width: 1600, height: 1000) }
    override var visibleFrame: NSRect { frame }
}
