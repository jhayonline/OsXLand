import XCTest
import Cocoa
@testable import OsXLand

final class LayoutTreeRebuildTests: XCTestCase {
    private var engine: TilingEngine!
    private var screen: NSScreen!
    private var windows: [CGWindowID: HyprWindow] = [:]

    private var displayManager: DisplayManager!

    override func setUp() {
        screen = RebuildTestScreen()
        let screens: [NSScreen] = [screen]
        displayManager = DisplayManager(screenSource: { screens })
        engine = makeEngine(acceptingFrameSizingIOFactory())
        windows = Dictionary(uniqueKeysWithValues: (1...6).map { ($0, makeWindow(id: $0)) })
    }

    private func makeEngine(_ io: @escaping ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO) -> TilingEngine {
        TilingEngine(displayManager: displayManager, frameSizingIOFactory: io)
    }

    private func ref(_ id: CGWindowID) -> SavedWindowRef {
        SavedWindowRef(bundleID: "app.\(id)", title: "")
    }

    private func leaf(_ id: CGWindowID) -> LayoutNode { .leaf(ref(id)) }

    private func refOf(_ window: HyprWindow) -> SavedWindowRef? { ref(window.windowID) }

    private func byID(_ ref: SavedWindowRef) -> HyprWindow? {
        CGWindowID(ref.bundleID.dropFirst(4)).flatMap { windows[$0] }
    }

    private func ids(_ list: [CGWindowID]) -> [HyprWindow] { list.compactMap { windows[$0] } }

    private func live() -> BSPTree? { engine.existingTree(forWorkspace: 1, screen: screen) }

    func testTwoByTwoGridRoundTripsExactly() {
        let grid = LayoutNode.split(
            override: .horizontal, ratio: 0.5, userSet: false,
            left: .split(override: .vertical, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2)),
            right: .split(override: .vertical, ratio: 0.5, userSet: false, left: leaf(3), right: leaf(4)))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: grid,
                                         windows: ids([1, 2, 3, 4]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(engine.layoutTree(forWorkspace: 1, ref: refOf), grid)
    }

    func testDwindleChainFromLiveEngineRoundTrips() {
        _ = engine.seedTree(ids([1, 2, 3]), onWorkspace: 1, screen: screen)
        let saved = engine.layoutTree(forWorkspace: 1, ref: refOf)!

        let other = makeEngine(acceptingFrameSizingIOFactory())
        let outcome = other.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                        windows: ids([1, 2, 3]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(other.layoutTree(forWorkspace: 1, ref: refOf), saved)
    }

    func testUserSetRatioAndOverrideSurvive() {
        let saved = LayoutNode.split(override: .vertical, ratio: 0.7, userSet: true,
                                     left: leaf(1), right: leaf(2))

        _ = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                               windows: ids([1, 2]), applyFrames: true, resolve: byID)

        let root = live()!.root
        XCTAssertEqual(root.splitRatio, 0.7)
        XCTAssertTrue(root.userSetRatio)
        XCTAssertEqual(root.splitOverride, .vertical)
        XCTAssertEqual(engine.layoutTree(forWorkspace: 1, ref: refOf), saved)
    }

