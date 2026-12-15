import XCTest
@testable import OsXLand

final class LayoutPersistencePerformanceTests: XCTestCase {
    private static let workspaces = 10
    private static let perWorkspace = 30

    private static func ref(_ n: Int) -> SavedWindowRef {
        SavedWindowRef(bundleID: "com.perf.app\(n % 10)", title: n % 5 == 0 ? "" : "Document \(n)")
    }

    private static func tree(_ ids: ArraySlice<Int>) -> LayoutNode {
        if ids.count == 1 { return .leaf(ref(ids.first!)) }
        let mid = ids.startIndex + ids.count / 2
        return .split(override: nil, ratio: 0.5, userSet: false,
                      left: tree(ids[ids.startIndex..<mid]), right: tree(ids[mid..<ids.endIndex]))
    }

    private static var layouts: [WorkspaceLayout] {
        (1...workspaces).map { ws in
            let ids = Array((ws - 1) * perWorkspace..<ws * perWorkspace)
            return WorkspaceLayout(workspace: ws, root: tree(ids[...]))
        }
    }

    private static func snapshot(_ key: String) -> LayoutSnapshot {
        LayoutSnapshot(schemaVersion: LayoutSnapshot.currentSchemaVersion, displayKey: key,
                       timestamp: Date(), isManual: true, workspaces: layouts)
    }

    private static var candidates: [LayoutMatcher.Candidate] {
        (0..<workspaces * perWorkspace).map { n in
            let r = ref(n)
            return LayoutMatcher.Candidate(windowID: CGWindowID(1000 + n), bundleID: r.bundleID,
                                           title: r.title, workspace: (n * 7) % workspaces + 1)
        }
    }

    private var fileURL: URL!

    override func setUp() {
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("layout-perf-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    func testMatcherPlanTiming() {
        let snapshot = Self.snapshot("perf")
        let candidates = Self.candidates
        var plan = LayoutMatcher.Plan()
        measure { plan = LayoutMatcher.plan(snapshot, candidates: candidates) }
        XCTAssertEqual(plan.workspaceByWindow.count, Self.workspaces * Self.perWorkspace)
    }

    func testStoreSaveTiming() throws {
        let store = LayoutSnapshotStore(fileURL: fileURL)
        for i in 0..<LayoutSnapshotStore.maxSnapshots - 1 {
            try store.save(displayKey: "display-\(i)", workspaces: Self.layouts, manual: true)
        }
        measure { _ = try? store.save(displayKey: "display-last", workspaces: Self.layouts, manual: true) }
        XCTAssertEqual(store.snapshots.count, LayoutSnapshotStore.maxSnapshots)
    }

    func testStoreLoadTiming() throws {
        let store = LayoutSnapshotStore(fileURL: fileURL)
        for i in 0..<LayoutSnapshotStore.maxSnapshots {
            try store.save(displayKey: "display-\(i)", workspaces: Self.layouts, manual: true)
        }
        let url = fileURL!
        var loaded = 0
        measure { loaded = LayoutSnapshotStore(fileURL: url).snapshots.count }
        XCTAssertEqual(loaded, LayoutSnapshotStore.maxSnapshots)
    }
}
