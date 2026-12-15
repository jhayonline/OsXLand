import XCTest
@testable import OsXLand

final class TiledDragFeedbackCoordinatorTests: XCTestCase {
    private var generation: UInt64 = 1
    private var shown: [CGWindowID] = []
    private var cancelled: [Int] = []
    private var beeps = 0
    private var nextToken: Int? = 500

    private func coordinator() -> TiledDragFeedbackCoordinator {
        TiledDragFeedbackCoordinator(
            currentGeneration: { [unowned self] in self.generation },
            displayID: { _ in 0 },
            screens: { [] },
            windowIDsOnWorkspace: { _ in [] },
            workspaceFor: { _ in nil },
            isFloating: { _ in false },
            allWindows: { [] },
            isAwaitingRetry: { _ in false },
            hasActiveRetry: { _, _ in false },
            beep: { [unowned self] in self.beeps += 1 },
            showFailure: { [unowned self] completion in
                self.shown.append(completion.snapshot.draggedID)
                return self.nextToken
            },
            cancelFailure: { [unowned self] token in
                self.cancelled.append(token)
                return true
            })
    }

    private func completion(_ id: CGWindowID, workspace: Int = 1, members: Set<CGWindowID>? = nil,
                            outcome: TiledDragDropOutcome = .ignored) -> TiledDragCompletion {
        let tree = BSPTree()
        _ = tree.insert(makeWindow(id: id), maxDepth: 2)
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = TiledDragContext(
            workspace: workspace, physicalDisplayID: 77, usableFrame: frame,
            gap: 8, padding: 8, maxDepth: 2, memberIDs: members ?? [id], floatingIDs: [],
            fingerprint: tree.structuralFingerprint())
        return TiledDragCompletion(
            snapshot: TiledDragSnapshot(draggedID: id, sourceTree: tree, originalTree: tree.deepClone(),
                                        context: context, originalFrames: [id: frame], generation: 1),
            outcome: outcome)
    }

    private let verified = TiledDragDropOutcome.rejectedRestored(
        reason: .sizing(.geometryMismatch(2)), actualFrames: [:])

    func testReplacedFailureReportsWithItsOwnCompletion() {
        let c = coordinator()
        c.deferDegraded(completion(1, workspace: 1), crossTree: nil, affected: [1])
        XCTAssertTrue(shown.isEmpty, "held until a layout settles it")
        generation = 2
        c.deferDegraded(completion(2, workspace: 2), crossTree: nil, affected: [2])
        XCTAssertEqual(shown, [1])
        XCTAssertEqual(beeps, 1)
    }

    func testVerifiedDropOnTheSameKeyCancels() {
        let c = coordinator()
        c.deferDegraded(completion(1), crossTree: nil, affected: [1])
        generation = 2
        let later = completion(1)
        c.noteDropFinished(verified, completion: later, crossTree: nil, affected: [1])
        XCTAssertTrue(shown.isEmpty)
        XCTAssertEqual(beeps, 0)
    }

    func testVerifiedDropElsewhereShowsThePendingError() {
        let c = coordinator()
        c.deferDegraded(completion(1, workspace: 1), crossTree: nil, affected: [1])
        generation = 2
        c.noteDropFinished(verified, completion: completion(9, workspace: 3), crossTree: nil, affected: [9])
        XCTAssertEqual(shown, [1])
    }

    func testNothingPendingIsANoOp() {
        let c = coordinator()
        c.noteDropFinished(verified, completion: completion(1), crossTree: nil, affected: [1])
        c.reconcile(with: [], allWindows: [])
        XCTAssertTrue(shown.isEmpty)
    }

    func testPollWithoutEvidenceShowsOnce() {
        let c = coordinator()
        c.deferDegraded(completion(1), crossTree: nil, affected: [1])
        c.reconcile(with: [], allWindows: [])
        c.reconcile(with: [], allWindows: [])
        XCTAssertEqual(shown, [1])
    }

    func testResetForgetsThePendingError() {
        let c = coordinator()
        c.deferDegraded(completion(1), crossTree: nil, affected: [1])
        c.reset()
        c.reconcile(with: [], allWindows: [])
        XCTAssertTrue(shown.isEmpty)
    }

    func testVerifiedDropCancelsAShownError() {
        let c = coordinator()
        c.deferDegraded(completion(1), crossTree: nil, affected: [1])
        c.reconcile(with: [], allWindows: [])
        XCTAssertEqual(shown, [1])
        generation = 2
        c.noteDropFinished(verified, completion: completion(1), crossTree: nil, affected: [1])
        XCTAssertEqual(cancelled, [500])
    }

    func testErrorFinishedIgnoresAnotherToken() {
        let c = coordinator()
        c.deferDegraded(completion(1), crossTree: nil, affected: [1])
        c.reconcile(with: [], allWindows: [])
        c.errorFinished(token: 999)
        generation = 2
        c.noteDropFinished(verified, completion: completion(1), crossTree: nil, affected: [1])
        XCTAssertEqual(cancelled, [500])
    }

    func testErrorFinishedSettlesItsOwnToken() {
        let c = coordinator()
        c.deferDegraded(completion(1), crossTree: nil, affected: [1])
        c.reconcile(with: [], allWindows: [])
        c.errorFinished(token: 500)
        generation = 2
        c.noteDropFinished(verified, completion: completion(1), crossTree: nil, affected: [1])
        XCTAssertEqual(cancelled, [])
    }
}