    func testNilOverrideStaysNil() {
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        _ = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                               windows: ids([1, 2]), applyFrames: true, resolve: byID)
        XCTAssertNil(live()!.root.splitOverride, "a computed axis must not become a forced one")
    }

    func testRebuiltNodesHaveParents() {
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false,
                                     left: leaf(1),
                                     right: .split(override: nil, ratio: 0.5, userSet: false, left: leaf(2), right: leaf(3)))
        _ = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                               windows: ids([1, 2, 3]), applyFrames: true, resolve: byID)
        let root = live()!.root
        XCTAssertTrue(root.left?.parent === root)
        XCTAssertTrue(root.right?.parent === root)
        XCTAssertTrue(root.right?.left?.parent === root.right)
        XCTAssertEqual(root.right?.right?.depth, 2)
    }

    func testAHeldMemberSurvivesARebuildThatWasNotGivenIt() {
        _ = engine.seedTree(ids([1, 2, 3]), onWorkspace: 1, screen: screen)
        engine.heldWindowIDsSource = { [3] }
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(2), right: leaf(1))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1, 2]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 1, refusedNewcomers: []))
        XCTAssertEqual(Set(live()!.allWindows.map(\.windowID)), [1, 2, 3])
        XCTAssertEqual(engine.releaseHeldWindows(readable: [1, 2, 3]), [3],
                       "the poll that reads it again gives it its new slot")
    }

    func testMissingWindowCollapsesItsSplit() {
        let saved = LayoutNode.split(
            override: nil, ratio: 0.6, userSet: true,
            left: leaf(1),
            right: .split(override: .vertical, ratio: 0.5, userSet: false, left: leaf(2), right: leaf(3)))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1, 3]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(engine.layoutTree(forWorkspace: 1, ref: refOf),
                       .split(override: nil, ratio: 0.6, userSet: true, left: leaf(1), right: leaf(3)))
    }

    func testAllWindowsMissingLeavesEmptyPublishedTree() {
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: [], applyFrames: true, resolve: byID)
        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertNil(engine.layoutTree(forWorkspace: 1, ref: refOf))
    }

    func testUnnamedWindowInsertsAroundRestoredShape() {
        let saved = LayoutNode.split(override: nil, ratio: 0.7, userSet: true, left: leaf(1), right: leaf(2))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1, 2, 3]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 1, refusedNewcomers: []))
        let root = live()!.root
        XCTAssertEqual(root.splitRatio, 0.7, "restored ratio survives the insert")
        XCTAssertTrue(root.userSetRatio)
        XCTAssertEqual(Set(live()!.allWindows.map(\.windowID)), [1, 2, 3])
        XCTAssertTrue(root.left?.allWindows().contains { $0.windowID == 1 } ?? false)
        XCTAssertTrue(root.right?.allWindows().contains { $0.windowID == 2 } ?? false)
    }

    func testDuplicateRefsResolveInLeafOrder() {
        let dup = SavedWindowRef(bundleID: "app.dup", title: "zsh")
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: .leaf(dup), right: .leaf(dup))
        var queue = ids([5, 3])

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([3, 5]), applyFrames: true) { _ in
            queue.isEmpty ? nil : queue.removeFirst()
        }

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(live()!.allWindows.map(\.windowID), [5, 3], "first leaf takes the first window handed out")
    }

    func testWindowResolvedTwiceIsPlacedOnce() {
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1]), applyFrames: true) { _ in self.windows[1] }
        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(live()!.allWindows.map(\.windowID), [1])
        XCTAssertTrue(live()!.root.isLeaf)
    }

    func testFloatingWindowIsNeverPlaced() {
        windows[2]!.isFloating = true
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        _ = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                               windows: ids([1, 2]), applyFrames: true, resolve: byID)
        XCTAssertEqual(live()!.allWindows.map(\.windowID), [1])
    }

    func testSavedDepthBeyondMaxKeepsLiveTree() {
        _ = engine.seedTree(ids([1, 2]), onWorkspace: 1, screen: screen)
        let before = live()!.structuralFingerprint()
        engine.maxSplitsPerMonitor[screen.localizedName] = 2

        let deep = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1),
                  right: .split(override: nil, ratio: 0.5, userSet: false, left: leaf(2),
                  right: .split(override: nil, ratio: 0.5, userSet: false, left: leaf(3),
                  right: .split(override: nil, ratio: 0.5, userSet: false, left: leaf(4), right: leaf(5)))))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: deep,
                                         windows: ids([1, 2, 3, 4, 5]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .exceedsMaxDepth(4))
        XCTAssertEqual(live()!.structuralFingerprint(), before)
    }

    func testRefusedVerificationKeepsLiveTree() {
        _ = engine.seedTree(ids([1, 2]), onWorkspace: 1, screen: screen)
        let before = live()!.structuralFingerprint()

        let refusing = makeEngine(refusingWritesFrameSizingIOFactory())
        _ = refusing.seedTree(ids([1, 2]), onWorkspace: 1, screen: screen)
        let refusingBefore = refusing.existingTree(forWorkspace: 1, screen: screen)!.structuralFingerprint()

        let saved = LayoutNode.split(override: .vertical, ratio: 0.7, userSet: true, left: leaf(1), right: leaf(2))
        let outcome = refusing.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                           windows: ids([1, 2]), applyFrames: true, resolve: byID)

        guard case .rejected(let reason) = outcome else { return XCTFail("expected .rejected, got \(outcome)") }
        XCTAssertNotNil(reason)
        XCTAssertEqual(refusing.existingTree(forWorkspace: 1, screen: screen)!.structuralFingerprint(), refusingBefore)
        XCTAssertEqual(live()!.structuralFingerprint(), before, "the accepting engine is untouched")
    }

    func testDeferredFramesPublishWithoutVerification() {
        let refusing = makeEngine(refusingWritesFrameSizingIOFactory())
        let saved = LayoutNode.split(override: .vertical, ratio: 0.7, userSet: true, left: leaf(1), right: leaf(2))

        let outcome = refusing.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                           windows: ids([1, 2]), applyFrames: false, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(refusing.layoutTree(forWorkspace: 1, ref: refOf), saved)
    }

    func testHiddenRebuildMarksGeometryUnverifiedUntilShown() {
        let saved = LayoutNode.split(override: .vertical, ratio: 0.7, userSet: true, left: leaf(1), right: leaf(2))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1, 2]), applyFrames: false, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(engine.unverifiedLayouts.map(\.workspace), [1])
        XCTAssertEqual(engine.unverifiedGeometryWindowIDs, [1, 2])
        XCTAssertNil(engine.intendedTileRects()[1], "parked frames are not the tree's frames")

        let shown = engine.tileWindows(ids([1, 2]), onWorkspace: 1, screen: screen)

        XCTAssertNil(shown.failure)
        XCTAssertTrue(engine.unverifiedLayouts.isEmpty)
        XCTAssertNotNil(engine.intendedTileRects()[1])
        XCTAssertEqual(engine.layoutTree(forWorkspace: 1, ref: refOf), saved)
    }

    func testVisibleRebuildLeavesNoUnverifiedMark() {
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        _ = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                               windows: ids([1, 2]), applyFrames: true, resolve: byID)
        XCTAssertTrue(engine.unverifiedLayouts.isEmpty)
    }

    func testEmptyTreeOnOtherScreenForSameWorkspaceIsPruned() {
        let other = RebuildOtherScreen()
        let screens: [NSScreen] = [screen, other]
        displayManager = DisplayManager(screenSource: { screens })
        engine = makeEngine(acceptingFrameSizingIOFactory())

        _ = engine.seedTree(ids([3]), onWorkspace: 1, screen: other)
        _ = engine.seedTree([], onWorkspace: 1, screen: other)
        engine.markUnverifiedGeometry(forWorkspace: 1, screen: other, reason: "test")
        XCTAssertEqual(engine.existingTree(forWorkspace: 1, screen: other)?.allWindows.count, 0,
                       "precondition: an empty ws1 tree on the other screen")
        XCTAssertEqual(engine.unverifiedLayouts.count, 1)

        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1, 2]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertNil(engine.existingTree(forWorkspace: 1, screen: other))
        XCTAssertTrue(engine.unverifiedLayouts.isEmpty, "the pruned key takes its mark with it")
        XCTAssertEqual(engine.layoutTree(forWorkspace: 1, ref: refOf), saved)
    }

    func testNonEmptyTreeOnOtherScreenIsKept() {
        let other = RebuildOtherScreen()
        let screens: [NSScreen] = [screen, other]
        displayManager = DisplayManager(screenSource: { screens })
        engine = makeEngine(acceptingFrameSizingIOFactory())
        _ = engine.seedTree(ids([3]), onWorkspace: 1, screen: other)

        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))
        _ = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                               windows: ids([1, 2]), applyFrames: true, resolve: byID)

        XCTAssertEqual(engine.windowIDs(inTreeForWorkspace: 1, screen: other), [3])
    }

    private var grid: LayoutNode {
        .split(override: .horizontal, ratio: 0.5, userSet: false,
               left: .split(override: .vertical, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2)),
               right: .split(override: .vertical, ratio: 0.5, userSet: false, left: leaf(3), right: leaf(4)))
    }

    func testRefusedIncumbentRejectsRebuildAndKeepsLiveTree() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 3
        let admitted = engine.tileWindows(ids([1, 2, 3, 4, 5]), onWorkspace: 1, screen: screen)
        XCTAssertEqual(admitted.publishedIDs, [1, 2, 3, 4, 5], "precondition: all five admitted")
        let before = live()!.structuralFingerprint()
        engine.maxSplitsPerMonitor[screen.localizedName] = 2

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: grid,
                                         windows: ids([1, 2, 3, 4, 5]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .refusedIncumbents([5]))
        XCTAssertEqual(live()!.structuralFingerprint(), before)
        XCTAssertEqual(Set(live()!.allWindows.map(\.windowID)), [1, 2, 3, 4, 5])
    }

    func testRefusedIncumbentRejectsHiddenRebuildToo() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 3
        _ = engine.tileWindows(ids([1, 2, 3, 4, 5]), onWorkspace: 1, screen: screen)
        let before = live()!.structuralFingerprint()
        engine.maxSplitsPerMonitor[screen.localizedName] = 2

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: grid,
                                         windows: ids([1, 2, 3, 4, 5]), applyFrames: false, resolve: byID)

        XCTAssertEqual(outcome, .refusedIncumbents([5]))
        XCTAssertEqual(live()!.structuralFingerprint(), before)
        XCTAssertTrue(engine.unverifiedLayouts.isEmpty, "nothing was published, nothing to verify")
    }

    func testRefusedNewcomerIsReturnedAndTreePublishes() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 2
        _ = engine.tileWindows(ids([1, 2, 3, 4]), onWorkspace: 1, screen: screen)

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: grid,
                                         windows: ids([1, 2, 3, 4, 5]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: [5]))
        XCTAssertEqual(engine.layoutTree(forWorkspace: 1, ref: refOf), grid)
    }

    func testIncumbentTakesTheFreeSlotBeforeANewcomer() {
        engine.maxSplitsPerMonitor[screen.localizedName] = 2
        _ = engine.tileWindows(ids([1, 2, 3, 4]), onWorkspace: 1, screen: screen)
        let saved = LayoutNode.split(
            override: .horizontal, ratio: 0.5, userSet: false,
            left: .split(override: .vertical, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2)),
            right: leaf(3))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([6, 1, 2, 3, 4]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 1, refusedNewcomers: [6]))
        XCTAssertEqual(Set(live()!.allWindows.map(\.windowID)), [1, 2, 3, 4])
    }

    func testIncumbentLeftOutOfWindowsIsNotARefusal() {
        _ = engine.tileWindows(ids([1, 2, 3]), onWorkspace: 1, screen: screen)
        let saved = LayoutNode.split(override: nil, ratio: 0.5, userSet: false, left: leaf(1), right: leaf(2))

        let outcome = engine.rebuildTree(forWorkspace: 1, screen: screen, from: saved,
                                         windows: ids([1, 2]), applyFrames: true, resolve: byID)

        XCTAssertEqual(outcome, .rebuilt(inserted: 0, refusedNewcomers: []))
        XCTAssertEqual(live()!.allWindows.map(\.windowID), [1, 2])
    }
}

private func refusingWritesFrameSizingIOFactory()
    -> ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO {
    { _, generation in
        FrameSizingIO(
            setMessagingTimeout: { _, _ in .success },
            writeSize: { _, _, _ in .failure },
            writePosition: { _, _, _ in .failure },
            readPosition: { _, _ in (.success, .zero) },
            readSize: { _, _ in (.success, CGSize(width: 100, height: 100)) },
            now: { 0 }, sleep: { _ in }, currentGeneration: generation
        )
    }
}

private final class RebuildTestScreen: SyntheticScreen {
    override var frame: NSRect { NSRect(x: 0, y: 0, width: 2400, height: 1600) }
    override var visibleFrame: NSRect { frame }
}

private final class RebuildOtherScreen: SyntheticScreen {
    override var frame: NSRect { NSRect(x: 2400, y: 0, width: 1920, height: 1080) }
    override var visibleFrame: NSRect { frame }
}
