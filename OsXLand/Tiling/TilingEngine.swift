import Cocoa

private struct TilingKey: Hashable {
    let workspace: Int
    let screenID: Int

    init(workspace: Int, screen: NSScreen) {
        self.workspace = workspace
        self.screenID = Int(screen.frame.origin.x * 10000 + screen.frame.origin.y)
    }
}

private struct TiledDragOccluderContext: Equatable {
    let workspace: Int
    let physicalDisplayID: CGDirectDisplayID
    let usableFrame: CGRect
    let floatingIDs: Set<CGWindowID>
}

class TilingEngine {
    struct PreparedSoleWindowTransfer {
        fileprivate let generation: UInt64
        fileprivate let workspace: Int
        fileprivate let screen: NSScreen
        fileprivate let candidate: BSPTree
        fileprivate let originals: [CGWindowID: CGRect]
        fileprivate let windows: [HyprWindow]
        fileprivate let restorationReach: CGRect
    }

    enum SoleWindowTransferResult {
        case prepared(PreparedSoleWindowTransfer)
        case refusedRestored(FrameSizingFailure)
        case degraded(FrameSizingFailure)
    }

    enum SoleWindowTransferRestoration {
        case restored
        case degraded(FrameSizingFailure)
    }

    enum SoleWindowParkingResult {
        case parked
        case degraded(FrameSizingFailure)
    }
    enum LayoutApplicationOutcome: Equatable {
        case accepted(actualFrames: [CGWindowID: CGRect],
                      progress: FrameSizingProgressReport)
        case rejectedRestored(reason: FrameSizingFailure,
                              actualFrames: [CGWindowID: CGRect],
                              progress: FrameSizingProgressReport)
        case degraded(candidateReason: FrameSizingFailure,
                      restorationReason: FrameSizingFailure?,
                      restorationAttempted: Bool,
                      actualFrames: [CGWindowID: CGRect],
                      progress: FrameSizingProgressReport)
    }

    struct UnverifiedLayout {
        let workspace: Int
        let screen: NSScreen?
        let windowIDs: Set<CGWindowID>
        let insertedIDs: Set<CGWindowID>
    }

    struct AdmissionResult {
        let workspace: Int
        let screen: NSScreen
        let generation: UInt64
        let insertedIDs: Set<CGWindowID>
        let publishedIDs: Set<CGWindowID>
        let failure: FrameSizingFailure?
        let restoredIDs: Set<CGWindowID>
        let refusedIDs: Set<CGWindowID>
        var vacated = false
        var droppedIDs: Set<CGWindowID> = []
        var fitRefusedIDs: Set<CGWindowID> = []

        var failedInsertedIDs: Set<CGWindowID> { insertedIDs.subtracting(publishedIDs) }
        var strandedIDs: Set<CGWindowID> { failedInsertedIDs.union(refusedIDs).union(droppedIDs) }
        var restorationVerified: Bool { !restoredIDs.isEmpty }
        var published: Bool { failure == nil }
    }

    struct FitDrop {
        let workspace: Int
        let screen: NSScreen
        let generation: UInt64
        let ids: Set<CGWindowID>
    }

    enum ForceInsertResult: Equatable {
        case alreadyPresent
        case inserted
        case failed(ForceInsertFailure)
    }

    enum ForceInsertFailure: Equatable {
        case noFittingSlot
        case layoutRejected(FrameSizingFailure)
        case keepsFixedSize(FixedSize)
    }

    struct FitRefusal: Equatable {
        enum Source: String { case learned, appHint, seeded, structural }

        let incoming: CGWindowID
        let tenant: CGWindowID?
        let slot: CGSize
        let incomingMinimum: CGSize
        let tenantMinimum: CGSize
        let axis: String
        let source: Source
    }

    enum AdmissionOutlook: Equatable {
        case fits
        case revalidatable([FitRefusal])
        case refused([FitRefusal])
    }

    static let revalidationBypassBefore: UInt64 = .max

    private var trees: [TilingKey: BSPTree] = [:]
    private var scratchpadRegions: [TilingKey: CGRect] = [:]
    private var admittedWindowIDs: [Int: Set<CGWindowID>] = [:]
    private var ledger = GeometryLedger<TilingKey>()
    let displayManager: DisplayManager

    var gapSize: CGFloat = TilingConfig.defaultGap {
        didSet { if gapSize != oldValue { beginLayoutGeneration() } }
    }

    var outerPadding: CGFloat = TilingConfig.defaultOuterPadding {
        didSet { if outerPadding != oldValue { beginLayoutGeneration() } }
    }

    var maxSplitsPerMonitor: [String: Int] = [:] {
        didSet { if maxSplitsPerMonitor != oldValue { beginLayoutGeneration() } }
    }

    func maxDepth(for screen: NSScreen) -> Int {
        maxSplitsPerMonitor[screen.localizedName] ?? TilingConfig.defaultMaxDepth
    }

    private func maxDepth(for key: TilingKey) -> Int {
        displayManager.screens.first { TilingKey(workspace: key.workspace, screen: $0) == key }
            .map { maxDepth(for: $0) } ?? TilingConfig.defaultMaxDepth
    }

    var workspaceBottomInsets: [Int: CGFloat] = [:] {
        didSet { if workspaceBottomInsets != oldValue { beginLayoutGeneration() } }
    }

    static func insetBottom(_ rect: CGRect, by bottom: CGFloat?) -> CGRect {
        guard let bottom, bottom > 0 else { return rect }
        var out = rect
        out.size.height -= min(bottom, rect.height / 2)
        return out
    }

    var outerPaddingPerMonitor: [String: EdgePadding] = [:] {
        didSet { if outerPaddingPerMonitor != oldValue { beginLayoutGeneration() } }
    }

    static func tilingRect(_ usable: CGRect, outerPadding: CGFloat, padding: EdgePadding?) -> CGRect {
        guard let padding, !padding.isEmpty else { return usable }
        func inset(_ value: CGFloat?, _ span: CGFloat) -> CGFloat {
            value.map { min(max($0, 0), span / 2) } ?? outerPadding
        }
        let top = inset(padding.top, usable.height)
        let left = inset(padding.left, usable.width)
        let bottom = min(inset(padding.bottom, usable.height), usable.height - top - 1)
        let right = min(inset(padding.right, usable.width), usable.width - left - 1)
        return CGRect(x: usable.minX + left - outerPadding,
                      y: usable.minY + top - outerPadding,
                      width: usable.width - left - right + 2 * outerPadding,
                      height: usable.height - top - bottom + 2 * outerPadding)
    }

    var minSlotDimension: CGFloat = TilingConfig.minSlotDimension {
        didSet { if minSlotDimension != oldValue { beginLayoutGeneration() } }
    }

    private let minSizes = MinSizeMemory()
    private var observedMinimumGeneration: [CGWindowID: UInt64] = [:]
    private var declaredFloorReported: [CGWindowID: CGSize] = [:]
    private var declaredLimitsAssignedAt: [CGWindowID: TimeInterval] = [:]
    private var declaredFirstPassLogged: Set<CGWindowID> = []
    var scheduleDeclaredLimitsRead: (TimeInterval, @escaping () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
    }
    static let declaredLimitsRereadMilliseconds = [50, 100, 200, 400, 800, 1600, 3200, 6400]
    private var minimaBypass: [CGWindowID: UInt64]?
    private var passFitDrops: Set<CGWindowID> = []
    private var collectedFitDrops: Set<CGWindowID>?
    var fitDropsQueued: () -> Void = {}
    private(set) var rebuildFitDroppedNewcomers: [CGWindowID] = []
    private var passPlacedIDs: Set<CGWindowID> = []
    private var pendingFitDrops: [FitDrop] = []
    private var fitDroppedIDs: [CGWindowID: Int] = [:]
    private var retryDrops: Set<CGWindowID>?
    private var admissionTopologyRecovery = false
    private var keepsTimedOutAdmission = false
    private var layoutGeneration: UInt64 = 0
    var currentLayoutGeneration: UInt64 { layoutGeneration }
    private let frameSizingIOFactory: ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO
    private let tiledDragDisplayID: (NSScreen) -> CGDirectDisplayID

    init(displayManager: DisplayManager,
         frameSizingIOFactory: @escaping ([CGWindowID: HyprWindow], @escaping () -> UInt64) -> FrameSizingIO = FrameSizingIO.accessibility,
         tiledDragDisplayID: @escaping (NSScreen) -> CGDirectDisplayID = {
             ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                 .uint32Value ?? 0
         }) {
        self.displayManager = displayManager
        self.frameSizingIOFactory = frameSizingIOFactory
        self.tiledDragDisplayID = tiledDragDisplayID
    }

    private func dropTree(_ key: TilingKey) {
        trees.removeValue(forKey: key)
        maximized.removeValue(forKey: key)
        clearLayoutMarks(key)
    }

    private func clearLayoutMarks(_ key: TilingKey) {
        ledger.clear(key)
    }

    private func publish(_ candidate: BSPTree, over live: BSPTree?, key: TilingKey) {
        if let live { live.adopt(candidate) } else { trees[key] = candidate }
    }

    @discardableResult
    internal func beginLayoutGeneration() -> UInt64 {
        layoutGeneration &+= 1
        return layoutGeneration
    }

    func primeMinimumSizes(_ windows: [HyprWindow]) { minSizes.prime(windows) }

    var declaredMinimum: (CGWindowID) -> CGSize? {
        get { minSizes.declaredMinimum }
        set { minSizes.declaredMinimum = newValue }
    }

    var declaresFixedSize: (CGWindowID) -> Bool {
        get { minSizes.declaresFixedSize }
        set { minSizes.declaresFixedSize = newValue }
    }

    var knownMinimumSizes: [CGWindowID: MinSizeMemory.Entry] { minSizes.snapshot }
    var knownFixedSizeApps: [FixedSize] { minSizes.fixedAppHints }
    func fixedSize(for window: HyprWindow) -> FixedSize? { minSizes.fixedSize(for: window) }
    func keepFixedSizeHints(in store: FixedSizeHintStore) {
        minSizes.restoreFixedAppHints(store.load())
        minSizes.onFixedAppHintsChanged = { store.save($0) }
    }

    func forgetMinimumSize(windowID: CGWindowID) {
        FrameSuspects.shared.forget(windowID: windowID)
        forgetAdmittedIdentity(windowID: windowID)
        slotMemory.removeValue(forKey: windowID)
        fitDroppedIDs.removeValue(forKey: windowID)
        minSizes.forget(windowID: windowID)
        observedMinimumGeneration.removeValue(forKey: windowID)
        declaredFloorReported.removeValue(forKey: windowID)
        declaredLimitsAssignedAt.removeValue(forKey: windowID)
        declaredFirstPassLogged.remove(windowID)
    }

    private func admit(_ ids: [CGWindowID], toWorkspace workspace: Int) {
        let admitted = Set(ids)
        for other in Array(admittedWindowIDs.keys) where other != workspace {
            admittedWindowIDs[other]?.subtract(admitted)
        }
        admittedWindowIDs[workspace, default: []].formUnion(admitted)
    }

    private func dropForFit(_ ids: Set<CGWindowID>, workspace: Int) {
        guard !ids.isEmpty, !ScratchpadID.isScratchpad(workspace) else { return }
        for (key, t) in trees where key.workspace == workspace {
            let leaving = t.allWindows.filter { ids.contains($0.windowID) }
            guard !leaving.isEmpty else { continue }
            for window in leaving { t.remove(window) }
            t.root.pruneEmptyNodes()
            if t.allWindows.isEmpty { dropTree(key) }
        }
        maximized = maximized.filter { !ids.contains($0.value) }
        for id in ids {
            admittedWindowIDs[workspace]?.remove(id)
            slotMemory.removeValue(forKey: id)
            forgetHeld(id)
            fitDroppedIDs[id] = workspace
        }
    }

    private func queueFitDrops(_ ids: Set<CGWindowID>, workspace: Int, screen: NSScreen) {
        guard !ids.isEmpty, !ScratchpadID.isScratchpad(workspace) else { return }
        dropForFit(ids, workspace: workspace)
        pendingFitDrops.append(FitDrop(workspace: workspace, screen: screen,
                                       generation: layoutGeneration, ids: ids))
    }

    private func endAttemptDrops(newcomers: Set<CGWindowID>, workspace: Int?, screen: NSScreen?) {
        let drops = passFitDrops
        passFitDrops = []
        guard !drops.isEmpty else { return }
        collectedFitDrops?.formUnion(drops)
        let incumbents = drops.subtracting(newcomers)
        guard !incumbents.isEmpty else { return }
        guard let workspace, let screen else {
            hyprLog(.fault, .tiling, "layout fit drops \(incumbents.sorted()) have no key to leave — kept in the tree")
            return
        }
        routeFitDrops([FitDrop(workspace: workspace, screen: screen, generation: layoutGeneration,
                               ids: incumbents)])
    }

    private func routeFitDrops(_ drops: [FitDrop]) {
        guard !drops.isEmpty else { return }
        var routed: [TilingKey: (screen: NSScreen, ids: Set<CGWindowID>)] = [:]
        for drop in drops {
            for id in drop.ids {
                let own = TilingKey(workspace: drop.workspace, screen: drop.screen)
                let holds = { (key: TilingKey) in self.trees[key]?.allWindows.contains { $0.windowID == id } == true }
                let holder = holds(own) ? own : trees.keys.first(where: holds)
                let key = holder ?? own
                let holderScreen = holder.flatMap { self.screen(for: $0) } ?? drop.screen
                routed[key, default: (holderScreen, [])].ids.insert(id)
            }
        }
        for (key, drop) in routed { queueFitDrops(drop.ids, workspace: key.workspace, screen: drop.screen) }
        fitDropsQueued()
    }

    private func collectingFitDrops<T>(_ body: () -> T) -> (value: T, drops: Set<CGWindowID>) {
        let previous = collectedFitDrops
        collectedFitDrops = []
        let value = body()
        let drops = collectedFitDrops ?? []
        collectedFitDrops = previous.map { $0.union(drops) }
        return (value, drops)
    }

    func takeFitDrops() -> [FitDrop] {
        defer { pendingFitDrops = [] }
        return pendingFitDrops
    }

    private func heldOutForFit(_ windows: [HyprWindow], workspace: Int) -> Set<CGWindowID> {
        guard !fitDroppedIDs.isEmpty else { return [] }
        let pending = pendingRecoverySource()
        var out: Set<CGWindowID> = []
        for window in windows {
            guard let dropped = fitDroppedIDs[window.windowID] else { continue }
            if window.isFloating || dropped != workspace || !pending.contains(window.windowID) {
                fitDroppedIDs.removeValue(forKey: window.windowID)
            } else {
                out.insert(window.windowID)
            }
        }
        return out
    }

    func forgetAdmittedIdentity(windowID: CGWindowID) {
        for workspace in Array(admittedWindowIDs.keys) {
            admittedWindowIDs[workspace]?.remove(windowID)
        }
    }

    func removeWindowID(_ windowID: CGWindowID) {
        forgetHeld(windowID)
        fitDroppedIDs.removeValue(forKey: windowID)
        maximized = maximized.filter { $0.value != windowID }
        for (key, t) in trees {
            guard let w = t.allWindows.first(where: { $0.windowID == windowID }) else { continue }
            beginLayoutGeneration()
            rememberSlot(of: w, in: t, key: key)
            t.remove(w)
            t.root.pruneEmptyNodes()
            ledger.noteVacated(key)
            t.root.resetSplitRatios()
            return
        }
    }

    @discardableResult
    func handOverLeaf(from hiddenID: CGWindowID, to shown: HyprWindow) -> Bool {
        let shownID = shown.windowID
        guard hiddenID != shownID,
              !trees.values.contains(where: { $0.allWindows.contains { $0.windowID == shownID } }) else {
            return false
        }
        for (key, tree) in trees {
            guard let hidden = tree.allWindows.first(where: { $0.windowID == hiddenID }),
                  let leaf = tree.root.find(hidden) else { continue }
            leaf.window = shown
            forgetHeld(hiddenID)
            maximized = maximized.mapValues { $0 == hiddenID ? shownID : $0 }
            forgetAdmittedIdentity(windowID: shownID)
            for workspace in Array(admittedWindowIDs.keys)
            where admittedWindowIDs[workspace]?.remove(hiddenID) != nil {
                admittedWindowIDs[workspace]?.insert(shownID)
            }
            slotMemory.removeValue(forKey: hiddenID)
            slotMemory.removeValue(forKey: shownID)
            for (id, memory) in slotMemory where memory.besideIDs.contains(hiddenID) {
                slotMemory[id] = memory.naming(shownID, insteadOf: hiddenID)
            }
            ledger.replaceWindowID(hiddenID, with: shownID, in: key)
            hyprLog(.debug, .tiling, "tab switch: \(shownID) takes the leaf of \(hiddenID) on ws\(key.workspace)"
                    + " — tree and ratios kept, nothing written")
            return true
        }
        return false
    }

    private func minimumSize(for window: HyprWindow?) -> CGSize {
        guard let window else { return .zero }
        if let before = minimaBypass?[window.windowID], bypasses(window.windowID, before: before) {
            return .zero
        }
        return minSizes.minimumSize(for: window)
    }

    private func dragMinimumSize(for window: HyprWindow?) -> CGSize {
        guard let window, minSizes.entry(for: window.windowID)?.provenance != .appHint else {
            return .zero
        }
        return minimumSize(for: window)
    }

    private func noteDragAccepted(_ frames: [CGWindowID: CGRect], windows: [HyprWindow]) {
        for window in windows where minSizes.entry(for: window.windowID)?.provenance == .appHint {
            guard let frame = frames[window.windowID] else { continue }
            minSizes.lowerIfAccepted(window, actual: frame.size)
        }
    }

    private func bypasses(_ windowID: CGWindowID, before: UInt64) -> Bool {
        switch minSizes.entry(for: windowID)?.provenance {
        case .observed:
            return (observedMinimumGeneration[windowID] ?? 0) < before
        case .appHint:
            return before == Self.revalidationBypassBefore
        default:
            return false
        }
    }

    private func tree(for key: TilingKey) -> BSPTree {
        if let existing = trees[key] { return existing }
        let tree = BSPTree()
        trees[key] = tree
        return tree
    }

    internal func existingTree(forWorkspace workspace: Int, screen: NSScreen) -> BSPTree? {
        trees[TilingKey(workspace: workspace, screen: screen)]
    }

    func treeWindowObjects() -> [CGWindowID: HyprWindow] {
        var out: [CGWindowID: HyprWindow] = [:]
        for tree in trees.values {
            for window in tree.allWindows {
                if let seen = out[window.windowID], seen.cachedFrameStamp >= window.cachedFrameStamp { continue }
                out[window.windowID] = window
            }
        }
        return out
    }

    @discardableResult
    func adoptRecreatedWindows(from walk: [HyprWindow]) -> Set<CGWindowID> {
        var replaced: Set<CGWindowID> = []
        for tree in trees.values {
            replaced.formUnion(Self.adoptRecreatedWindows(in: tree, from: walk))
        }
        return replaced
    }

    private static func adoptRecreatedWindows(in tree: BSPTree, from walk: [HyprWindow]) -> Set<CGWindowID> {
        let members = Dictionary(tree.allWindows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var replaced: Set<CGWindowID> = []
        for window in walk {
            guard let old = members[window.windowID], old.wasRecreated(as: window) else { continue }
            window.inheritMirrors(from: old)
            if tree.replaceWindowObject(with: window) { replaced.insert(window.windowID) }
        }
        return replaced
    }

    func windowIDs(inTreeForWorkspace workspace: Int, screen: NSScreen) -> [CGWindowID] {
        existingTree(forWorkspace: workspace, screen: screen)?.allWindows.map(\.windowID) ?? []
    }

    func windows(inTreeForWorkspace workspace: Int, screen: NSScreen) -> [HyprWindow] {
        existingTree(forWorkspace: workspace, screen: screen)?.allWindows ?? []
    }

    func windowIDs(inAnyTreeForWorkspace workspace: Int) -> Set<CGWindowID> {
        trees.reduce(into: Set<CGWindowID>()) { ids, entry in
            guard entry.key.workspace == workspace else { return }
            ids.formUnion(entry.value.allWindows.map(\.windowID))
        }
    }

    func layoutTree(forWorkspace workspace: Int, ref: (HyprWindow) -> SavedWindowRef?) -> LayoutNode? {
        let candidates = trees.filter { $0.key.workspace == workspace && !$0.value.allWindows.isEmpty }
            .sorted { ($1.value.allWindows.count, $0.key.screenID) < ($0.value.allWindows.count, $1.key.screenID) }
        for (_, t) in candidates {
            if let root = LayoutTreeCodec.serialize(t.root, keeping: fallbackPins(in: t), ref: ref) { return root }
        }
        return nil
    }

    private func fallbackPins(in tree: BSPTree) -> Set<ObjectIdentifier> {
        guard let rect = tree.lastLayoutRect else { return [] }
        var pins = Set<ObjectIdentifier>()
        func walk(_ node: BSPNode) {
            guard let left = node.left, let right = node.right else { return }
            if node.splitOverrideIsAutomatic, let pinned = node.splitOverride,
               let nodeRect = tree.rectForNode(node, in: rect, gap: gapSize, padding: outerPadding),
               pinned != (nodeRect.width >= nodeRect.height ? .horizontal : .vertical) {
                pins.insert(ObjectIdentifier(node))
            }
            walk(left)
            walk(right)
        }
        walk(tree.root)
        return pins
    }

    enum LayoutRebuildOutcome: Equatable {
        case rebuilt(inserted: Int, refusedNewcomers: [CGWindowID])
        case exceedsMaxDepth(Int)
        case refusedIncumbents([CGWindowID])
        case rejected(FrameSizingFailure?)
    }

    func rebuildTree(forWorkspace workspace: Int, screen: NSScreen, from root: LayoutNode,
                     windows: [HyprWindow], applyFrames: Bool,
                     resolve: (SavedWindowRef) -> HyprWindow?) -> LayoutRebuildOutcome {
        rebuildFitDroppedNewcomers = []
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        let generation = beginLayoutGeneration()
        let key = TilingKey(workspace: workspace, screen: screen)
        let rect = layoutRect(for: key, screen: screen)
        let held = trees[key]?.allWindows.filter { heldWindowIDs.contains($0.windowID) } ?? []
        let tileable = windows.filter { !$0.isFloating } + held
        let tileableIDs = Set(tileable.map(\.windowID))
        primeMinimumSizes(windows.filter { !$0.isFloating })

        var placed = Set<CGWindowID>()
        let candidate = BSPTree()
        if let built = LayoutTreeCodec.build(root, resolve: { ref in
            guard let w = resolve(ref), tileableIDs.contains(w.windowID),
                  placed.insert(w.windowID).inserted else { return nil }
            return w
        }) {
            candidate.root = built
        }

        let limit = maxDepth(for: screen)
        let deepest = Self.maxLeafDepth(candidate.root)
        guard deepest <= limit else {
            hyprLog(.notice, .lifecycle, "layout rebuild ws\(workspace): saved depth \(deepest) exceeds max \(limit) — kept live tree")
            return .exceedsMaxDepth(deepest)
        }

        var incumbents = admittedWindowIDs[workspace, default: []]
        for (k, t) in trees where k.workspace == workspace {
            incumbents.formUnion(t.allWindows.map(\.windowID))
        }
        let unnamed = tileable.filter { !placed.contains($0.windowID) }
        var insertedIDs: [CGWindowID] = []
        var refusedIDs: [CGWindowID] = []
        for w in unnamed.filter({ incumbents.contains($0.windowID) })
                 + unnamed.filter({ !incumbents.contains($0.windowID) }) {
            if smartInsertFitting(w, into: candidate, maxDepth: limit, rect: rect) {
                insertedIDs.append(w.windowID)
            } else {
                refusedIDs.append(w.windowID)
                hyprLog(.notice, .tiling, "layout rebuild: no fitting tile slot: wid=\(w.windowID) ws\(workspace) — staying in place")
            }
        }
        let refusedIncumbents = refusedIDs.filter { incumbents.contains($0) }
        guard refusedIncumbents.isEmpty else {
            hyprLog(.notice, .lifecycle, "layout rebuild ws\(workspace): no slot for admitted \(refusedIncumbents) — kept live tree")
            return .refusedIncumbents(refusedIncumbents.sorted())
        }

        let arrivals = Set(insertedIDs).subtracting(incumbents)
        var droppedIncumbents: Set<CGWindowID> = []
        func route(_ drops: Set<CGWindowID>, queue: Bool) {
            let refused = drops.intersection(arrivals)
            refusedIDs.append(contentsOf: refused.sorted())
            rebuildFitDroppedNewcomers.append(contentsOf: refused.sorted())
            insertedIDs.removeAll { refused.contains($0) }
            if queue { droppedIncumbents.formUnion(drops.subtracting(arrivals)) }
        }
        if !applyFrames {
            route(Set(judgeForPublish(candidate, key: key, rect: rect, source: "hiddenRestore",
                                      newcomers: arrivals)), queue: true)
        }

        if applyFrames {
            let (outcome, drops) = collectingFitDrops {
                applyTrackedLayout(candidate, in: rect, generation: generation,
                                   key: key, inserted: insertedIDs, fitSource: "restore",
                                   fitDropsIncumbents: !ScratchpadID.isScratchpad(workspace))
            }
            route(drops, queue: false)
            guard publishes(outcome), layoutGeneration == generation else {
                let reason = layoutGeneration == generation ? Self.failure(of: outcome) : nil
                hyprLog(.notice, .lifecycle, "layout rebuild ws\(workspace): verification refused — kept live tree (\(reason.map { "\($0)" } ?? "superseded"))")
                if layoutGeneration != generation { rebuildFitDroppedNewcomers = [] }
                return .rejected(reason)
            }
            admit(candidate.allWindows.map(\.windowID), toWorkspace: workspace)
        }

        publish(candidate, over: trees[key], key: key)
        if !held.isEmpty { heldByKey[key, default: []].formUnion(held.map(\.windowID)) }
        if !applyFrames {
            ledger.mark(key, windowIDs: Set(candidate.allWindows.map(\.windowID)),
                        insertedIDs: Set(insertedIDs), restored: false)
        }
        let rebuiltIDs = Set(candidate.allWindows.map(\.windowID))
        for (other, t) in trees where other.workspace == workspace && other != key {
            for w in t.allWindows where rebuiltIDs.contains(w.windowID) {
                t.remove(w)
            }
            t.root.pruneEmptyNodes()
            if t.allWindows.isEmpty {
                dropTree(other)
            }
        }
        queueFitDrops(droppedIncumbents, workspace: workspace, screen: screen)
        hyprLog(.debug, .lifecycle, "layout rebuild ws\(workspace): \(placed.count) placed, \(insertedIDs.count) inserted, \(refusedIDs.count) refused, frames \(applyFrames ? "verified" : "deferred")")
        return .rebuilt(inserted: insertedIDs.count, refusedNewcomers: refusedIDs)
    }

    private static func maxLeafDepth(_ node: BSPNode, depth: Int = 0) -> Int {
        guard let l = node.left, let r = node.right else { return depth }
        return max(maxLeafDepth(l, depth: depth + 1), maxLeafDepth(r, depth: depth + 1))
    }

    static func failure(of outcome: LayoutApplicationOutcome) -> FrameSizingFailure? {
        switch outcome {
        case .accepted: return nil
        case let .rejectedRestored(reason, _, _): return reason
        case let .degraded(reason, _, _, _, _): return reason
        }
    }

    func captureTiledDrag(draggedID: CGWindowID, workspace: Int, screen: NSScreen,
                          floatingIDs: Set<CGWindowID>) -> TiledDragCaptureResult {
        let key = TilingKey(workspace: workspace, screen: screen)
        guard maximized[key] == nil, let sourceTree = trees[key] else { return .ineligible(.notTiled) }
        let generation = beginLayoutGeneration()
        guard let context = tiledDragContext(workspace: workspace, screen: screen,
                                             floatingIDs: floatingIDs,
                                             sourceTree: sourceTree) else {
            return .unknown(.superseded)
        }
        let transaction = TiledDragTransaction(ioFactory: frameSizingIOFactory,
                                               minimumSize: dragMinimumSize(for:))
        return transaction.capture(
            draggedID: draggedID, tree: sourceTree, context: context,
            generation: generation,
            currentContext: {
                guard self.layoutGeneration == generation else { return nil }
                return self.tiledDragContext(workspace: workspace, screen: screen,
                                             floatingIDs: floatingIDs,
                                             sourceTree: sourceTree)
            }
        )
    }

    func captureTiledDrag(
        pointer: CGPoint,
        occludingWindows: [HyprWindow],
        currentLocation: @escaping () -> (workspace: Int, screen: NSScreen,
                                          floatingIDs: Set<CGWindowID>)?,
        onCapturedFrames: ([CGWindowID: CGRect]) -> Void = { _ in }
    ) -> TiledDragCaptureResult {
        guard let initialLocation = currentLocation() else { return .unknown(.superseded) }
        let key = TilingKey(workspace: initialLocation.workspace, screen: initialLocation.screen)
        guard maximized[key] == nil, let sourceTree = trees[key] else {
            return captureTiledDragOccluders(
                occludingWindows, initialLocation: initialLocation,
                currentLocation: currentLocation, onCapturedFrames: onCapturedFrames)
        }
        let generation = beginLayoutGeneration()
        guard let context = tiledDragContext(
            workspace: initialLocation.workspace, screen: initialLocation.screen,
            floatingIDs: initialLocation.floatingIDs, sourceTree: sourceTree
        ) else { return .unknown(.superseded) }
        let transaction = TiledDragTransaction(ioFactory: frameSizingIOFactory,
                                               minimumSize: dragMinimumSize(for:))
        return transaction.capture(
            pointer: pointer, tree: sourceTree, context: context,
            occludingWindows: occludingWindows, generation: generation,
            currentContext: {
                guard self.layoutGeneration == generation,
                      let location = currentLocation() else { return nil }
                return self.tiledDragContext(workspace: location.workspace,
                                             screen: location.screen,
                                             floatingIDs: location.floatingIDs,
                                             sourceTree: sourceTree)
            },
            onCapturedFrames: onCapturedFrames
        )
    }

    private func captureTiledDragOccluders(
        _ windows: [HyprWindow],
        initialLocation: (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>),
        currentLocation: @escaping () -> (workspace: Int, screen: NSScreen,
                                          floatingIDs: Set<CGWindowID>)?,
        onCapturedFrames: ([CGWindowID: CGRect]) -> Void
    ) -> TiledDragCaptureResult {
        var seen = Set<CGWindowID>()
        for window in windows where !seen.insert(window.windowID).inserted {
            return .unknown(.duplicateWindowID(window.windowID))
        }
        let generation = beginLayoutGeneration()
        guard let context = tiledDragOccluderContext(initialLocation) else {
            return .unknown(.superseded)
        }
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })
        let io = frameSizingIOFactory(byID) {
            guard self.layoutGeneration == generation,
                  let location = currentLocation(),
                  self.tiledDragOccluderContext(location) == context else {
                return generation &+ 1
            }
            return generation
        }
        let captured = FrameSizingAttempt(io: io, configuration: FrameReadbackPoller.captureConfiguration(
            FrameSizingConfiguration(), for: windows.count))
            .captureFrames(windowIDs: windows.map(\.windowID), generation: generation)
        guard case .accepted = captured.verdict,
              captured.actualFrames.count == windows.count,
              layoutGeneration == generation,
              let location = currentLocation(),
              tiledDragOccluderContext(location) == context else {
            return .unknown(captured.verdict.failure ?? .superseded)
        }
        onCapturedFrames(captured.actualFrames)
        return .ineligible(.noTarget)
    }

    private func tiledDragOccluderContext(
        _ location: (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)
    ) -> TiledDragOccluderContext? {
        let displayID = physicalDisplayID(for: location.screen)
        let matchingScreens = displayManager.screens.filter {
            physicalDisplayID(for: $0) == displayID
        }
        guard matchingScreens.count == 1, let screen = matchingScreens.first else { return nil }
        return TiledDragOccluderContext(
            workspace: location.workspace,
            physicalDisplayID: displayID,
            usableFrame: layoutRect(for: TilingKey(workspace: location.workspace, screen: screen),
                                    screen: screen),
            floatingIDs: location.floatingIDs)
    }

    func dropTiledDrag(
        _ snapshot: TiledDragSnapshot,
        mode: TiledDragMode?,
        currentLocation: @escaping () -> (workspace: Int, screen: NSScreen,
                                          floatingIDs: Set<CGWindowID>)?,
        releaseLocation: @escaping () -> (workspace: Int, screen: NSScreen,
                                          floatingIDs: Set<CGWindowID>)? = { nil }
    ) -> TiledDragDropOutcome {
        func currentState() -> (location: (workspace: Int, screen: NSScreen,
                                            floatingIDs: Set<CGWindowID>),
                                context: TiledDragContext)? {
            guard layoutGeneration == snapshot.generation,
                  let location = currentLocation() else { return nil }
            guard let context = tiledDragContext(workspace: location.workspace,
                                                 screen: location.screen,
                                                 floatingIDs: location.floatingIDs,
                                                 sourceTree: snapshot.sourceTree) else { return nil }
            return (location, context)
        }
        func currentContext() -> TiledDragContext? {
            currentState()?.context
        }

        guard currentContext() == snapshot.context else { return .superseded }
        let transaction = TiledDragTransaction(ioFactory: frameSizingIOFactory,
                                               minimumSize: dragMinimumSize(for:))
        let outcome: TiledDragDropOutcome
        var crossTarget: CrossMonitorTarget?
        if case let .crossMonitor(pointer, swapRequested) = mode {
            guard let target = crossMonitorTarget(for: snapshot, currentLocation: currentLocation,
                                                  releaseLocation: releaseLocation) else {
                return dropTiledDrag(snapshot, mode: nil, currentLocation: currentLocation)
            }
            crossTarget = target
            outcome = transaction.dropRelease(snapshot, mode: nil,
                                              currentContext: currentContext) { releaseFrame in
                transaction.dropAcrossTrees(
                    snapshot, into: target.drop, pointer: pointer, swapRequested: swapRequested,
                    releaseFrame: releaseFrame, currentContext: currentContext,
                    configuration: target.configuration,
                    crossing: { standing, layouts, rect in
                        self.crossingWrites(standing, layouts: layouts, destination: rect)
                    })
            }
        } else {
            outcome = transaction.dropRelease(snapshot, mode: mode,
                                              currentContext: currentContext)
        }
        guard currentContext() == snapshot.context else { return .superseded }
        if case let .acrossTrees(result, cross) = outcome, let crossTarget {
            guard let state = currentState(), state.context == snapshot.context else {
                return .superseded
            }
            return settleAcrossTrees(result, cross, snapshot: snapshot, target: crossTarget,
                                     sourceLocation: state.location)
        }
        guard case let .committed(candidate, actualFrames, progress) = outcome else {
            noteDragGeometry(outcome, snapshot: snapshot)
            return outcome
        }
        guard let state = currentState(), state.context == snapshot.context else {
            return .superseded
        }
        let key = TilingKey(workspace: state.location.workspace, screen: state.location.screen)
        guard trees[key] === snapshot.sourceTree else { return .superseded }
        guard progress.candidateVerified else {
            ledger.mark(key, windowIDs: snapshot.context.memberIDs, insertedIDs: [], restored: false)
            hyprLog(.notice, .tiling, "drag accepted but not fully written — tree not published")
            return outcome
        }
        trees[key] = candidate
        clearLayoutMarks(key)
        noteDragAccepted(actualFrames, windows: candidate.allWindows)
        return .committed(candidate: candidate, actualFrames: actualFrames, progress: progress)
    }

    private func noteDragGeometry(_ outcome: TiledDragDropOutcome, snapshot: TiledDragSnapshot) {
        switch outcome {
        case .ignored, .superseded, .committed, .acrossTrees: return
        case .rejectedRestored, .degraded: break
        }
        guard let key = trees.first(where: { $0.value === snapshot.sourceTree })?.key else { return }
        var restored = false
        if case let .rejectedRestored(reason, _) = outcome {
            if case .preflight = reason { return }
            restored = true
        }
        ledger.mark(key, windowIDs: snapshot.context.memberIDs, insertedIDs: [], restored: restored)
    }

    private struct CrossMonitorTarget {
        let drop: TiledDragCrossTarget
        let live: BSPTree?
        let location: () -> (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)?
        let configuration: FrameSizingConfiguration
    }

    private func crossMonitorTarget(
        for snapshot: TiledDragSnapshot,
        currentLocation: () -> (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)?,
        releaseLocation: @escaping () -> (workspace: Int, screen: NSScreen,
                                          floatingIDs: Set<CGWindowID>)?
    ) -> CrossMonitorTarget? {
        func decline(_ reason: String) -> CrossMonitorTarget? {
            hyprLog(.notice, .tiling, "tiled drag across monitors declined: dragged=\(snapshot.draggedID) "
                    + "reason=\(reason) — restoring as a release with no target")
            return nil
        }
        guard let source = currentLocation() else { return decline("the source location is gone") }
        let target: CrossMonitorTarget
        switch resolveCrossMonitorTarget(for: snapshot, releaseLocation: releaseLocation) {
        case let .success(found): target = found
        case let .failure(declined): return decline(declined.reason)
        }
        let context = target.drop.context
        let release = releaseLocation()
        hyprLog(.notice, .tiling, "tiled drag across monitors target: dragged=\(snapshot.draggedID) "
                + "ws\(context.workspace) on '\(release?.screen.localizedName ?? "?")' "
                + "display=\(context.physicalDisplayID) "
                + "members=\(target.drop.tree.allWindows.map(\.windowID)) "
                + "tree=\(target.live == nil ? "none" : "live") usable=\(context.usableFrame)")
        guard let release else { return decline("the release location is gone") }
        let from = source.screen.backingScaleFactor
        let to = release.screen.backingScaleFactor
        guard from != to else { return target }
        let configuration = FrameSizingConfiguration().withScaleChangeBudget
        hyprLog(.notice, .tiling, "tiled drag across monitors scale change: "
                + "\(Self.scale(from))→\(Self.scale(to)) "
                + "deadline=\(Int((configuration.deadline * 1000).rounded()))ms")
        return CrossMonitorTarget(drop: target.drop, live: target.live, location: target.location,
                                  configuration: configuration)
    }

    private struct CrossMonitorDecline: Error {
        let reason: String
    }

    private func resolveCrossMonitorTarget(
        for snapshot: TiledDragSnapshot,
        releaseLocation: @escaping () -> (workspace: Int, screen: NSScreen,
                                          floatingIDs: Set<CGWindowID>)?
    ) -> Result<CrossMonitorTarget, CrossMonitorDecline> {
        func decline(_ reason: String) -> Result<CrossMonitorTarget, CrossMonitorDecline> {
            .failure(CrossMonitorDecline(reason: reason))
        }
        guard !ScratchpadID.isScratchpad(snapshot.context.workspace) else {
            return decline("the source is the scratchpad")
        }
        guard let release = releaseLocation() else {
            return decline("no release location (see the refusal above)")
        }
        guard !ScratchpadID.isScratchpad(release.workspace) else {
            return decline("the release workspace is the scratchpad")
        }
        guard release.workspace != snapshot.context.workspace else {
            return decline("the release workspace ws\(release.workspace) is the source's")
        }
        let live = trees[TilingKey(workspace: release.workspace, screen: release.screen)]
        let tree = live ?? BSPTree()
        let generation = snapshot.generation
        let currentContext: () -> TiledDragContext? = {
            guard self.layoutGeneration == generation,
                  let location = releaseLocation() else { return nil }
            return self.tiledDragContext(workspace: location.workspace, screen: location.screen,
                                         floatingIDs: location.floatingIDs, sourceTree: tree,
                                         mapped: live != nil)
        }
        guard tree !== snapshot.sourceTree else { return decline("the release tree is the source tree") }
        guard let context = currentContext() else {
            return decline("no single screen for display \(physicalDisplayID(for: release.screen)) "
                           + "or its ws\(release.workspace) tree changed")
        }
        guard context.physicalDisplayID != snapshot.context.physicalDisplayID else {
            return decline("the release display \(context.physicalDisplayID) is the source's")
        }
        guard context.floatingIDs.isDisjoint(with: context.memberIDs) else {
            return decline("floaters \(context.floatingIDs.intersection(context.memberIDs).sorted()) "
                           + "are in the release tree")
        }
        return .success(CrossMonitorTarget(
            drop: TiledDragCrossTarget(tree: tree, context: context, currentContext: currentContext),
            live: live, location: releaseLocation, configuration: FrameSizingConfiguration()))
    }

    func tiledDragPreviewTarget(
        for snapshot: TiledDragSnapshot,
        location: (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)
    ) -> TiledDragCrossTarget? {
        guard case let .success(target) = resolveCrossMonitorTarget(
            for: snapshot, releaseLocation: { location }) else { return nil }
        return target.drop
    }

    func tiledDragPreviewFrame(_ snapshot: TiledDragSnapshot, plan: TiledDropPlan, swap: Bool,
                               target: TiledDragCrossTarget?) -> CGRect? {
        TiledDragTransaction(ioFactory: frameSizingIOFactory, minimumSize: dragMinimumSize(for:))
            .previewFrame(snapshot, plan: plan, swap: swap, target: target)
    }

    private func settleAcrossTrees(
        _ result: TiledDragDropOutcome, _ cross: TiledDragCrossTree,
        snapshot: TiledDragSnapshot, target: CrossMonitorTarget,
        sourceLocation: (workspace: Int, screen: NSScreen, floatingIDs: Set<CGWindowID>)
    ) -> TiledDragDropOutcome {
        let sourceKey = TilingKey(workspace: sourceLocation.workspace, screen: sourceLocation.screen)
        guard case let .committed(sourceCandidate, actualFrames, progress) = result else {
            var restored = false
            if case .rejectedRestored = result { restored = true }
            if trees[sourceKey] === snapshot.sourceTree {
                ledger.mark(sourceKey, windowIDs: snapshot.context.memberIDs, insertedIDs: [],
                            restored: restored)
            }
            if let live = target.live,
               let targetKey = trees.first(where: { $0.value === live })?.key {
                ledger.mark(targetKey, windowIDs: cross.target.memberIDs, insertedIDs: [],
                            restored: restored)
            }
            return .acrossTrees(result, cross)
        }
        guard let release = target.location(),
              target.drop.currentContext() == cross.target else { return .superseded }
        let targetKey = TilingKey(workspace: release.workspace, screen: release.screen)
        guard trees[sourceKey] === snapshot.sourceTree,
              trees[targetKey] === target.live else { return .superseded }
        guard progress.candidateVerified, let targetCandidate = cross.targetCandidate else {
            ledger.mark(sourceKey, windowIDs: snapshot.context.memberIDs, insertedIDs: [], restored: false)
            if target.live != nil {
                ledger.mark(targetKey, windowIDs: cross.target.memberIDs, insertedIDs: [], restored: false)
            }
            hyprLog(.notice, .tiling, "drag across monitors accepted but not fully written"
                    + " — trees not published")
            return .acrossTrees(.degraded(candidateReason: nil, restorationReason: nil,
                                          actualFrames: actualFrames, progress: progress),
                                TiledDragCrossTree(target: cross.target, targetCandidate: nil,
                                                   moves: [:]))
        }
        if sourceCandidate.allWindows.isEmpty {
            trees.removeValue(forKey: sourceKey)
        } else {
            trees[sourceKey] = sourceCandidate
        }
        trees[targetKey] = targetCandidate
        clearLayoutMarks(sourceKey)
        clearLayoutMarks(targetKey)
        noteDragAccepted(actualFrames, windows: sourceCandidate.allWindows + targetCandidate.allWindows)
        for (id, workspace) in cross.moves {
            admit([id], toWorkspace: workspace)
        }
        hyprLog(.notice, .tiling, "tiled drag across monitors committed: "
                + "ws\(snapshot.context.workspace)=\(sourceCandidate.allWindows.map(\.windowID)) "
                + "ws\(cross.target.workspace)=\(targetCandidate.allWindows.map(\.windowID)) "
                + "moves=\(cross.moves.sorted { $0.key < $1.key }.map { "\($0.key)→ws\($0.value)" })")
        return .acrossTrees(result, cross)
    }

    private func tiledDragContext(workspace: Int, screen: NSScreen,
                                  floatingIDs: Set<CGWindowID>,
                                  sourceTree: BSPTree, mapped: Bool = true) -> TiledDragContext? {
        let requestedDisplayID = physicalDisplayID(for: screen)
        let matchingScreens = displayManager.screens.filter {
            physicalDisplayID(for: $0) == requestedDisplayID
        }
        guard matchingScreens.count == 1, let currentScreen = matchingScreens.first else { return nil }
        let key = TilingKey(workspace: workspace, screen: currentScreen)
        guard trees[key] === (mapped ? sourceTree : nil) else { return nil }
        let memberIDs = sourceTree.allWindows.map(\.windowID)
        let rect = layoutRect(for: key, screen: currentScreen)
        return TiledDragContext(
            workspace: workspace,
            physicalDisplayID: physicalDisplayID(for: currentScreen),
            usableFrame: rect,
            gap: gapSize,
            padding: outerPadding,
            maxDepth: maxDepth(for: currentScreen),
            memberIDs: Set(memberIDs),
            floatingIDs: floatingIDs,
            fingerprint: sourceTree.structuralFingerprint(),
            restorationFrame: restorationRect(for: rect)
        )
    }

    private func physicalDisplayID(for screen: NSScreen) -> CGDirectDisplayID {
        tiledDragDisplayID(screen)
    }

    func handleDisplayChange(currentScreens: [NSScreen],
                             homeScreenForWorkspace: (Int) -> NSScreen?,
                             source: String = "displayChange") {
        beginLayoutGeneration()
        heldByKey.removeAll()
        maximized.removeAll()
        var migrations: [(old: TilingKey, dest: NSScreen)] = []
        var orphans: [TilingKey] = []

        for key in trees.keys {
            if ScratchpadID.isScratchpad(key.workspace) { continue }
            let dest = homeScreenForWorkspace(key.workspace)
            let homeID = dest.map { TilingKey(workspace: key.workspace, screen: $0).screenID }
            if homeID == key.screenID { continue }
            if let dest {
                migrations.append((key, dest))
            } else {
                orphans.append(key)
            }
        }

        for (oldKey, newScreen) in migrations {
            guard let tree = trees.removeValue(forKey: oldKey) else { continue }
            let newKey = TilingKey(workspace: oldKey.workspace, screen: newScreen)
            let rect = layoutRect(for: newKey, screen: newScreen)
            tree.dropAutomaticSplitOverrides(ifTurnedTo: rect)
            ledger.carry(from: oldKey, to: newKey)
            if let existing = trees[newKey] {
                let (keep, donor) = existing.allWindows.count >= tree.allWindows.count
                    ? (existing, tree) : (tree, existing)
                let keepIDs = Set(keep.allWindows.map { $0.windowID })
                let collisionSource = source == "displayChange" ? "collision" : source
                var merged = 0
                for w in donor.allWindows where !keepIDs.contains(w.windowID) {
                    if smartInsertFitting(w, into: keep,
                                          maxDepth: maxDepth(for: newScreen), rect: rect) {
                        merged += 1
                    } else {
                        hyprLog(.notice, .lifecycle, "display change: no room to merge '\(w.title ?? "?")' (\(w.windowID)) into ws\(oldKey.workspace) tree — deferring to next tile pass")
                    }
                }
                let dropped = Set(judgeForPublish(keep, key: newKey, rect: rect, source: collisionSource))
                trees[newKey] = keep
                queueFitDrops(dropped, workspace: oldKey.workspace, screen: newScreen)
                hyprLog(.notice, .lifecycle, "display change: ws\(oldKey.workspace) tree collision at sid=\(newKey.screenID) — kept \(keep.allWindows.count - merged)-window tree, merged \(merged) from the other")
                continue
            }
            let dropped = judgeForPublish(tree, key: newKey, rect: rect, source: source)
            trees[newKey] = tree
            queueFitDrops(Set(dropped), workspace: oldKey.workspace, screen: newScreen)
            hyprLog(.notice, .lifecycle, "display change: migrated ws\(oldKey.workspace) tree from sid=\(oldKey.screenID) to home (\(tree.allWindows.count) windows)")
        }

        for key in orphans {
            let count = trees[key]?.allWindows.count ?? 0
            trees.removeValue(forKey: key)
            hyprLog(.debug, .lifecycle, "display change: pruned orphaned tree for ws \(key.workspace) (\(count) windows)")
        }

        ledger.prune { trees[$0] != nil }
    }

    private var layoutEngine: LayoutEngine {
        LayoutEngine(gapSize: gapSize, outerPadding: outerPadding,
                     minSlotDimension: minSlotDimension)
    }

    private lazy var readbackPoller = FrameReadbackPoller(
        generation: { [weak self] in self?.layoutGeneration ?? UInt64.max },
        ioFactory: frameSizingIOFactory
    )

    private var sharedPassBudgetStart: TimeInterval?

    func sharingOnePassBudget<T>(_ body: () -> T) -> T {
        let previous = sharedPassBudgetStart
        sharedPassBudgetStart = previous ?? readbackPoller.now
        defer { sharedPassBudgetStart = previous }
        return body()
    }

    var passBudgetLeft: Bool {
        guard let start = sharedPassBudgetStart else { return true }
        return PassBudget(started: start).forLaterPass(at: readbackPoller.now) != nil
    }

    private lazy var timeoutRecoveryPoller: FrameReadbackPoller = {
        FrameReadbackPoller(
            configuration: FrameSizingConfiguration().withTimeoutRecoveryBudget,
            generation: { [weak self] in self?.layoutGeneration ?? UInt64.max },
            ioFactory: frameSizingIOFactory
        )
    }()

    private func applyTrackedLayout(_ tree: BSPTree, in rect: CGRect,
                                    generation: UInt64,
                                    key: TilingKey,
                                    inserted: [CGWindowID] = [],
                                    restorationUsableFrame: CGRect? = nil,
                                    fitSource: String = "tile",
                                    keepsPreShape: Bool = false,
                                    fitDropsIncumbents: Bool = false,
                                    topologyRecoveryMaxDepth: Int? = nil) -> LayoutApplicationOutcome {
        let treeOnly = passHeldIDs == nil
        if treeOnly {
            passHeldIDs = heldWindowIDsSource().intersection(tree.allWindows.map(\.windowID))
        }
        defer { if treeOnly { passHeldIDs = nil } }
        if treeOnly, !heldWindowIDs.isEmpty {
            heldByKey[key, default: []].formUnion(heldWindowIDs)
            hyprLog(.notice, .tiling, "layout: ws\(key.workspace) holds \(heldWindowIDs.sorted()) — leaves kept, no frame written")
        }
        let newcomers = Set(inserted)
            .subtracting(admittedWindowIDs[key.workspace] ?? [])
            .subtracting(trees[key]?.allWindows.map(\.windowID) ?? [])
        let maximizedID = maximizedIDForPass(key: key, tree: tree, newcomers: newcomers)
        passMaximizedID = maximizedID
        let (outcome, passDrops) = collectingFitDrops { applyVerifiedLayout(tree, in: rect, generation: generation,
                                          restorationUsableFrame: restorationUsableFrame
                                              ?? scratchpadRestorationFrame(for: key),
                                          newcomerIDs: newcomers,
                                          fitSource: fitSource,
                                          fitScope: Self.fitScope(key),
                                          fitMaxDepth: maxDepth(for: key),
                                          keepsPreShape: keepsPreShape,
                                          fitDropsIncumbents: fitDropsIncumbents,
                                          fitWorkspace: key.workspace,
                                          fitScreen: screen(for: key),
                                          topologyRecoveryMaxDepth: topologyRecoveryMaxDepth) }
        passMaximizedID = nil
        noteGeometry(outcome, for: key, generation: generation, inserted: inserted)
        if let maximizedID, layoutGeneration == generation, !heldWindowIDs.contains(maximizedID),
           !passDrops.contains(maximizedID),
           let window = tree.allWindows.first(where: { $0.windowID == maximizedID }),
           !fillsRect(window, rect: rect, generation: generation, key: key) {
            hyprLog(.notice, .tiling, "maximize ended: \(maximizedID) refused the full frame on ws\(key.workspace)")
            maximized.removeValue(forKey: key)
            var endTree = tree
            if tree.allWindows.contains(where: { passDrops.contains($0.windowID) }) {
                if trees[key] === tree { endTree = tree.deepClone() }
                for window in endTree.allWindows where passDrops.contains(window.windowID) { endTree.remove(window) }
            }
            let restored = applyVerifiedLayout(endTree, in: rect, generation: generation,
                                               newcomerIDs: newcomers,
                                               fitSource: "maximizeEnd",
                                               fitScope: Self.fitScope(key),
                                               fitMaxDepth: maxDepth(for: key),
                                               keepsPreShape: keepsPreShape,
                                               fitWorkspace: key.workspace,
                                               fitScreen: screen(for: key))
            noteGeometry(restored, for: key, generation: generation, inserted: inserted)
            return restored
        }
        return outcome
    }

    private func screen(for key: TilingKey) -> NSScreen? {
        displayManager.screens.first { TilingKey(workspace: key.workspace, screen: $0) == key }
    }

    private func scratchpadRestorationFrame(for key: TilingKey) -> CGRect? {
        guard ScratchpadID.isScratchpad(key.workspace),
              let screen = displayManager.screens.first(where: {
                  TilingKey(workspace: key.workspace, screen: $0) == key
              }) else { return nil }
        return displayManager.cgRect(for: screen)
    }

    internal func applyVerifiedLayout(_ tree: BSPTree, in rect: CGRect,
                                      generation: UInt64,
                                      originalFrames suppliedOriginalFrames: [CGWindowID: CGRect]? = nil,
                                      restorationUsableFrame suppliedRestorationFrame: CGRect? = nil,
                                      newcomerIDs: Set<CGWindowID> = [],
                                      fitSource: String = "tile",
                                      fitScope: String = "ws=? key=?",
                                      fitMaxDepth: Int = TilingConfig.defaultMaxDepth,
                                      keepsPreShape: Bool = false,
                                      fitDropsIncumbents: Bool = false,
                                      fitWorkspace: Int? = nil,
                                      fitScreen: NSScreen? = nil,
                                      topologyRecoveryMaxDepth: Int? = nil) -> LayoutApplicationOutcome {
        if !passFitDrops.isEmpty {
            hyprLog(.fault, .tiling, "layout fit drops \(passFitDrops.sorted()) outlived their attempt — cleared")
            assertionFailure("fit drops outlived their attempt")
            passFitDrops = []
        }
        defer { endAttemptDrops(newcomers: newcomerIDs, workspace: fitWorkspace, screen: fitScreen) }
        let previousFullScreen = passFullScreenIDs
        let states = tree.allWindows.filter { !heldWindowIDs.contains($0.windowID) }
            .map { ($0.windowID, isInNativeFullScreen($0)) }
        let unknown = states.filter { $0.1 == nil }.map(\.0)
        passFullScreenIDs = Set(states.filter { $0.1 != false }.map(\.0))
        defer { passFullScreenIDs = previousFullScreen }
        let full = passFullScreenIDs.subtracting(unknown)
        if !full.isEmpty {
            hyprLog(.notice, .tiling, "layout: \(full.sorted()) in native full screen"
                    + " — leaves kept, no frame written")
        }
        if !unknown.isEmpty {
            hyprLog(.notice, .tiling, "layout: \(unknown.sorted()) full screen unknown"
                    + " — leaves kept, no frame written")
        }
        let previousPlaced = passPlacedIDs
        passPlacedIDs = []
        defer { passPlacedIDs = previousPlaced }
        let fit = FitGate(source: passRetesting && fitSource == "tile" ? "retest" : fitSource,
                          scope: fitScope, maxDepth: fitMaxDepth,
                          keepsPreShape: keepsPreShape || passKeepsPreShape,
                          dropsIncumbents: fitDropsIncumbents,
                          workspace: fitWorkspace,
                          topologyRecoveryMaxDepth: topologyRecoveryMaxDepth)
        hyprLog(.debug, .tiling, "layout attempt: \(fitScope) source=\(fit.source)"
                + " preShape=\(fit.keepsPreShape) gen=\(generation)")
        let outcome = applyVerifiedLayoutAttempt(tree, in: rect, generation: generation,
                                                  originalFrames: suppliedOriginalFrames,
                                                  restorationUsableFrame: suppliedRestorationFrame,
                                                  newcomerIDs: newcomerIDs, fit: fit)
        switch outcome {
        case .accepted: break
        case let .rejectedRestored(reason, frames, progress):
            hyprLog(.notice, .tiling, "verified layout rejected and restored: reason=\(reason.trace) actual=\(frames)"
                    + Self.overlapTrace(progress))
        case let .degraded(candidateReason, restorationReason, attempted, frames, progress):
            hyprLog(.notice, .tiling,
                    "verified layout degraded: candidate=\(candidateReason.trace) restoration=\(restorationReason?.trace ?? "nil") attempted=\(attempted) actual=\(frames)"
                    + Self.overlapTrace(progress))
        }
        if layoutGeneration == generation, !passPlacedIDs.isEmpty,
           let line = Self.unplacedLine(tree.allWindows.map(\.windowID), placed: passPlacedIDs,
                                        skipped: unwrittenWindowIDs.union(passFitDrops),
                                        scope: fitScope, source: fitSource, generation: generation) {
            hyprLog(.notice, .tiling, line)
        }
        return outcome
    }

    static func unplacedLine(_ members: [CGWindowID], placed: Set<CGWindowID>, skipped: Set<CGWindowID>,
                             scope: String, source: String, generation: UInt64) -> String? {
        let unplaced = members.filter { !placed.contains($0) && !skipped.contains($0) }
        guard !unplaced.isEmpty else { return nil }
        return "layout unplaced: \(scope) source=\(source) gen=\(generation) ids=\(unplaced.sorted())"
            + " — in the tree, but no layout of this attempt placed them"
    }

    private func notePlaced(_ layouts: [(HyprWindow, CGRect)]) {
        for (window, _) in layouts { passPlacedIDs.insert(window.windowID) }
    }

    private static func overlapTrace(_ progress: FrameSizingProgressReport) -> String {
        guard !progress.restorationOverlaps.isEmpty else { return "" }
        return " originalOverlap=" + progress.restorationOverlaps
            .map { "\($0.first)/\($0.second)" }.joined(separator: ",")
    }

    private static func offTargetTrace(_ layouts: [(HyprWindow, CGRect)],
                                       actual: [CGWindowID: CGRect]) -> String {
        let off = layouts.compactMap { window, target -> String? in
            guard let frame = actual[window.windowID] else {
                return "\(window.windowID): target=\(target) actual=unread"
            }
            let close = abs(frame.minX - target.minX) <= 1 && abs(frame.minY - target.minY) <= 1
                && abs(frame.width - target.width) <= 1 && abs(frame.height - target.height) <= 1
            return close ? nil : "\(window.windowID): target=\(target) actual=\(frame)"
        }
        return " off=[" + off.joined(separator: ", ") + "]"
    }

    private func publishes(_ outcome: LayoutApplicationOutcome) -> Bool {
        guard case let .accepted(_, progress) = outcome else { return false }
        return progress.candidateVerified
    }

    private func noteGeometry(_ outcome: LayoutApplicationOutcome, for key: TilingKey,
                              generation: UInt64, inserted: [CGWindowID]) {
        guard layoutGeneration == generation else { return }
        if publishes(outcome) {
            clearLayoutMarks(key)
            return
        }
        var ids = Set(inserted)
        ids.formUnion(outcome.progress.candidate.targetIDs)
        var restored = false
        if case .rejectedRestored = outcome { restored = true }
        ledger.mark(key, windowIDs: ids, insertedIDs: Set(inserted), restored: restored)
    }

    var unverifiedLayouts: [UnverifiedLayout] {
        ledger.unverifiedKeys.sorted { ($0.workspace, $0.screenID) < ($1.workspace, $1.screenID) }
            .map { key in
                let screen = displayManager.screens.first {
                    TilingKey(workspace: key.workspace, screen: $0) == key
                }
                let treeIDs = Set(trees[key]?.allWindows.map(\.windowID) ?? [])
                return UnverifiedLayout(workspace: key.workspace, screen: screen,
                                        windowIDs: (ledger.unverifiedRecord(for: key)?.windowIDs ?? []).union(treeIDs),
                                        insertedIDs: ledger.unverifiedRecord(for: key)?.insertedIDs ?? [])
            }
    }

    var unverifiedGeometryWindowIDs: Set<CGWindowID> {
        unverifiedLayouts.reduce(into: Set<CGWindowID>()) { $0.formUnion($1.windowIDs) }
    }

    var pendingRecoveryWindowIDs: Set<CGWindowID> { pendingRecoverySource() }

    var pendingRecoverySource: () -> Set<CGWindowID> = { [] }

    func markUnverifiedGeometry(forWorkspace workspace: Int, screen: NSScreen, reason: String) {
        let key = TilingKey(workspace: workspace, screen: screen)
        guard let tree = trees[key] else { return }
        ledger.mark(key, windowIDs: Set(tree.allWindows.map(\.windowID)), insertedIDs: [], restored: false)
        hyprLog(.notice, .tiling, "unverified mark set for ws\(workspace): \(reason)")
    }

    @discardableResult
    func clearUnverifiedGeometry(forWorkspace workspace: Int, screen: NSScreen) -> Bool {
        let key = TilingKey(workspace: workspace, screen: screen)
        guard ledger.clearUnverifiedIfRestored(key) else {
            hyprLog(.notice, .tiling, "unverified mark kept for ws\(workspace): a rollback did not verify")
            return false
        }
        return true
    }

    private struct VerifiedAttempt {
        let tree: BSPTree
        let candidate: BSPTree
        let rect: CGRect
        let generation: UInt64
        let windows: [HyprWindow]
        let originalFrames: [CGWindowID: CGRect]
        let restorationFrame: CGRect
        let newcomerIDs: Set<CGWindowID>
        let firstLayouts: [(HyprWindow, CGRect)]
        let firstRatios: BSPTree?
        let fitTree: BSPTree?
        let fit: FitGate
        let judged: BSPTree
        let scaleChanges: [CGWindowID: (from: CGFloat, to: CGFloat)]
        let budget: PassBudget
        let scalePoller: FrameReadbackPoller
        let poller: FrameReadbackPoller
    }

    private struct TerminalPass {
        var result: FrameReadbackPoller.Result
        var layouts: [(HyprWindow, CGRect)]
        var written: [[(HyprWindow, CGRect)]] = []
        var onScreen: [CGWindowID: CGRect] = [:]
        var learnedConflict = false
        var adopt: () -> Void = {}
    }

    private enum AttemptStep<Value> {
        case proceed(Value)
        case finished(LayoutApplicationOutcome)
    }

    private func applyVerifiedLayoutAttempt(_ tree: BSPTree, in rect: CGRect, generation: UInt64,
                                            originalFrames suppliedOriginalFrames: [CGWindowID: CGRect]?,
                                            restorationUsableFrame suppliedRestorationFrame: CGRect?,
                                            newcomerIDs: Set<CGWindowID>,
                                            fit: FitGate) -> LayoutApplicationOutcome {
        var windows = tree.allWindows.filter { !unwrittenWindowIDs.contains($0.windowID) }
        let restorationFrame = suppliedRestorationFrame ?? restorationRect(for: rect)
        var originalFrames: [CGWindowID: CGRect]
        switch attemptOriginals(windows, supplied: suppliedOriginalFrames, generation: generation) {
        case let .finished(outcome): return outcome
        case let .proceed(frames): originalFrames = frames
        }

        let candidate: BSPTree
        var firstRatios: BSPTree?
        var fitTree: BSPTree?
        var judged = !fit.keepsPreShape ? withoutTurnedPins(tree, in: rect) : tree
        func leaveOutFitDrops() {
            let gone = passFitDrops.intersection(tree.allWindows.map(\.windowID))
            guard !gone.isEmpty else { return }
            for window in tree.allWindows where gone.contains(window.windowID) { tree.remove(window) }
            if judged !== tree {
                judged = judged.deepClone()
                for window in judged.allWindows where gone.contains(window.windowID) { judged.remove(window) }
            }
            windows.removeAll { gone.contains($0.windowID) }
            originalFrames = originalFrames.filter { !gone.contains($0.key) }
        }
        leaveOutFitDrops()
        let nextTree = !fit.keepsPreShape ? nextShape(tree, in: rect, fit: fit) : nil
        if let nextTree {
            candidate = nextTree.tree
            firstRatios = nextTree.adjusted ? nextTree.tree.deepClone() : nil
        } else {
            switch fitCandidate(judged, original: tree, in: rect, originals: originalFrames, fit: fit,
                                newcomers: newcomerIDs) {
            case let .candidate(shaped, adopt, drops):
                candidate = shaped.deepClone()
                if !drops.isEmpty { commitGateDrops(drops, fit: fit) }
                leaveOutFitDrops()
                switch adopt {
                case .none: break
                case .ratios: firstRatios = shaped
                case .root: fitTree = shaped
                }
            case .preShape:
                candidate = tree.deepClone()
                let known = knownMinimumConflicts(in: candidate, rect: rect)
                if !known.isEmpty {
                    candidate.adjustForMinSizes(known, in: rect, gap: gapSize, padding: outerPadding)
                    firstRatios = candidate.deepClone()
                }
            }
        }
        let firstLayouts = writable(candidate.layout(in: rect, gap: gapSize, padding: outerPadding))
        notePlaced(firstLayouts)
        let scaleChanges = scaleChanges(originalFrames, destination: rect)
        let budget = PassBudget(started: sharedPassBudgetStart ?? readbackPoller.now)
        let scalePoller = scaleChanges.isEmpty ? readbackPoller : readbackPoller.withScaleChangeBudget()
        let poller = scalePoller.withRemainingBudget(budget.forCandidate(at: readbackPoller.now))
        if !scaleChanges.isEmpty {
            hyprLog(.notice, .tiling, "verified layout scale change: ids=["
                    + scaleChanges.keys.sorted().map { id in
                        let change = scaleChanges[id]!
                        return "\(id):\(Self.scale(change.from))→\(Self.scale(change.to))"
                    }.joined(separator: ", ")
                    + "] deadline=\(Int((poller.deadline * 1000).rounded()))ms")
        }
        if let onTeleportWillWrite {
            onTeleportWillWrite(TeleportPlanner.moves(originals: originalFrames,
                                                      targets: firstLayouts.map { ($0.0.windowID, $0.1) }))
        }
        let attempt = VerifiedAttempt(tree: tree, candidate: candidate, rect: rect, generation: generation,
                                      windows: windows, originalFrames: originalFrames,
                                      restorationFrame: restorationFrame, newcomerIDs: newcomerIDs,
                                      firstLayouts: firstLayouts,
                                      firstRatios: firstRatios, fitTree: fitTree,
                                      fit: fit, judged: judged,
                                      scaleChanges: scaleChanges,
                                      budget: budget, scalePoller: scalePoller, poller: poller)
        let first = runFirstPass(attempt)
        if case .accepted = first.verdict {
            adoptFirstRatios(attempt)
            return .accepted(actualFrames: first.actualFrames,
                             progress: FrameSizingProgressReport(candidate: first.progress))
        }
        switch answerRefusal(first, attempt) {
        case let .finished(outcome): return outcome
        case let .proceed(terminal): return finishRefusedAttempt(terminal, attempt)
        }
    }

    private func attemptOriginals(_ windows: [HyprWindow], supplied: [CGWindowID: CGRect]?,
                                  generation: UInt64) -> AttemptStep<[CGWindowID: CGRect]> {
        if let suppliedOriginalFrames = supplied?.filter({ !unwrittenWindowIDs.contains($0.key) }) {
            guard suppliedOriginalFrames.count == windows.count,
                  windows.allSatisfy({ suppliedOriginalFrames[$0.windowID] != nil }) else {
                let missing = windows.first { suppliedOriginalFrames[$0.windowID] == nil }
                return .finished(.degraded(candidateReason: .windowUnavailable(missing?.windowID ?? 0),
                                           restorationReason: nil, restorationAttempted: false,
                                           actualFrames: suppliedOriginalFrames,
                                           progress: FrameSizingProgressReport()))
            }
            return .proceed(suppliedOriginalFrames)
        }
        let captured = readbackPoller.captureFrames(windows, generation: generation)
        guard case .accepted = captured.verdict,
              captured.actualFrames.count == windows.count else {
            let missing = windows.first { captured.actualFrames[$0.windowID] == nil }
            return .finished(.degraded(
                candidateReason: captured.verdict.failure ?? .windowUnavailable(missing?.windowID ?? 0),
                restorationReason: nil, restorationAttempted: false,
                actualFrames: captured.actualFrames,
                progress: FrameSizingProgressReport(candidate: captured.progress)
            ))
        }
        return .proceed(captured.actualFrames)
    }

    private func laterPass(_ poller: FrameReadbackPoller, _ name: String,
                           budget: PassBudget) -> FrameReadbackPoller? {
        let now = readbackPoller.now
        guard let left = budget.forLaterPass(at: now) else {
            hyprLog(.notice, .tiling, "verified layout \(name) skipped: "
                    + "\(Int((budget.remaining(at: now) * 1000).rounded()))ms of the pass budget left")
            return nil
        }
        return poller.withRemainingBudget(left)
    }

    private func runFirstPass(_ attempt: VerifiedAttempt) -> FrameReadbackPoller.Result {
        let crossing = crossingWrites(attempt.originalFrames, layouts: attempt.firstLayouts,
                                      destination: attempt.rect)
        let positionFirstIDs = crossing.positionFirst
        let inPlaceStaging = inPlaceStagingOrigins(attempt.originalFrames, layouts: attempt.firstLayouts,
                                                   destination: attempt.rect)
            .merging(crossing.inPlaceStaging, uniquingKeysWith: { first, _ in first })
        return !positionFirstIDs.isEmpty || !inPlaceStaging.isEmpty
            ? reconcile(attempt.poller.applyWorkspaceReveal(attempt.firstLayouts,
                                                            positionFirstWindowIDs: positionFirstIDs,
                                                            firstReadWindowIDs: Self.firstReadWindowIDs(
                                                                originals: attempt.originalFrames,
                                                                targets: attempt.firstLayouts.filter {
                                                                    positionFirstIDs.contains($0.0.windowID)
                                                                }.map { ($0.0.windowID, $0.1) },
                                                                screens: displayManager.screens.map {
                                                                    displayManager.cgRect(for: $0)
                                                                }),
                                                            stagingOrigins: crossing.staging,
                                                            crossingSizes: crossing.crossingSizes,
                                                            inPlaceStagingOrigins: inPlaceStaging,
                                                            usableFrame: attempt.rect, gap: gapSize,
                                                            generation: attempt.generation,
                                                            originalFrames: attempt.originalFrames),
                        generation: attempt.generation)
            : applyLayout(attempt.firstLayouts, usableFrame: attempt.rect, generation: attempt.generation,
                          poller: attempt.poller, originalFrames: attempt.originalFrames)
    }

    private func answerRefusal(_ first: FrameReadbackPoller.Result,
                               _ attempt: VerifiedAttempt) -> AttemptStep<TerminalPass> {
        let candidate = attempt.candidate, tree = attempt.tree
        let rect = attempt.rect, generation = attempt.generation
        var terminal = TerminalPass(result: first, layouts: attempt.firstLayouts,
                                    written: [attempt.firstLayouts],
                                    onScreen: attempt.originalFrames.merging(first.actualFrames) { $1 },
                                    adopt: { self.adoptFirstRatios(attempt) })
        if case .rejected = first.verdict, !first.conflicts.isEmpty,
           layoutGeneration == generation {
            terminal.learnedConflict = true
            let conflicts = first.conflicts.map { (window: $0.window, actual: $0.actual) }
            candidate.adjustForMinSizes(conflicts, in: rect, gap: gapSize, padding: outerPadding,
                                        givingWayOnUserSet: true)
            var adjusted = writable(candidate.layout(in: rect, gap: gapSize, padding: outerPadding))
            var broken = knownMinimumConflicts(in: adjusted)
            if !broken.isEmpty {
                candidate.adjustForMinSizes(broken, in: rect, gap: gapSize, padding: outerPadding,
                                            givingWayOnUserSet: true)
                adjusted = writable(candidate.layout(in: rect, gap: gapSize, padding: outerPadding))
                broken = knownMinimumConflicts(in: adjusted)
            }
            let frames = Dictionary(uniqueKeysWithValues: adjusted.map { ($0.0.windowID, $0.1) })
            if let ruling = broken.first {
                hyprLog(.notice, .tiling, "adjusted layout skipped: wid=\(ruling.window.windowID)"
                        + " floor=\(Self.sizeText(ruling.actual))"
                        + " slot=\(Self.sizeText(frames[ruling.window.windowID]?.size ?? .zero))"
                        + " — a known minimum rules it out")
            }
            let tolerance = FrameSizingConfiguration().sizeOvershootTolerance
            let resolves = broken.isEmpty && first.observations.allSatisfy { observation in
                guard let frame = frames[observation.window.windowID] else { return false }
                return (!observation.widthConflict || observation.actual.width <= frame.width + tolerance)
                    && (!observation.heightConflict || observation.actual.height <= frame.height + tolerance)
            }
            if resolves, let adjustedPoller = laterPass(attempt.poller, "adjusted pass", budget: attempt.budget) {
                terminal.layouts = adjusted
                terminal.result = applyLayoutFinal(adjusted, usableFrame: rect, generation: generation,
                                                   poller: adjustedPoller)
                terminal.written.append(adjusted)
                notePlaced(adjusted)
                terminal.onScreen.merge(terminal.result.actualFrames) { $1 }
                terminal.learnedConflict = terminal.learnedConflict || !terminal.result.conflicts.isEmpty
                let adoptAdjusted = {
                    if attempt.fitTree != nil {
                        self.adoptFitTree(candidate.deepClone(), into: tree, rect: rect)
                    } else {
                        self.copyVerifiedRatios(from: candidate.root, to: tree.root)
                    }
                }
                terminal.adopt = adoptAdjusted
                if case .accepted = terminal.result.verdict {
                    adoptAdjusted()
                    return .finished(.accepted(actualFrames: terminal.result.actualFrames,
                                               progress: FrameSizingProgressReport(candidate: terminal.result.progress)))
                }
            }

            let adjustedStillRefused = !resolves || !terminal.result.conflicts.isEmpty
            let recovered = attempt.fit.topologyRecoveryMaxDepth.flatMap { maxDepth in
                topologyRecoveredTree(attempt.windows, in: rect, maxDepth: maxDepth)
            }
            if adjustedStillRefused, layoutGeneration == generation,
               let recovered, let recoveryPoller = laterPass(attempt.poller, "topology recovery", budget: attempt.budget) {
                hyprLog(.notice, .tiling, "admission topology recovery: ids="
                        + "[" + attempt.windows.map { String($0.windowID) }.joined(separator: ", ") + "]")
                let layouts = recovered.layout(in: rect, gap: gapSize, padding: outerPadding)
                terminal.layouts = layouts
                terminal.result = applyLayoutFinal(layouts, usableFrame: rect, generation: generation,
                                                   poller: recoveryPoller)
                terminal.written.append(layouts)
                notePlaced(layouts)
                terminal.onScreen.merge(terminal.result.actualFrames) { $1 }
                terminal.learnedConflict = terminal.learnedConflict || !terminal.result.conflicts.isEmpty
                terminal.adopt = { tree.root = recovered.root }
                if case .accepted = terminal.result.verdict {
                    tree.root = recovered.root
                    hyprLog(.notice, .tiling, "admission topology recovery accepted")
                    return .finished(.accepted(actualFrames: terminal.result.actualFrames,
                                               progress: FrameSizingProgressReport(candidate: terminal.result.progress)))
                }
            } else if adjustedStillRefused, layoutGeneration == generation, parksOriginals(attempt),
                      let reask = reaskedFit(attempt, written: terminal.written, source: "reask"),
                      let reaskPoller = laterPass(attempt.poller, "layout fit re-ask", budget: attempt.budget) {
                terminal.layouts = reask.layouts
                terminal.result = applyLayoutFinal(reask.layouts, usableFrame: rect, generation: generation,
                                                   poller: reaskPoller)
                terminal.written.append(reask.layouts)
                notePlaced(reask.layouts)
                terminal.onScreen.merge(terminal.result.actualFrames) { $1 }
                terminal.learnedConflict = terminal.learnedConflict || !terminal.result.conflicts.isEmpty
                let adoptReask = {
                    self.adoptFitTree(reask.tree.deepClone(), into: tree, rect: rect)
                    self.passFitDrops.formUnion(reask.drops)
                }
                terminal.adopt = adoptReask
                if case .accepted = terminal.result.verdict {
                    adoptReask()
                    hyprLog(.notice, .tiling, "layout fit re-ask accepted: \(attempt.fit.scope)")
                    return .finished(.accepted(actualFrames: terminal.result.actualFrames,
                                               progress: FrameSizingProgressReport(candidate: terminal.result.progress)))
                }
            } else if !resolves {
                hyprLog(.notice, .tiling, "adjusted layout cannot resolve observed constraints — restoring")
            }
        }
        return .proceed(terminal)
    }

    private func parksOriginals(_ attempt: VerifiedAttempt) -> Bool {
        !RollbackPlan.parkedIncumbents(originalFrames: attempt.originalFrames, newcomerIDs: attempt.newcomerIDs,
                                       restorationFrame: attempt.restorationFrame,
                                       slack: FrameSizingConfiguration().aggregateSafetySlack).isEmpty
    }

    private func finishRefusedAttempt(_ terminal: TerminalPass, _ attempt: VerifiedAttempt) -> LayoutApplicationOutcome {
        let generation = attempt.generation, windows = attempt.windows
        var terminalResult = terminal.result
        var candidateProgress = FrameSizingProgressReport(candidate: terminalResult.progress)
        var onScreen = terminal.onScreen
        var learnedConflict = terminal.learnedConflict
        guard layoutGeneration == generation else {
            return .degraded(candidateReason: .superseded, restorationReason: nil,
                             restorationAttempted: false,
                             actualFrames: terminalResult.actualFrames,
                             progress: candidateProgress)
        }
        var reason = terminalResult.verdict.failure ?? .attemptsExhausted
        hyprLog(.notice, .tiling, "verified layout candidate failed: reason=\(reason.trace)"
                + " phase=\(terminalResult.progress.phase.rawValue)"
                + Self.offTargetTrace(terminal.layouts, actual: terminalResult.actualFrames)
                + " actual=\(terminalResult.actualFrames)")
        if keepsTimedOutAdmission, reason.isTimeout, Self.wroteEveryTarget(terminalResult.progress) {
            terminal.adopt()
            hyprLog(.notice, .tiling, "verified layout kept unverified: reason=\(reason)"
                    + " phase=\(terminalResult.progress.phase.rawValue) ids=["
                    + windows.map { String($0.windowID) }.joined(separator: ", ")
                    + "] — a timeout, not a refusal; no rollback")
            var kept = candidateProgress
            kept.keptWithoutRollback = true
            return .degraded(candidateReason: reason, restorationReason: nil,
                             restorationAttempted: false,
                             actualFrames: terminalResult.actualFrames,
                             progress: kept)
        }
        var retriedBeforeRollback = false
        if let retry = retryBeforeRollback(reason, terminal, attempt) {
            if case .accepted = retry.verdict {
                terminal.adopt()
                hyprLog(.notice, .tiling, "verified layout AX timeout retry accepted")
                return .accepted(actualFrames: retry.actualFrames,
                                 progress: FrameSizingProgressReport(candidate: retry.progress))
            }
            retriedBeforeRollback = true
            terminalResult = retry
            onScreen.merge(retry.actualFrames) { $1 }
            learnedConflict = learnedConflict || !retry.conflicts.isEmpty
            candidateProgress = FrameSizingProgressReport(candidate: retry.progress)
            reason = retry.verdict.failure ?? .attemptsExhausted
            hyprLog(.notice, .tiling, "verified layout AX timeout retry refused: reason=\(reason.trace)"
                    + Self.offTargetTrace(terminal.layouts, actual: retry.actualFrames))
            guard layoutGeneration == generation else {
                return .degraded(candidateReason: .superseded, restorationReason: nil,
                                 restorationAttempted: false,
                                 actualFrames: retry.actualFrames,
                                 progress: candidateProgress)
            }
        }
        let leftInPlace: Set<CGWindowID>
        switch RollbackPlan.make(originalFrames: attempt.originalFrames, newcomerIDs: attempt.newcomerIDs,
                                 restorationFrame: attempt.restorationFrame,
                                 slack: FrameSizingConfiguration().aggregateSafetySlack) {
        case let .refused(invalidOriginalID):
            var written = terminal
            written.onScreen = onScreen
            written.learnedConflict = learnedConflict
            return parkedFollowUp(written, attempt, reason: reason, invalidOriginalID: invalidOriginalID,
                                  actualFrames: terminalResult.actualFrames, progress: candidateProgress)
        case let .restore(leavingInPlace):
            leftInPlace = leavingInPlace
        }
        if !leftInPlace.isEmpty {
            hyprLog(.notice, .tiling, "verified layout rollback leaves newcomers in place: ids=["
                    + leftInPlace.sorted().map(String.init).joined(separator: ", ")
                    + "] — their originals are outside the restoration rect")
        }
        let originals = windows.compactMap { window in
            leftInPlace.contains(window.windowID)
                ? nil : attempt.originalFrames[window.windowID].map { (window, $0) }
        }
        let restoresAcrossScales = originals.contains { attempt.scaleChanges[$0.0.windowID] != nil }
        let restorationPoller = restoresAcrossScales ? attempt.scalePoller : readbackPoller
        let order = restorationWriteOrder(originals, sentTo: terminal.layouts,
                                          written: terminalResult.progress.possiblyWritten)
        let restored = restore(originals, poller: restorationPoller, order: order, attempt: attempt)
        var progress = candidateProgress
        progress.restoration = restored.progress
        progress.restorationOverlaps = restored.overlaps
        if case .accepted = restored.verdict {
            let relaxedScalePoller = attempt.scaleChanges.isEmpty
                ? timeoutRecoveryPoller : timeoutRecoveryPoller.withScaleChangeBudget()
            if !retriedBeforeRollback, terminalResult.progress.phase == .candidate,
               terminalResult.progress.timeoutShapedCannotComplete,
               reason.isDirectCannotComplete,
               layoutGeneration == generation,
               let relaxedPoller = laterPass(relaxedScalePoller, "AX timeout recovery", budget: attempt.budget) {
                return retryAfterAXTimeout(reason, attempt, poller: relaxedPoller,
                                           restorationPoller: restoresAcrossScales
                                               ? relaxedScalePoller : timeoutRecoveryPoller,
                                           originals: originals)
            }
            return .rejectedRestored(reason: reason, actualFrames: restored.actualFrames,
                                     progress: progress)
        }
        return .degraded(candidateReason: reason,
                         restorationReason: restored.verdict.failure,
                         restorationAttempted: true,
                         actualFrames: restored.actualFrames,
                         progress: progress)
    }

    private func parkedFollowUp(_ terminal: TerminalPass, _ attempt: VerifiedAttempt,
                                reason: FrameSizingFailure, invalidOriginalID: CGWindowID,
                                actualFrames: [CGWindowID: CGRect],
                                progress: FrameSizingProgressReport) -> LayoutApplicationOutcome {
        withoutMinimaBypass {
            parkedFollowUpJudged(terminal, attempt, reason: reason, invalidOriginalID: invalidOriginalID,
                                 actualFrames: actualFrames, progress: progress)
        }
    }

    private func parkedFollowUpJudged(_ terminal: TerminalPass, _ attempt: VerifiedAttempt,
                                      reason: FrameSizingFailure, invalidOriginalID: CGWindowID,
                                      actualFrames: [CGWindowID: CGRect],
                                      progress: FrameSizingProgressReport) -> LayoutApplicationOutcome {
        var actual = actualFrames
        var onScreen = terminal.onScreen
        func degraded() -> LayoutApplicationOutcome {
            .degraded(candidateReason: reason, restorationReason: .outsideUsableFrame(invalidOriginalID),
                      restorationAttempted: false, actualFrames: actual, progress: progress)
        }
        guard !attempt.fit.keepsPreShape, layoutGeneration == attempt.generation else { return degraded() }
        guard terminal.learnedConflict, !reason.isTimeout else { return degraded() }
        if let reask = reaskedFit(attempt, written: terminal.written, source: "parkedFollowUp"),
           let poller = laterPass(attempt.poller, "parked follow-up", budget: attempt.budget) {
            notePlaced(reask.layouts)
            let followUp = applyLayoutFinal(reask.layouts, usableFrame: attempt.rect,
                                            generation: attempt.generation, poller: poller)
            if case .accepted = followUp.verdict {
                adoptFitTree(reask.tree.deepClone(), into: attempt.tree, rect: attempt.rect)
                passFitDrops.formUnion(reask.drops)
                hyprLog(.notice, .tiling, "layout fit parked follow-up accepted: \(attempt.fit.scope)")
                return .accepted(actualFrames: followUp.actualFrames,
                                 progress: FrameSizingProgressReport(candidate: followUp.progress))
            }
            actual = followUp.actualFrames
            onScreen.merge(followUp.actualFrames) { $1 }
            guard layoutGeneration == attempt.generation else { return degraded() }
        }
        guard attempt.fit.dropsIncumbents else { return degraded() }
        let request = fitRequest(for: attempt.judged, in: attempt.rect, policy: .automatic,
                                 newcomers: attempt.newcomerIDs, maxDepth: attempt.fit.maxDepth)
        guard case .cannotFit = LayoutFit.judge(request) else {
            hyprLog(.debug, .tiling, "layout fit: \(attempt.fit.scope) source=parkedFollowUp"
                    + " — the floors fit, nothing dropped for an overlap")
            return degraded()
        }
        let written = Set(attempt.windows.map(\.windowID))
        let drop = LayoutFit.chooseDrops(fitRequest(for: attempt.tree, in: attempt.rect, policy: .automatic,
                                                    newcomers: attempt.newcomerIDs,
                                                    maxDepth: attempt.fit.maxDepth),
                                         frames: onScreen.filter { written.contains($0.key) })
        guard !drop.isEmpty else { return degraded() }
        passFitDrops.formUnion(drop)
        hyprLog(.notice, .tiling, "layout fit: \(attempt.fit.scope) source=parkedFollowUp verdict=cannotFit"
                + " drop=\(drop) kept=\(attempt.windows.map(\.windowID).filter { !drop.contains($0) })"
                + " floors=\(fitFloorsText(attempt.tree)) — the originals are parked and these tiles overlap")
        return degraded()
    }

    private func retryAfterAXTimeout(_ reason: FrameSizingFailure, _ attempt: VerifiedAttempt,
                                     poller relaxedPoller: FrameReadbackPoller,
                                     restorationPoller relaxedRestorationPoller: FrameReadbackPoller,
                                     originals: [(HyprWindow, CGRect)]) -> LayoutApplicationOutcome {
        let generation = attempt.generation, firstLayouts = attempt.firstLayouts
        hyprLog(.notice, .tiling, "verified layout AX timeout recovery: reason=\(reason) ids="
                + "[" + attempt.windows.map { String($0.windowID) }.joined(separator: ", ") + "]")
        let standing = Dictionary(originals.map { ($0.0.windowID, $0.1) },
                                  uniquingKeysWith: { first, _ in first })
        let retry = timeoutRetry(firstLayouts, standing: standing, attempt: attempt, poller: relaxedPoller)
        if case .accepted = retry.verdict {
            adoptFirstRatios(attempt)
            hyprLog(.notice, .tiling, "verified layout AX timeout recovery accepted")
            return .accepted(actualFrames: retry.actualFrames,
                             progress: FrameSizingProgressReport(candidate: retry.progress))
        }

        var retryProgress = FrameSizingProgressReport(candidate: retry.progress)
        let retryReason = retry.verdict.failure ?? .attemptsExhausted
        hyprLog(.notice, .tiling,
                "verified layout AX timeout recovery refused: reason=\(retryReason)"
                + Self.offTargetTrace(firstLayouts, actual: retry.actualFrames))
        guard layoutGeneration == generation else {
            return .degraded(candidateReason: .superseded,
                             restorationReason: nil,
                             restorationAttempted: false,
                             actualFrames: retry.actualFrames,
                             progress: retryProgress)
        }
        let order = restorationWriteOrder(originals, sentTo: firstLayouts,
                                          written: retry.progress.possiblyWritten)
        let retryRestoration = restore(originals, poller: relaxedRestorationPoller, order: order,
                                       attempt: attempt)
        retryProgress.restoration = retryRestoration.progress
        retryProgress.restorationOverlaps = retryRestoration.overlaps
        if case .accepted = retryRestoration.verdict {
            return .rejectedRestored(reason: retryReason,
                                     actualFrames: retryRestoration.actualFrames,
                                     progress: retryProgress)
        }
        return .degraded(candidateReason: retryReason,
                         restorationReason: retryRestoration.verdict.failure,
                         restorationAttempted: true,
                         actualFrames: retryRestoration.actualFrames,
                         progress: retryProgress)
    }

    private func timeoutRetry(_ layouts: [(HyprWindow, CGRect)], standing: [CGWindowID: CGRect],
                              attempt: VerifiedAttempt,
                              poller: FrameReadbackPoller) -> FrameReadbackPoller.Result {
        let rect = attempt.rect, generation = attempt.generation
        let layouts = withoutFitDrops(layouts)
        let crossing = crossingWrites(standing, layouts: layouts, destination: rect)
        let inPlaceStaging = inPlaceStagingOrigins(standing, layouts: layouts, destination: rect)
            .merging(crossing.inPlaceStaging, uniquingKeysWith: { first, _ in first })
        return inPlaceStaging.isEmpty && crossing.positionFirst.isEmpty
            ? applyLayout(layouts, usableFrame: rect, generation: generation, poller: poller)
            : reconcile(poller.applyWorkspaceReveal(layouts,
                                                    positionFirstWindowIDs: crossing.positionFirst,
                                                    stagingOrigins: crossing.staging,
                                                    crossingSizes: crossing.crossingSizes,
                                                    inPlaceStagingOrigins: inPlaceStaging,
                                                    usableFrame: rect, gap: gapSize,
                                                    generation: generation),
                        generation: generation)
    }

    private func retryBeforeRollback(_ reason: FrameSizingFailure, _ terminal: TerminalPass,
                                     _ attempt: VerifiedAttempt) -> FrameReadbackPoller.Result? {
        let failed = terminal.result
        guard failed.progress.phase == .candidate, failed.progress.timeoutShapedCannotComplete,
              reason.isDirectCannotComplete, layoutGeneration == attempt.generation else { return nil }
        let arriving = reason.namedWindowIDs.contains { id in
            attempt.originalFrames[id].map { !$0.isSubstantiallyVisible(on: attempt.rect, threshold: 0.5) }
                ?? false
        }
        guard arriving else { return nil }
        let pause = FrameSizingConfiguration.timeoutRetryPause
        guard attempt.budget.forLaterPass(at: readbackPoller.now + pause) != nil else {
            hyprLog(.notice, .tiling, "verified layout AX timeout retry skipped: no pass budget left")
            return nil
        }
        readbackPoller.pause(pause)
        let relaxedScalePoller = attempt.scaleChanges.isEmpty
            ? timeoutRecoveryPoller : timeoutRecoveryPoller.withScaleChangeBudget()
        guard layoutGeneration == attempt.generation,
              let poller = laterPass(relaxedScalePoller, "AX timeout retry", budget: attempt.budget) else {
            return nil
        }
        hyprLog(.notice, .tiling, "verified layout AX timeout retry: reason=\(reason.trace)"
                + " pause=\(Int((pause * 1000).rounded()))ms ids=["
                + terminal.layouts.map { String($0.0.windowID) }.joined(separator: ", ") + "]")
        var retry = timeoutRetry(terminal.layouts, standing: attempt.originalFrames,
                                 attempt: attempt, poller: poller)
        retry.progress.possiblyWritten.formUnion(failed.progress.possiblyWritten)
        return retry
    }

    private func restore(_ originals: [(HyprWindow, CGRect)], poller: FrameReadbackPoller,
                         order: CrossingWrites, attempt: VerifiedAttempt) -> FrameReadbackPoller.Result {
        let originals = withoutFitDrops(originals)
        let run = {
            poller.applyRestoration(originals, usableFrame: attempt.restorationFrame,
                                    gap: self.gapSize, generation: attempt.generation,
                                    positionFirstWindowIDs: order.positionFirst,
                                    stagingOrigins: order.staging,
                                    crossingSizes: order.crossingSizes,
                                    inPlaceStagingOrigins: order.inPlaceStaging)
        }
        let first = run()
        guard let failure = first.verdict.failure, failure.isDirectCannotComplete,
              first.progress.timeoutShapedCannotComplete,
              layoutGeneration == attempt.generation else { return first }
        let pause = FrameSizingConfiguration.timeoutRetryPause
        hyprLog(.notice, .tiling, "verified layout rollback AX timeout: reason=\(failure.trace)"
                + " — once more in \(Int((pause * 1000).rounded()))ms")
        poller.pause(pause)
        guard layoutGeneration == attempt.generation else { return first }
        var second = run()
        second.progress.possiblyWritten.formUnion(first.progress.possiblyWritten)
        hyprLog(.notice, .tiling, "verified layout rollback retry "
                + (second.verdict.failure.map { "refused: reason=\($0.trace)" } ?? "accepted"))
        return second
    }

    private func topologyRecoveredTree(_ windows: [HyprWindow], in rect: CGRect,
                                       maxDepth: Int) -> BSPTree? {
        let recovered = BSPTree()
        let ordered = windows.enumerated().sorted { lhs, rhs in
            let left = minimumSize(for: lhs.element)
            let right = minimumSize(for: rhs.element)
            if left.width != right.width { return left.width > right.width }
            if left.height != right.height { return left.height > right.height }
            return lhs.offset < rhs.offset
        }.map(\.element)
        for window in ordered {
            guard smartInsertFitting(window, into: recovered, maxDepth: maxDepth, rect: rect) else {
                return nil
            }
        }
        return layoutCanAccommodateKnownMinimums(recovered, rect: rect) ? recovered : nil
    }

    private func knownMinimumConflicts(in tree: BSPTree, rect: CGRect) -> [(window: HyprWindow, actual: CGSize)] {
        knownMinimumConflicts(in: tree.layout(in: rect, gap: gapSize, padding: outerPadding))
    }

    private func knownMinimumConflicts(in layouts: [(HyprWindow, CGRect)]) -> [(window: HyprWindow, actual: CGSize)] {
        let slack = TilingConfig.minSizeConflictSlackPx
        return layouts.compactMap { window, frame in
            guard let provenance = minSizes.entry(for: window.windowID)?.provenance,
                  provenance != .seeded else { return nil }
            let minimum = minimumSize(for: window)
            guard minimum.width > frame.width + slack || minimum.height > frame.height + slack else { return nil }
            return (window, minimum)
        }
    }

    struct FitGate {
        var source: String = "tile"
        var scope: String = "ws=? key=?"
        var maxDepth: Int = TilingConfig.defaultMaxDepth
        var keepsPreShape = false
        var dropsIncumbents = false
        var workspace: Int?
        var topologyRecoveryMaxDepth: Int?
    }

    private static func fitScope(_ key: TilingKey) -> String {
        "ws=\(key.workspace) key=sid\(key.screenID)"
    }

    private func fitFloor(_ window: HyprWindow) -> LayoutFit.Floor {
        let size = minimumSize(for: window)
        guard size != .zero else { return .none }
        return LayoutFit.Floor(size: size, provenance: minSizes.entry(for: window.windowID)?.provenance)
    }

    private func fitRequest(for tree: BSPTree, in rect: CGRect, policy: LayoutFit.Policy,
                            newcomers: Set<CGWindowID> = [],
                            maxDepth: Int = TilingConfig.defaultMaxDepth) -> LayoutFit.Request {
        LayoutFit.Request(tree: tree, rect: rect, gap: gapSize, padding: outerPadding, policy: policy,
                          floor: fitFloor, maxDepth: maxDepth, minSlotDimension: minSlotDimension,
                          protectedIDs: splitTargetSource().map { [$0] } ?? [],
                          newcomerIDs: newcomers)
    }

    private func judgeFit(_ tree: BSPTree, in rect: CGRect, fit: FitGate,
                          newcomers: Set<CGWindowID> = []) -> LayoutFit.Verdict {
        let started = DispatchTime.now().uptimeNanoseconds
        let verdict = LayoutFit.judge(fitRequest(for: tree, in: rect, policy: .automatic, newcomers: newcomers,
                                                 maxDepth: fit.maxDepth))
        let head = "layout fit: \(fit.scope) source=\(fit.source)"
        switch verdict {
        case let .fits(fitted):
            let took = (DispatchTime.now().uptimeNanoseconds - started) / 1000
            hyprLog(.debug, .tiling, head + " verdict=fits ratios=\(fitted === tree ? "kept" : "moved") took=\(took)µs")
        case let .reshaped(_, how):
            hyprLog(.notice, .tiling, head + " verdict=reshaped(\(how.rawValue)) floors=\(fitFloorsText(tree))")
        case let .cannotFit(drop, rest):
            let incumbents = !Set(drop).isSubset(of: newcomers)
            let note = drop.isEmpty ? " — the last window stays, overflowing"
                : incumbents && !fit.dropsIncumbents
                ? " — kept as before: only a retile, a reveal, a restore, a display change or a resume drops a window"
                : ""
            hyprLog(.notice, .tiling, head + " verdict=cannotFit drop=\(drop) kept=\(rest.allWindows.map(\.windowID))"
                    + " floors=\(fitFloorsText(tree))" + note)
        case let .refused(conflict):
            let slot = tree.layout(in: rect, gap: gapSize, padding: outerPadding)
                .first { $0.0.windowID == conflict }?.1.size ?? .zero
            let floor = tree.allWindows.first { $0.windowID == conflict }.map(fitFloor)?.size ?? .zero
            hyprLog(.notice, .tiling, head + " verdict=refused conflict=\(conflict)"
                    + " floor=\(Self.sizeText(floor)) slot=\(Self.sizeText(slot))")
        }
        return verdict
    }

    private func fitFloorsText(_ tree: BSPTree) -> String {
        "[" + tree.allWindows.compactMap { window -> String? in
            let floor = fitFloor(window)
            guard floor.isEvidence, let provenance = floor.provenance else { return nil }
            return "\(window.windowID):\(Self.sizeText(floor.size))/\(provenance.rawValue)"
        }.joined(separator: ", ") + "]"
    }

    private enum FitAdoption {
        case none
        case ratios
        case root
    }

    private enum FitCandidate {
        case candidate(BSPTree, adopt: FitAdoption, drops: Set<CGWindowID> = [])
        case preShape
    }

    private func fitCandidate(_ judged: BSPTree, original tree: BSPTree, in rect: CGRect,
                              originals: [CGWindowID: CGRect], fit: FitGate,
                              newcomers: Set<CGWindowID>) -> FitCandidate {
        if fit.keepsPreShape { return .preShape }
        let turned = judged !== tree
        let plain = writable(judged.layout(in: rect, gap: gapSize, padding: outerPadding))
        if LayoutFit.standsOn(plain, originals: originals, tolerance: 1) {
            return .candidate(judged, adopt: turned ? .root : .none)
        }
        switch judgeFit(judged, in: rect, fit: fit, newcomers: newcomers) {
        case .refused:
            return .preShape
        case let .cannotFit(drop, rest):
            let leaving = Set(drop).subtracting(newcomers)
            guard leaving.isEmpty || fit.dropsIncumbents else { return .preShape }
            passFitDrops.formUnion(Set(drop).intersection(newcomers))
            if !Self.keepsShape(rest, of: judged, dropping: drop, in: rect, gap: gapSize, padding: outerPadding) {
                rest.root.forgetSavedBoundaries()
            }
            return .candidate(rest, adopt: .root, drops: leaving)
        case let .reshaped(fitted, _):
            fitted.root.forgetSavedBoundaries()
            return .candidate(fitted, adopt: .root)
        case let .fits(fitted):
            if fitted === tree { return .candidate(tree, adopt: .none) }
            return .candidate(fitted, adopt: !turned && Self.samePins(fitted.root, tree.root) ? .ratios : .root)
        }
    }

    private func nextShape(_ tree: BSPTree, in rect: CGRect,
                           fit: FitGate) -> (tree: BSPTree, adjusted: Bool)? {
        let shaped = tree.deepClone()
        let known = knownMinimumConflicts(in: shaped, rect: rect)
        if !known.isEmpty {
            shaped.adjustForMinSizes(known, in: rect, gap: gapSize, padding: outerPadding)
        }
        let head = "layout fit: \(fit.scope) source=\(fit.source)"
        if LayoutFit.meetsEvidenceFloors(shaped, in: rect, gap: gapSize, padding: outerPadding,
                                         floor: fitFloor) {
            hyprLog(.debug, .tiling, head + " verdict=fits next=\(known.isEmpty ? "plain" : "preShaped")")
            return (shaped, !known.isEmpty)
        }
        guard nextAdjustedPassSettles(shaped, in: rect) else {
            hyprLog(.debug, .tiling, head + " — next's tree leaves an evidence floor short, the ladder decides")
            return nil
        }
        hyprLog(.debug, .tiling, head + " verdict=fits next=adjustedPass")
        return (shaped, !known.isEmpty)
    }

    private func nextAdjustedPassSettles(_ shaped: BSPTree, in rect: CGRect) -> Bool {
        let slack = LayoutFit.slack
        let refusals: [(window: HyprWindow, actual: CGSize)] =
            writable(shaped.layout(in: rect, gap: gapSize, padding: outerPadding)).compactMap { window, slot in
                let floor = fitFloor(window)
                guard floor.isEvidence,
                      floor.size.width > slot.width + slack || floor.size.height > slot.height + slack
                else { return nil }
                return (window, CGSize(width: max(floor.size.width, slot.width),
                                       height: max(floor.size.height, slot.height)))
            }
        guard !refusals.isEmpty else { return false }
        let adjusted = shaped.deepClone()
        adjusted.adjustForMinSizes(refusals, in: rect, gap: gapSize, padding: outerPadding,
                                   givingWayOnUserSet: true)
        var layouts = writable(adjusted.layout(in: rect, gap: gapSize, padding: outerPadding))
        var broken = knownMinimumConflicts(in: layouts)
        if !broken.isEmpty {
            adjusted.adjustForMinSizes(broken, in: rect, gap: gapSize, padding: outerPadding,
                                       givingWayOnUserSet: true)
            layouts = writable(adjusted.layout(in: rect, gap: gapSize, padding: outerPadding))
            broken = knownMinimumConflicts(in: layouts)
        }
        guard broken.isEmpty else { return false }
        let frames = Dictionary(layouts.map { ($0.0.windowID, $0.1) }, uniquingKeysWith: { first, _ in first })
        let tolerance = FrameSizingConfiguration().sizeOvershootTolerance
        let resolves = refusals.allSatisfy { window, actual in
            guard let frame = frames[window.windowID] else { return false }
            return actual.width <= frame.width + tolerance && actual.height <= frame.height + tolerance
        }
        return resolves && LayoutFit.meetsEvidenceFloors(adjusted, in: rect, gap: gapSize,
                                                         padding: outerPadding, floor: fitFloor)
    }

    private func withoutTurnedPins(_ tree: BSPTree, in rect: CGRect) -> BSPTree {
        guard let last = tree.lastLayoutRect,
              (last.width >= last.height) != (rect.width >= rect.height) else { return tree }
        let copy = tree.deepClone()
        copy.dropAutomaticSplitOverrides(ifTurnedTo: rect)
        return copy
    }

    @discardableResult
    private func judgeForPublish(_ tree: BSPTree, key: TilingKey, rect: CGRect,
                                 source: String, newcomers: Set<CGWindowID> = []) -> [CGWindowID] {
        guard !tree.allWindows.isEmpty else { return [] }
        let drops = !ScratchpadID.isScratchpad(key.workspace)
        let fit = FitGate(source: source, scope: Self.fitScope(key),
                          maxDepth: maxDepth(for: key), dropsIncumbents: drops)
        if nextShape(tree, in: rect, fit: fit) != nil { return [] }
        switch judgeFit(tree, in: rect, fit: fit, newcomers: newcomers) {
        case .fits:
            break
        case let .reshaped(fitted, _):
            fitted.root.forgetSavedBoundaries()
            adoptFitTree(fitted, into: tree, rect: rect)
        case let .cannotFit(drop, rest):
            guard drops else { break }
            if !Self.keepsShape(rest, of: tree, dropping: drop, in: rect, gap: gapSize, padding: outerPadding) {
                rest.root.forgetSavedBoundaries()
            }
            adoptFitTree(rest, into: tree, rect: rect)
            return drop
        case .refused:
            break
        }
        return []
    }

    private func reaskedFit(_ attempt: VerifiedAttempt, written: [[(HyprWindow, CGRect)]],
                            source: String)
        -> (tree: BSPTree, layouts: [(HyprWindow, CGRect)], drops: Set<CGWindowID>)? {
        guard !attempt.fit.keepsPreShape else { return nil }
        guard minimaBypass?.values.contains(Self.revalidationBypassBefore) != true else { return nil }
        var fit = attempt.fit
        fit.source = source
        let shaped: BSPTree
        var drops: Set<CGWindowID> = []
        switch judgeFit(attempt.judged, in: attempt.rect, fit: fit, newcomers: attempt.newcomerIDs) {
        case let .fits(fitted):
            shaped = fitted
        case let .reshaped(fitted, _):
            fitted.root.forgetSavedBoundaries()
            shaped = fitted
        case let .cannotFit(drop, rest):
            let newcomersOnly = Set(drop).isSubset(of: attempt.newcomerIDs)
            guard attempt.fit.dropsIncumbents, !(newcomersOnly && source == "reask") else { return nil }
            if !Self.keepsShape(rest, of: attempt.judged, dropping: drop, in: attempt.rect,
                                gap: gapSize, padding: outerPadding) {
                rest.root.forgetSavedBoundaries()
            }
            shaped = rest
            drops = Set(drop)
        case .refused:
            return nil
        }
        let layouts = writable(shaped.layout(in: attempt.rect, gap: gapSize, padding: outerPadding))
        guard !written.contains(where: { Self.sameFrames(layouts, $0) }) else {
            hyprLog(.debug, .tiling, "layout fit re-ask: \(attempt.fit.scope) — a layout already written, nothing new to write")
            return nil
        }
        return (shaped === attempt.judged ? shaped.deepClone() : shaped, layouts, drops)
    }

    private static func sameFrames(_ a: [(HyprWindow, CGRect)], _ b: [(HyprWindow, CGRect)]) -> Bool {
        guard a.count == b.count else { return false }
        let frames = Dictionary(b.map { ($0.0.windowID, $0.1) }, uniquingKeysWith: { first, _ in first })
        return a.allSatisfy { window, frame in
            guard let other = frames[window.windowID] else { return false }
            return abs(other.minX - frame.minX) <= 0.5 && abs(other.minY - frame.minY) <= 0.5
                && abs(other.width - frame.width) <= 0.5 && abs(other.height - frame.height) <= 0.5
        }
    }

    private static func keepsShape(_ rest: BSPTree, of tree: BSPTree, dropping dropped: [CGWindowID],
                                   in rect: CGRect, gap: CGFloat, padding: CGFloat) -> Bool {
        let before = tree.deepClone()
        for window in before.allWindows where dropped.contains(window.windowID) { before.remove(window) }
        _ = before.root.pruneEmptyNodes()
        func same(_ a: BSPNode, _ b: BSPNode) -> Bool {
            if a.window != nil || b.window != nil { return a.window === b.window && a.isLeaf && b.isLeaf }
            guard let al = a.left, let ar = a.right, let bl = b.left, let br = b.right,
                  let aRect = before.rectForNode(a, in: rect, gap: gap, padding: padding),
                  let bRect = rest.rectForNode(b, in: rect, gap: gap, padding: padding),
                  a.direction(for: aRect) == b.direction(for: bRect),
                  (a.splitOverride != nil && !a.splitOverrideIsAutomatic)
                    == (b.splitOverride != nil && !b.splitOverrideIsAutomatic) else { return false }
            return same(al, bl) && same(ar, br)
        }
        return same(before.root, rest.root)
    }

    private static func samePins(_ a: BSPNode, _ b: BSPNode) -> Bool {
        guard a.splitOverride == b.splitOverride,
              a.splitOverrideIsAutomatic == b.splitOverrideIsAutomatic,
              a.window === b.window else { return false }
        switch (a.left, a.right, b.left, b.right) {
        case (nil, nil, nil, nil): return true
        case let (al?, ar?, bl?, br?): return samePins(al, bl) && samePins(ar, br)
        default: return false
        }
    }

    private func adoptFirstRatios(_ attempt: VerifiedAttempt) {
        if let fitTree = attempt.fitTree {
            adoptFitTree(fitTree.deepClone(), into: attempt.tree, rect: attempt.rect)
            return
        }
        guard let ratios = attempt.firstRatios else { return }
        copyVerifiedRatios(from: ratios.root, to: attempt.tree.root)
    }

    private func adoptFitTree(_ fitTree: BSPTree, into tree: BSPTree, rect: CGRect) {
        tree.root = fitTree.root
        tree.lastLayoutRect = rect
    }

    private func commitGateDrops(_ drops: Set<CGWindowID>, fit: FitGate) {
        passFitDrops.formUnion(drops)
        if let workspace = fit.workspace { dropForFit(drops, workspace: workspace) }
    }

    private func copyVerifiedRatios(from source: BSPNode, to destination: BSPNode) {
        destination.splitRatio = source.splitRatio
        if let sourceLeft = source.left, let destinationLeft = destination.left {
            copyVerifiedRatios(from: sourceLeft, to: destinationLeft)
        }
        if let sourceRight = source.right, let destinationRight = destination.right {
            copyVerifiedRatios(from: sourceRight, to: destinationRight)
        }
    }

    private func applyLayout(_ layouts: [(HyprWindow, CGRect)], usableFrame: CGRect,
                             generation: UInt64,
                             poller: FrameReadbackPoller,
                             originalFrames: [CGWindowID: CGRect]? = nil) -> FrameReadbackPoller.Result {
        reconcile(poller.applyLayout(withoutFitDrops(layouts), usableFrame: usableFrame,
                                     gap: gapSize, generation: generation,
                                     originalFrames: originalFrames),
                  generation: generation)
    }

    private func applyLayoutFinal(_ layouts: [(HyprWindow, CGRect)], usableFrame: CGRect,
                                  generation: UInt64,
                                  poller: FrameReadbackPoller) -> FrameReadbackPoller.Result {
        reconcile(poller.applyFinal(withoutFitDrops(layouts), usableFrame: usableFrame,
                                    gap: gapSize, generation: generation),
                  generation: generation)
    }

    private func scaleChanges(_ originals: [CGWindowID: CGRect],
                              destination rect: CGRect) -> [CGWindowID: (from: CGFloat, to: CGFloat)] {
        guard displayManager.screens.count > 1,
              let destination = displayManager.screen(containingMostOf: rect) else { return [:] }
        let to = destination.backingScaleFactor
        var changes: [CGWindowID: (from: CGFloat, to: CGFloat)] = [:]
        for (windowID, frame) in originals {
            guard let source = displayManager.screen(containingMostOf: frame) else { continue }
            let from = source.backingScaleFactor
            if from != to { changes[windowID] = (from, to) }
        }
        return changes
    }

    private static func scale(_ factor: CGFloat) -> String {
        String(format: "%gx", Double(factor))
    }

    private func positionFirstWindowIDs(_ originals: [CGWindowID: CGRect],
                                        layouts: [(HyprWindow, CGRect)],
                                        destination rect: CGRect,
                                        phase: FrameSizingPhase = .candidate) -> Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for (window, target) in layouts {
            guard let original = originals[window.windowID],
                  !original.isSubstantiallyVisible(on: rect, threshold: 0.5) else { continue }
            let order = crossScreenWriteOrder(from: original, targetSize: target.size)
            hyprLog(.notice, .tiling, "write order: wid=\(window.windowID) \(order) "
                    + (phase == .candidate ? "" : "phase=\(phase.rawValue) ")
                    + String(format: "target=%gx%g", Double(target.width), Double(target.height)))
            if case .sizeFirst = order { continue }
            ids.insert(window.windowID)
        }
        return ids
    }

    private func restorationWriteOrder(_ originals: [(HyprWindow, CGRect)],
                                       sentTo layouts: [(HyprWindow, CGRect)],
                                       written: Set<CGWindowID>) -> CrossingWrites {
        let sent = Dictionary(layouts.map { ($0.0.windowID, $0.1) }, uniquingKeysWith: { first, _ in first })
        var writes = CrossingWrites()
        for (window, original) in originals {
            guard written.contains(window.windowID), let standing = sent[window.windowID],
                  let home = displayManager.screen(containingMostOf: original),
                  let away = displayManager.screen(containingMostOf: standing), away != home else { continue }
            writes.merge(crossingWrites([window.windowID: standing], layouts: [(window, original)],
                                        destination: displayManager.cgRect(for: home), phase: .restoration))
        }
        return writes
    }

    func crossingWrites(_ originals: [CGWindowID: CGRect], layouts: [(HyprWindow, CGRect)],
                        destination rect: CGRect,
                        phase: FrameSizingPhase = .candidate) -> CrossingWrites {
        let ids = positionFirstWindowIDs(originals, layouts: layouts, destination: rect, phase: phase)
        let sizes = crossingSizes(originals, layouts: layouts, positionFirst: ids)
        return CrossingWrites(
            positionFirst: ids,
            staging: Self.stagingOrigins(originals: Self.carried(originals, sizes),
                                         targets: layouts.filter { ids.contains($0.0.windowID) }
                                             .map { ($0.0.windowID, $0.1) },
                                         destination: rect),
            crossingSizes: sizes,
            inPlaceStaging: crossingInPlaceStagingOrigins(originals, layouts: layouts, positionFirst: ids,
                                                          destination: rect))
    }

    private func crossingSizes(_ originals: [CGWindowID: CGRect],
                               layouts: [(HyprWindow, CGRect)],
                               positionFirst: Set<CGWindowID>) -> [CGWindowID: CGSize] {
        var sizes: [CGWindowID: CGSize] = [:]
        for (window, target) in layouts {
            guard positionFirst.contains(window.windowID), let original = originals[window.windowID],
                  case .positionFirst = crossScreenWriteOrder(from: original, targetSize: target.size),
                  let size = CrossScreenWriteOrder.crossingSize(from: original.size, to: target.size)
            else { continue }
            hyprLog(.debug, .tiling, "write order: wid=\(window.windowID) shrinks first "
                    + String(format: "%gx%g -> %gx%g", Double(original.width), Double(original.height),
                             Double(size.width), Double(size.height)))
            sizes[window.windowID] = size
        }
        return sizes
    }

    static func carried(_ originals: [CGWindowID: CGRect],
                        _ sizes: [CGWindowID: CGSize]) -> [CGWindowID: CGRect] {
        originals.reduce(into: [:]) { result, entry in
            result[entry.key] = sizes[entry.key].map { CGRect(origin: entry.value.origin, size: $0) }
                ?? entry.value
        }
    }

    private func crossingInPlaceStagingOrigins(_ originals: [CGWindowID: CGRect],
                                               layouts: [(HyprWindow, CGRect)],
                                               positionFirst: Set<CGWindowID>,
                                               destination rect: CGRect) -> [CGWindowID: CGPoint] {
        var origins: [CGWindowID: CGPoint] = [:]
        for (window, target) in layouts {
            guard !positionFirst.contains(window.windowID), let original = originals[window.windowID],
                  !original.isSubstantiallyVisible(on: rect, threshold: 0.5),
                  let source = writeOrderSource(for: original),
                  case .sizeFirst = crossScreenWriteOrder(from: original, targetSize: target.size),
                  let order = inPlaceWriteOrder(from: original, targetSize: target.size) else { continue }
            let staged = CrossScreenWriteOrder.sourceStagingOrigin(from: original, targetSize: target.size,
                                                                   source: source.usableFrame)
            guard staged != original.origin else { continue }
            hyprLog(.debug, .tiling, "write order: wid=\(window.windowID) \(order) crossing "
                    + String(format: "target=%gx%g via=(%g,%g)", Double(target.width),
                             Double(target.height), Double(staged.x), Double(staged.y)))
            origins[window.windowID] = staged
        }
        return origins
    }

    private func inPlaceStagingOrigins(_ originals: [CGWindowID: CGRect],
                                       layouts: [(HyprWindow, CGRect)],
                                       destination rect: CGRect) -> [CGWindowID: CGPoint] {
        var origins: [CGWindowID: CGPoint] = [:]
        for (window, target) in layouts {
            guard let original = originals[window.windowID],
                  original.isSubstantiallyVisible(on: rect, threshold: 0.5),
                  original.width <= rect.width, original.height <= rect.height,
                  let order = inPlaceWriteOrder(from: original, targetSize: target.size) else { continue }
            let staged = Self.stagingOrigins(originals: originals,
                                             targets: [(window.windowID, target)],
                                             destination: rect)[window.windowID] ?? target.origin
            hyprLog(.debug, .tiling, "write order: wid=\(window.windowID) \(order) "
                    + String(format: "target=%gx%g via=(%g,%g)", Double(target.width),
                             Double(target.height), Double(staged.x), Double(staged.y)))
            origins[window.windowID] = staged
        }
        return origins
    }

    static func firstReadWindowIDs(originals: [CGWindowID: CGRect],
                                   targets: [(CGWindowID, CGRect)],
                                   screens: [CGRect]) -> Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for (windowID, target) in targets {
            guard let original = originals[windowID],
                  let holder = screens.first(where: { $0.contains(original.origin) }),
                  target.width <= holder.width, target.height <= holder.height else { continue }
            ids.insert(windowID)
        }
        return ids
    }

    static func stagingOrigins(originals: [CGWindowID: CGRect],
                               targets: [(CGWindowID, CGRect)],
                               destination: CGRect) -> [CGWindowID: CGPoint] {
        func pulledIn(_ origin: CGFloat, length: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
            max(lower, min(origin, upper - length))
        }
        var origins: [CGWindowID: CGPoint] = [:]
        for (windowID, target) in targets {
            guard let original = originals[windowID] else { continue }
            let staged = CGPoint(
                x: pulledIn(target.minX, length: original.width,
                            min: destination.minX, max: destination.maxX),
                y: pulledIn(target.minY, length: original.height,
                            min: destination.minY, max: destination.maxY))
            if staged != target.origin { origins[windowID] = staged }
        }
        return origins
    }

    private func crossScreenWriteOrder(from original: CGRect,
                                       targetSize: CGSize) -> CrossScreenWriteOrder {
        .decide(from: original, targetSize: targetSize, source: writeOrderSource(for: original),
                sizeSlack: FrameSizingConfiguration().sizeTolerance)
    }

    private func inPlaceWriteOrder(from original: CGRect,
                                   targetSize: CGSize) -> CrossScreenWriteOrder? {
        .decideInPlace(from: original, targetSize: targetSize, source: writeOrderSource(for: original),
                       sizeSlack: FrameSizingConfiguration().sizeTolerance)
    }

    private func writeOrderSource(for original: CGRect) -> CrossScreenWriteOrder.Source? {
        displayManager.screen(containingMostOf: original).map { screen in
            CrossScreenWriteOrder.Source(name: screen.localizedName,
                                         fullFrame: displayManager.cgFullRect(for: screen),
                                         usableFrame: displayManager.cgRect(for: screen))
        }
    }

    private func reconcile(_ result: FrameReadbackPoller.Result,
                           generation: UInt64) -> FrameReadbackPoller.Result {
        for obs in result.observations {
            if minSizes.recordObserved(obs.window, target: obs.target, actual: obs.actual,
                                       widthConflict: obs.widthConflict,
                                       heightConflict: obs.heightConflict,
                                       phase: result.progress.phase,
                                       sharedWithApp: !obs.positionFirst) {
                observedMinimumGeneration[obs.window.windowID] = generation
                logDeclaredVersusEnforced(obs)
                logFloorFromUnchangedSize(obs, phase: result.progress.phase)
            }
        }
        for fixed in result.fixedSizes {
            minSizes.recordFixedSize(fixed.window, axis: fixed.axis, length: fixed.length,
                                     target: fixed.target, proven: fixed.proven)
        }
        for (window, size) in result.accepted {
            logDeclaredFloorNotEnforced(window, actual: size)
            logStaleFloor(window, accepted: size)
            if minimaBypass?[window.windowID] != nil {
                minSizes.adoptOwnEvidence(window, accepted: size)
            }
            minSizes.lowerIfAccepted(window, actual: size)
        }
        return result
    }

    private func logStaleFloor(_ window: HyprWindow, accepted: CGSize) {
        guard minimaBypass?[window.windowID] == Self.revalidationBypassBefore,
              let entry = minSizes.entry(for: window.windowID),
              entry.provenance == .observed || entry.provenance == .appHint else { return }
        let delta = TilingConfig.lowerMinSizeAcceptedDeltaPx
        guard accepted.width < entry.size.width - delta || accepted.height < entry.size.height - delta else { return }
        hyprLog(.notice, .tiling, "learned floor was stale: wid=\(window.windowID)"
                + " floor=\(Self.sizeText(entry.size))/\(entry.provenance.rawValue) took=\(Self.sizeText(accepted))"
                + " — lowered to what it took")
    }

    private func logDeclaredVersusEnforced(_ obs: FrameReadbackPoller.Observation) {
        let declared = DeclaredSizeLimits.read(obs.window.windowID)
        let verdict = DeclaredSizeLimits.verdict(declared: declared, enforced: obs.actual,
                                                 widthRefused: obs.widthConflict,
                                                 heightRefused: obs.heightConflict)
        hyprLog(.notice, .tiling, "declared vs enforced: wid=\(obs.window.windowID)"
                + " bundle=\(obs.window.bundleID ?? "none")"
                + " declared=\(declared.map { DeclaredSizeLimits.text($0.min) } ?? "none")"
                + " enforced=\(Self.sizeText(obs.actual)) verdict=\(verdict.rawValue)")
    }

    private func logFloorFromUnchangedSize(_ obs: FrameReadbackPoller.Observation,
                                           phase: FrameSizingPhase) {
        guard let before = obs.preWriteSize else { return }
        let kept = FrameReadbackPoller.keptPreWriteAxes(before: before, actual: obs.actual,
                                                        widthConflict: obs.widthConflict,
                                                        heightConflict: obs.heightConflict)
        guard kept.width || kept.height else { return }
        let server = WindowStacking.bounds(of: obs.window.windowID)
        hyprLog(.notice, .tiling, "floor from an unchanged size: wid=\(obs.window.windowID)"
                + " bundle=\(obs.window.bundleID ?? "none") phase=\(phase.rawValue)"
                + " positionFirst=\(obs.positionFirst)"
                + " axis=\(FrameReadbackPoller.axis(width: kept.width, height: kept.height))"
                + " target=\(Self.sizeText(obs.target)) read=\(Self.sizeText(obs.actual))"
                + " before=\(Self.sizeText(before))"
                + " floor=\(minSizes.entry(for: obs.window.windowID).map { Self.sizeText($0.size) } ?? "none")"
                + " server=\(server.map { Self.sizeText($0.size) } ?? "none")"
                + " — the readback is the size it had before the write")
    }

    private func logDeclaredFloorNotEnforced(_ window: HyprWindow, actual: CGSize) {
        guard let declared = DeclaredSizeLimits.read(window.windowID),
              declared.min.width > actual.width + 1 || declared.min.height > actual.height + 1,
              declaredFloorReported[window.windowID] != declared.min else { return }
        declaredFloorReported[window.windowID] = declared.min
        hyprLog(.notice, .tiling, "declared floor not enforced: wid=\(window.windowID)"
                + " bundle=\(window.bundleID ?? "none")"
                + " declared=\(DeclaredSizeLimits.text(declared.min)) actual=\(Self.sizeText(actual))")
    }

    func watchDeclaredLimits(_ window: HyprWindow, readAtAssign: DeclaredSizeLimits?) {
        let assignedAt = ProcessInfo.processInfo.systemUptime
        declaredLimitsAssignedAt[window.windowID] = assignedAt
        guard DeclaredSizeLimits.isEmpty(readAtAssign) else { return }
        rereadDeclaredLimits(window.windowID, bundle: window.bundleID ?? "none",
                             assignedAt: assignedAt, step: 0)
    }

    private func rereadDeclaredLimits(_ windowID: CGWindowID, bundle: String,
                                      assignedAt: TimeInterval, step: Int) {
        let delays = Self.declaredLimitsRereadMilliseconds
        let after = delays[step]
        let wait = after - (step == 0 ? 0 : delays[step - 1])
        scheduleDeclaredLimitsRead(Double(wait) / 1000) { [weak self] in
            guard let self, self.declaredLimitsAssignedAt[windowID] == assignedAt else { return }
            let read = DeclaredSizeLimits.read(windowID)
            if let read, !DeclaredSizeLimits.isEmpty(read) {
                hyprLog(.notice, .tiling, "declared limits arrived: wid=\(windowID) bundle=\(bundle)"
                        + " after=\(after)ms \(read.logText)")
            } else if step + 1 == delays.count {
                hyprLog(.notice, .tiling, "declared limits never arrived: wid=\(windowID) bundle=\(bundle)"
                        + " after=\(after)ms last=\(read?.logText ?? "none")")
            } else {
                self.rereadDeclaredLimits(windowID, bundle: bundle, assignedAt: assignedAt, step: step + 1)
            }
        }
    }

    private func logDeclaredLimitsAtFirstPass(_ window: HyprWindow) {
        guard declaredFirstPassLogged.insert(window.windowID).inserted else { return }
        let age = declaredLimitsAssignedAt[window.windowID].map {
            String(Int(((ProcessInfo.processInfo.systemUptime - $0) * 1000).rounded()))
        } ?? "unknown"
        hyprLog(.notice, .tiling, "declared limits at first pass: wid=\(window.windowID)"
                + " bundle=\(window.bundleID ?? "none") age=\(age)ms"
                + " \(DeclaredSizeLimits.read(window.windowID)?.logText ?? "none")")
    }

    private func overflowingWindows(in layouts: [(HyprWindow, CGRect)]) -> [HyprWindow] {
        layouts.compactMap { window, frame in
            let minSize = minimumSize(for: window)
            if minSize.width > frame.width + TilingConfig.frameToleranceXPx || minSize.height > frame.height + TilingConfig.frameToleranceXPx {
                return window
            }
            return nil
        }
    }

    private func layoutCanAccommodateKnownMinimums(_ tree: BSPTree, rect: CGRect) -> Bool {
        let initial = tree.layout(in: rect, gap: gapSize, padding: outerPadding)
        let conflicts = initial.compactMap { window, frame -> (window: HyprWindow, actual: CGSize)? in
            let minSize = minimumSize(for: window)
            if minSize.width > frame.width + TilingConfig.frameToleranceXPx || minSize.height > frame.height + TilingConfig.frameToleranceXPx {
                return (window: window, actual: minSize)
            }
            return nil
        }

        guard !conflicts.isEmpty else { return true }

        tree.adjustForMinSizes(conflicts, in: rect, gap: gapSize, padding: outerPadding)
        let adjusted = tree.layout(in: rect, gap: gapSize, padding: outerPadding)
        return overflowingWindows(in: adjusted).isEmpty
    }

    @discardableResult
    private func smartInsertFitting(_ window: HyprWindow, into tree: BSPTree,
                                    maxDepth: Int, rect: CGRect,
                                    skippingTenants: Set<CGWindowID> = [],
                                    splitting target: CGWindowID? = nil) -> Bool {
        logDeclaredLimitsAtFirstPass(window)
        return layoutEngine.smartInsertFitting(window, into: tree, maxDepth: maxDepth,
                                        rect: rect, skippingTenants: skippingTenants,
                                        preferringTenant: target,
                                        minimumSize: minimumSize(for:))
    }

    private func splitTarget(in tree: BSPTree) -> CGWindowID? {
        guard let id = splitTargetSource(),
              tree.allWindows.contains(where: { $0.windowID == id }) else { return nil }
        return id
    }

    private func fixedLengthRefuses(_ fixed: FixedSize, _ window: HyprWindow, tree: BSPTree,
                                    maxDepth: Int, rect: CGRect,
                                    splitting target: CGWindowID?) -> Bool {
        let probe = tree.deepClone()
        guard smartInsertFitting(window, into: probe, maxDepth: maxDepth, rect: rect,
                                 splitting: target),
              let slot = probe.layout(in: rect, gap: gapSize, padding: outerPadding)
                .first(where: { $0.0.windowID == window.windowID })?.1 else { return true }
        let length = fixed.axis == .width ? slot.width : slot.height
        return length > fixed.length + TilingConfig.frameToleranceXPx
    }

    private func fittingLeaf(for window: HyprWindow?, in tree: BSPTree,
                             maxDepth: Int, rect: CGRect,
                             noting: ((LayoutEngine.SlotRefusal) -> Void)? = nil) -> BSPNode? {
        layoutEngine.fittingLeaf(for: window, in: tree, maxDepth: maxDepth,
                                 rect: rect, minimumSize: minimumSize(for:), noting: noting)
    }

    private struct TileMembershipResult {
        let key: TilingKey
        let tree: BSPTree
        let rect: CGRect
        let insertedWindows: [HyprWindow]
        var refusedWindows: [HyprWindow] = []
    }

    private func insertionOrder(_ a: HyprWindow, _ b: HyprWindow,
                                frames: [CGWindowID: CGRect], workspace: Int) -> Bool {
        let aIncumbent = admittedWindowIDs[workspace]?.contains(a.windowID) ?? false
        let bIncumbent = admittedWindowIDs[workspace]?.contains(b.windowID) ?? false
        if aIncumbent != bIncumbent { return aIncumbent }
        let fa = frames[a.windowID] ?? .zero
        let fb = frames[b.windowID] ?? .zero
        if fa.origin.x != fb.origin.x { return fa.origin.x < fb.origin.x }
        if fa.origin.y != fb.origin.y { return fa.origin.y < fb.origin.y }
        return a.windowID < b.windowID
    }

    private func updateTreeMembership(_ windows: [HyprWindow],
                                      onWorkspace workspace: Int,
                                      screen: NSScreen, candidate: BSPTree? = nil) -> TileMembershipResult {
        primeMinimumSizes(windows)
        let key = TilingKey(workspace: workspace, screen: screen)
        let t = candidate ?? tree(for: key)
        let rect = layoutRect(for: key, screen: screen)

        t.dropAutomaticSplitOverrides(ifTurnedTo: rect)

        let heldOut = heldOutForFit(windows, workspace: workspace)
        if !heldOut.isEmpty {
            hyprLog(.debug, .tiling, "retile: ws\(workspace) leaves out \(heldOut.sorted())"
                    + " — dropped for fit, floating at the next turn")
        }
        let tileWindows = windows.filter { !$0.isFloating && !heldOut.contains($0.windowID) }
        Self.adoptRecreatedWindows(in: t, from: tileWindows)
        let treeWindows = t.allWindows
        let currentIDs = Set(tileWindows.map { $0.windowID })
        let treeIDs = Set(treeWindows.map { $0.windowID })

        var removed = 0
        for w in treeWindows where !currentIDs.contains(w.windowID) && !heldWindowIDs.contains(w.windowID) {
            t.remove(w)
            removed += 1
        }

        t.root.pruneEmptyNodes()

        var toInsert = tileWindows.filter { !treeIDs.contains($0.windowID) }

        if removed > 0 || !toInsert.isEmpty { t.root.resetSplitRatios() }

        if toInsert.count > 1 {
            let frames = Dictionary(uniqueKeysWithValues: toInsert.map { ($0.windowID, $0.frame ?? .zero) })
            toInsert.sort { insertionOrder($0, $1, frames: frames, workspace: workspace) }
        }

        var insertedWindows: [HyprWindow] = []
        var refusedWindows: [HyprWindow] = []
        var pending = toInsert
        var target = splitTarget(in: t)
        while !pending.isEmpty {
            if let index = pending.firstIndex(where: { w in
                restoreRememberedSlot(for: w, in: t, key: key, rect: rect,
                                      maxDepth: maxDepth(for: screen))
            }) {
                insertedWindows.append(pending.remove(at: index))
                continue
            }
            let w = pending.removeFirst()
            slotMemory.removeValue(forKey: w.windowID)
            if let fixed = minSizes.fixedSize(for: w),
               fixedLengthRefuses(fixed, w, tree: t, maxDepth: maxDepth(for: screen), rect: rect,
                                  splitting: target) {
                refusedWindows.append(w)
                hyprLog(.notice, .tiling, "no fitting tile slot: wid=\(w.windowID) ws\(workspace)"
                        + " keeps its \(fixed.axis.rawValue) at \(String(format: "%g", Double(fixed.length)))"
                        + " — staying in place")
                continue
            }
            let insert = {
                self.smartInsertFitting(w, into: t, maxDepth: self.maxDepth(for: screen), rect: rect,
                                        splitting: target)
            }
            let fits = minimaBypass?[w.windowID] == nil ? withoutMinimaBypass(insert) : insert()
            if fits {
                insertedWindows.append(w)
                if let focused = target {
                    let split = Self.sibling(of: w, in: t)
                    if split == focused {
                        hyprLog(.debug, .tiling, "split focused tile: wid=\(w.windowID) beside \(focused)")
                    } else {
                        hyprLog(.debug, .tiling, "focused tile \(focused) passed over: wid=\(w.windowID)"
                                + " split \(split.map(String.init) ?? "another tile")")
                    }
                    target = w.windowID
                }
            } else {
                refusedWindows.append(w)
                hyprLog(.notice, .tiling, "no fitting tile slot: wid=\(w.windowID) ws\(workspace) — staying in place")
            }
        }

        if !insertedWindows.isEmpty { t.root.resetSplitRatios() }
        t.root.applySavedRatios()

        return TileMembershipResult(key: key, tree: t, rect: rect,
                                    insertedWindows: insertedWindows,
                                    refusedWindows: refusedWindows)
    }

    @discardableResult
    func tileWindows(_ windows: [HyprWindow], onWorkspace workspace: Int, screen: NSScreen,
                     alsoRestoringWithin extraReach: CGRect? = nil) -> AdmissionResult {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        let generation = beginLayoutGeneration()
        let live = trees[TilingKey(workspace: workspace, screen: screen)]
        let candidate = live?.deepClone() ?? BSPTree()
        let incumbents = admittedWindowIDs[workspace, default: []]
        let m = updateTreeMembership(windows, onWorkspace: workspace, screen: screen, candidate: candidate)
        let key = m.key
        let t = m.tree
        let rect = m.rect
        if let live, !Set(live.allWindows.map(\.windowID)).isSubset(of: t.allWindows.map(\.windowID)) {
            ledger.noteVacated(key)
        }

        let refusedIncumbents = Set(m.refusedWindows.map(\.windowID)).intersection(incumbents)
        if let id = refusedIncumbents.min(), layoutGeneration == generation {
            let ids = Set(windows.filter { !$0.isFloating }.map(\.windowID))
            let inserted = Set(m.insertedWindows.map(\.windowID)).subtracting(incumbents)
            ledger.mark(key, windowIDs: ids, insertedIDs: inserted, restored: false)
            return admissionResult(.degraded(candidateReason: .noFittingSlot(id),
                                              restorationReason: nil, restorationAttempted: false,
                                              actualFrames: [:], progress: FrameSizingProgressReport()),
                                   workspace: workspace, screen: screen, key: key,
                                   generation: generation, inserted: inserted,
                                   refused: Set(m.refusedWindows.map(\.windowID)).subtracting(incumbents))
        }
        let reach = m.insertedWindows.compactMap { newcomerOriginSource($0.windowID) }
            .reduce(extraReach) { union, rect in union.map { $0.union(rect) } ?? rect }
        let arrivals = Set(m.insertedWindows.map(\.windowID)).subtracting(incumbents)
        let (outcome, fitDrops) = collectingFitDrops {
            applyTrackedLayout(t, in: rect, generation: generation, key: key,
                               inserted: m.insertedWindows.map(\.windowID).filter { !incumbents.contains($0) },
                               restorationUsableFrame: reach.map { restorationRect(for: rect).union($0) },
                               fitDropsIncumbents: !ScratchpadID.isScratchpad(workspace),
                               topologyRecoveryMaxDepth: admissionTopologyRecovery
                                   && live == nil && incumbents.isEmpty
                                   && m.insertedWindows.count
                                      == windows.filter { !$0.isFloating }.count
                                   ? maxDepth(for: screen) : nil)
        }
        let dropped = fitDrops.subtracting(arrivals)
        let keptTimeout = keepsTimedOutAdmission ? Self.timeoutWithoutRollback(outcome) : nil
        if publishes(outcome) || keptTimeout != nil, layoutGeneration == generation {
            publish(candidate, over: live, key: key)
            admit(candidate.allWindows.map(\.windowID), toWorkspace: workspace)
            if let keptTimeout {
                hyprLog(.notice, .tiling, "admission kept unverified: ws\(workspace) ids=["
                        + candidate.allWindows.map { String($0.windowID) }.joined(separator: ", ")
                        + "] reason=\(keptTimeout) — tiled, key marked unverified")
            }
        }
        retryDrops?.formUnion(dropped)
        let heldHere = heldWindowIDs.intersection(t.allWindows.map(\.windowID))
        if !heldHere.isEmpty {
            heldByKey[key, default: []].formUnion(heldHere)
            hyprLog(.notice, .tiling, "retile: ws\(workspace) holds \(heldHere.sorted()) — leaves kept, no frame written")
        }

        for (key, t) in trees where key.workspace == workspace {
            if !t.allWindows.isEmpty { continue }
            if TilingKey(workspace: workspace, screen: screen) != key {
                dropTree(key)
            }
        }

        return admissionResult(outcome, workspace: workspace, screen: screen, key: key,
                               generation: generation,
                               inserted: Set(m.insertedWindows.map(\.windowID)).subtracting(incumbents),
                               refused: Set(m.refusedWindows.map(\.windowID)).subtracting(incumbents)
                                   .union(fitDrops.intersection(arrivals)),
                               dropped: dropped, fitRefused: fitDrops.intersection(arrivals))
    }

    private static func timeoutWithoutRollback(_ outcome: LayoutApplicationOutcome) -> FrameSizingFailure? {
        guard case let .degraded(reason, _, _, _, progress) = outcome,
              progress.keptWithoutRollback else { return nil }
        return reason
    }

    private static func wroteEveryTarget(_ progress: FrameSizingAttempt.Progress) -> Bool {
        progress.phase != .capture && !progress.targetIDs.isEmpty
            && progress.targetIDs.allSatisfy(progress.writesCompleted.contains)
    }

    private func admissionResult(_ outcome: LayoutApplicationOutcome,
                                 workspace: Int, screen: NSScreen, key: TilingKey,
                                 generation: UInt64,
                                 inserted: Set<CGWindowID>,
                                 refused: Set<CGWindowID>,
                                 dropped: Set<CGWindowID> = [],
                                 fitRefused: Set<CGWindowID> = []) -> AdmissionResult {
        let published = Set(trees[key]?.allWindows.map(\.windowID) ?? [])
        var failure: FrameSizingFailure?
        var restored: Set<CGWindowID> = []
        switch outcome {
        case .accepted:
            break
        case let .rejectedRestored(reason, _, progress):
            failure = reason
            restored = Set(progress.restoration?.targetIDs ?? [])
        case let .degraded(candidateReason, _, _, _, _):
            failure = candidateReason
        }
        let vacated = ledger.isVacated(key) && !published.isEmpty
        return AdmissionResult(workspace: workspace, screen: screen, generation: generation,
                               insertedIDs: inserted, publishedIDs: published,
                               failure: failure, restoredIDs: restored, refusedIDs: refused,
                               vacated: vacated, droppedIDs: dropped, fitRefusedIDs: fitRefused)
    }

    @discardableResult
    func retryAdmission(_ windows: [HyprWindow], onWorkspace workspace: Int, screen: NSScreen,
                        bypassingMinimaBefore bypass: [CGWindowID: UInt64],
                        refusingImpossibleArrangements: Bool = false,
                        keepingUnverifiedOnTimeout: Bool = false,
                        restorationReach: CGRect? = nil) -> AdmissionResult {
        let outer = retryDrops
        retryDrops = []
        var result = retryPasses(windows, onWorkspace: workspace, screen: screen,
                                 bypassingMinimaBefore: bypass,
                                 refusingImpossibleArrangements: refusingImpossibleArrangements,
                                 keepingUnverifiedOnTimeout: keepingUnverifiedOnTimeout,
                                 restorationReach: restorationReach)
        result.droppedIDs.formUnion(retryDrops ?? [])
        retryDrops = outer.map { $0.union(result.droppedIDs) }
        return result
    }

    private func retryPasses(_ windows: [HyprWindow], onWorkspace workspace: Int, screen: NSScreen,
                             bypassingMinimaBefore bypass: [CGWindowID: UInt64],
                             refusingImpossibleArrangements: Bool,
                             keepingUnverifiedOnTimeout: Bool,
                             restorationReach: CGRect?) -> AdmissionResult {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        let previous = minimaBypass
        let previousTopologyRecovery = admissionTopologyRecovery
        let previousKeep = keepsTimedOutAdmission
        minimaBypass = bypass
        admissionTopologyRecovery = refusingImpossibleArrangements
        keepsTimedOutAdmission = keepingUnverifiedOnTimeout
        defer {
            minimaBypass = previous
            admissionTopologyRecovery = previousTopologyRecovery
            keepsTimedOutAdmission = previousKeep
        }
        let key = TilingKey(workspace: workspace, screen: screen)
        var orderFrames: [CGWindowID: CGRect] = [:]
        func judged() -> [HyprWindow] {
            let published = Set(trees[key]?.allWindows.map(\.windowID) ?? [])
            let members = windows.filter {
                !$0.isFloating && (published.contains($0.windowID) || bypass[$0.windowID] != nil)
            }
            for window in members where orderFrames[window.windowID] == nil {
                orderFrames[window.windowID] = window.frame ?? .zero
            }
            return members.sorted { insertionOrder($0, $1, frames: orderFrames, workspace: workspace) }
        }
        func newcomers() -> Set<CGWindowID> {
            Set(bypass.keys).subtracting(trees[key]?.allWindows.map(\.windowID) ?? [])
        }
        if refusingImpossibleArrangements {
            let members = judged()
            if !fitWindows(members, onWorkspace: workspace, screen: screen) {
                if let dropped = newcomersToRefuse(members, newcomers: newcomers(),
                                                   onWorkspace: workspace, screen: screen) {
                    return admitAllBut(dropped, of: windows, onWorkspace: workspace, screen: screen,
                                       alsoRestoringWithin: restorationReach)
                }
                return structuralRefusal(Set(bypass.keys), workspace: workspace, screen: screen)
            }
        }
        var learnedFitPasses = 0
        while true {
            let before = minimumSizes(of: windows)
            let result = tileWindows(windows, onWorkspace: workspace, screen: screen,
                                     alsoRestoringWithin: restorationReach)
            guard refusingImpossibleArrangements, let failure = result.failure,
                  !failure.isTimeout, failure != .superseded,
                  !result.failedInsertedIDs.isEmpty else { return result }
            let members = judged()
            guard fitWindows(members, onWorkspace: workspace, screen: screen) else {
                guard let dropped = newcomersToRefuse(members, newcomers: newcomers(),
                                                      onWorkspace: workspace, screen: screen)
                else { return result }
                return admitAllBut(dropped, of: windows, onWorkspace: workspace, screen: screen,
                                   alsoRestoringWithin: restorationReach)
            }
            let learned = members.contains { minimumSize(for: $0) != before[$0.windowID] }
            guard learned, learnedFitPasses < Self.learnedFitPasses, passBudgetLeft else { return result }
            learnedFitPasses += 1
            hyprLog(.notice, .tiling, "admission retry tries the slot the learned minima fit: ws\(workspace)"
                    + " ids=[" + newcomers().sorted().map(String.init).joined(separator: ", ") + "]"
                    + " cause=\(failure) pass=\(learnedFitPasses) of \(Self.learnedFitPasses)")
        }
    }

    private static let learnedFitPasses = 2

    private func minimumSizes(of windows: [HyprWindow]) -> [CGWindowID: CGSize] {
        Dictionary(windows.map { ($0.windowID, minimumSize(for: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    private func newcomersToRefuse(_ judged: [HyprWindow], newcomers: Set<CGWindowID>,
                                   onWorkspace workspace: Int, screen: NSScreen) -> Set<CGWindowID>? {
        NewcomerRefusal.choose(judged, newcomers: newcomers,
                               minimumSize: { minimumSize(for: $0) },
                               fits: { fitWindows($0, onWorkspace: workspace, screen: screen) })
    }

    private func admitAllBut(_ dropped: Set<CGWindowID>, of windows: [HyprWindow],
                             onWorkspace workspace: Int, screen: NSScreen,
                             alsoRestoringWithin restorationReach: CGRect?) -> AdmissionResult {
        hyprLog(.notice, .tiling, "admission retry tiles what fits: refused=["
                + dropped.sorted().map(String.init).joined(separator: ", ") + "] ws\(workspace)"
                + " — the known minima do not fit them beside the rest")
        let result = tileWindows(windows.filter { !dropped.contains($0.windowID) },
                                 onWorkspace: workspace, screen: screen,
                                 alsoRestoringWithin: restorationReach)
        return AdmissionResult(workspace: result.workspace, screen: result.screen,
                               generation: result.generation,
                               insertedIDs: result.insertedIDs, publishedIDs: result.publishedIDs,
                               failure: result.failure, restoredIDs: result.restoredIDs,
                               refusedIDs: result.refusedIDs.union(dropped))
    }

    private func structuralRefusal(_ newcomers: Set<CGWindowID>,
                                   workspace: Int, screen: NSScreen) -> AdmissionResult {
        let key = TilingKey(workspace: workspace, screen: screen)
        let published = Set(trees[key]?.allWindows.map(\.windowID) ?? [])
        let refused = newcomers.subtracting(published)
        hyprLog(.notice, .tiling, "admission retry refused pre-write: ids="
                + "[" + refused.sorted().map(String.init).joined(separator: ", ") + "]"
                + " ws\(workspace) — the known minima do not fit the usable frame")
        return AdmissionResult(workspace: workspace, screen: screen,
                               generation: layoutGeneration,
                               insertedIDs: [], publishedIDs: published,
                               failure: refused.min().map { FrameSizingFailure.noFittingSlot($0) },
                               restoredIDs: [], refusedIDs: refused)
    }

    @discardableResult
    func tileScratchpad(_ windows: [HyprWindow], id: ScratchpadID, screen: NSScreen,
                        in rect: CGRect) -> [HyprWindow] {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        let generation = beginLayoutGeneration()
        primeMinimumSizes(windows)
        let key = TilingKey(workspace: id.workspace, screen: screen)
        let live = trees[key]
        let t = live?.deepClone() ?? BSPTree()

        let currentIDs = Set(windows.map { $0.windowID })
        let treeWindows = t.allWindows
        let treeIDs = Set(treeWindows.map { $0.windowID })

        for w in treeWindows where !currentIDs.contains(w.windowID) && !heldWindowIDs.contains(w.windowID) {
            t.remove(w)
        }
        t.root.pruneEmptyNodes()
        t.root.resetSplitRatios()

        var rejects: [HyprWindow] = []
        for w in windows where !treeIDs.contains(w.windowID) {
            if !smartInsertFitting(w, into: t, maxDepth: maxDepth(for: screen), rect: rect) {
                hyprLog(.notice, .tiling, "scratchpad tile: no fitting slot for '\(w.title ?? "?")' (\(w.windowID)) — stays floating")
                rejects.append(w)
            }
        }

        t.root.resetSplitRatios()
        t.root.applySavedRatios()

        scratchpadRegions[key] = rect
        let outcome = applyTrackedLayout(t, in: rect, generation: generation, key: key,
                                         restorationUsableFrame: displayManager.cgRect(for: screen),
                                         fitSource: "scratchpad")
        if publishes(outcome), layoutGeneration == generation {
            publish(t, over: live, key: key)
            for other in trees.keys where other.workspace == key.workspace && other != key {
                dropTree(other)
                scratchpadRegions.removeValue(forKey: other)
            }
        }
        return rejects
    }

    private func layoutRect(for key: TilingKey, screen: NSScreen) -> CGRect {
        if ScratchpadID.isScratchpad(key.workspace), let region = scratchpadRegions[key] {
            return region
        }
        return Self.insetBottom(Self.tilingRect(displayManager.cgRect(for: screen), outerPadding: outerPadding,
                                                padding: outerPaddingPerMonitor[screen.localizedName]),
                                by: workspaceBottomInsets[key.workspace])
    }

    private func restorationRect(for rect: CGRect) -> CGRect {
        guard let screen = displayManager.screens.first(where: {
            Self.tilingRect(displayManager.cgRect(for: $0), outerPadding: outerPadding,
                            padding: outerPaddingPerMonitor[$0.localizedName]) == rect
        }) else { return rect }
        return rect.union(displayManager.cgRect(for: screen))
    }

    func scratchpadTileRects(id: ScratchpadID, screen: NSScreen, in rect: CGRect) -> [CGWindowID: CGRect] {
        let key = TilingKey(workspace: id.workspace, screen: screen)
        guard let t = trees[key] else { return [:] }
        var out: [CGWindowID: CGRect] = [:]
        for (window, frame) in t.layout(in: rect, gap: gapSize, padding: outerPadding) {
            out[window.windowID] = frame
        }
        return out
    }

    func seedTree(_ windows: [HyprWindow], onWorkspace workspace: Int, screen: NSScreen) -> [(HyprWindow, CGRect)] {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        _ = beginLayoutGeneration()
        let m = updateTreeMembership(windows, onWorkspace: workspace, screen: screen)
        return m.tree.layout(in: m.rect, gap: gapSize, padding: outerPadding)
    }

    func intendedTileRects() -> [CGWindowID: CGRect] {
        var out: [CGWindowID: CGRect] = [:]
        var sourceTree: [CGWindowID: String] = [:]
        for (key, t) in trees {
            if ledger.isUnverified(key) {
                hyprLog(.debug, .tiling, "intendedRects: tree ws\(key.workspace) sid=\(key.screenID) unverified — omitted (\(t.allWindows.count) windows)")
                continue
            }
            guard let screen = displayManager.screens.first(where: {
                TilingKey(workspace: key.workspace, screen: $0) == key
            }) else {
                hyprLog(.notice, .tiling, "intendedRects: tree ws\(key.workspace) sid=\(key.screenID) matches NO current screen — skipped (\(t.allWindows.count) windows)")
                continue
            }
            let rect = layoutRect(for: key, screen: screen)
            hyprLog(.debug, .tiling, "intendedRects: tree ws\(key.workspace) sid=\(key.screenID) -> '\(screen.localizedName)' rect=\(rect) (\(t.allWindows.count) windows)")
            for (window, frame) in t.layout(in: rect, gap: gapSize, padding: outerPadding) {
                let tag = "ws\(key.workspace)@\(screen.localizedName)"
                if let prev = sourceTree[window.windowID] {
                    hyprLog(.notice, .tiling, "intendedRects: DUP windowID \(window.windowID) '\(window.title ?? "?")' in both [\(prev)] and [\(tag)] — \(tag) wins rect=\(frame)")
                }
                sourceTree[window.windowID] = tag
                out[window.windowID] = frame
            }
        }
        return out
    }

    func intendedRect(for windowID: CGWindowID, onWorkspace workspace: Int,
                      screen: NSScreen) -> CGRect? {
        guard let t = trees[TilingKey(workspace: workspace, screen: screen)] else { return nil }
        return t.layout(in: layoutRect(for: TilingKey(workspace: workspace, screen: screen), screen: screen), gap: gapSize, padding: outerPadding)
            .first { $0.0.windowID == windowID }?.1
    }

    func removeWindow(_ window: HyprWindow, fromWorkspace workspace: Int) {
        admittedWindowIDs[workspace]?.remove(window.windowID)
        forgetHeld(window.windowID)
        slotMemory.removeValue(forKey: window.windowID)
        for (key, t) in trees where key.workspace == workspace {
            if t.contains(window) {
                let generation = beginLayoutGeneration()
                t.remove(window)
                t.root.pruneEmptyNodes()
                t.root.resetSplitRatios()
                ledger.noteVacated(key)
                if let screen = displayManager.screens.first(where: {
                    TilingKey(workspace: workspace, screen: $0) == key
                }) {
                    _ = retile(key: key, screen: screen, generation: generation, fitSource: "removal")
                }
                return
            }
        }
    }

    @discardableResult
    func dropMisassignedMembers(workspaceFor: (CGWindowID) -> Int?) -> [CGWindowID] {
        var dropped: [CGWindowID] = []
        for (key, t) in trees where !ScratchpadID.isScratchpad(key.workspace) {
            let stale = t.allWindows.filter {
                guard let assigned = workspaceFor($0.windowID) else { return false }
                return assigned != key.workspace
            }
            guard !stale.isEmpty else { continue }
            beginLayoutGeneration()
            for w in stale {
                hyprLog(.notice, .tiling, "dropped stale tree member: wid=\(w.windowID) from ws\(key.workspace) sid=\(key.screenID), assigned to ws\(workspaceFor(w.windowID).map(String.init) ?? "?")")
                t.remove(w)
                admittedWindowIDs[key.workspace]?.remove(w.windowID)
                forgetHeld(w.windowID)
                slotMemory.removeValue(forKey: w.windowID)
                if maximized[key] == w.windowID { maximized.removeValue(forKey: key) }
                dropped.append(w.windowID)
            }
            t.root.pruneEmptyNodes()
            t.root.resetSplitRatios()
            ledger.noteVacated(key)
        }
        return dropped
    }

    enum MaximizeResult: Equatable {
        case maximized
        case alreadyFills
        case refused
    }

    func maximize(_ window: HyprWindow, onWorkspace workspace: Int, screen: NSScreen) -> MaximizeResult {
        let key = TilingKey(workspace: workspace, screen: screen)
        guard let t = trees[key], t.contains(window) else { return .refused }
        guard t.allWindows.count > 1 else { return .alreadyFills }
        if maximized[key] != nil { endMaximize(onWorkspace: workspace, screen: screen) }
        let generation = beginLayoutGeneration()
        guard fillsRect(window, rect: layoutRect(for: key, screen: screen), generation: generation,
                        key: key) else {
            hyprLog(.notice, .tiling, "maximize refused: \(window.windowID) ws\(workspace)")
            return .refused
        }
        maximized[key] = window.windowID
        hyprLog(.notice, .tiling, "maximized: \(window.windowID) ws\(workspace)")
        return .maximized
    }

    @discardableResult
    func endMaximize(onWorkspace workspace: Int, screen: NSScreen) -> Bool {
        let key = TilingKey(workspace: workspace, screen: screen)
        guard let id = maximized.removeValue(forKey: key) else { return false }
        hyprLog(.notice, .tiling, "maximize ended: \(id) ws\(workspace)")
        if let t = trees[key] {
            _ = applyTrackedLayout(t, in: layoutRect(for: key, screen: screen),
                                   generation: beginLayoutGeneration(), key: key, fitSource: "maximizeEnd")
        }
        return true
    }

    func endAllMaximized() {
        for key in Array(maximized.keys) {
            guard let screen = displayManager.screens.first(where: {
                TilingKey(workspace: key.workspace, screen: $0) == key
            }) else {
                maximized.removeValue(forKey: key)
                continue
            }
            endMaximize(onWorkspace: key.workspace, screen: screen)
        }
    }

    func maximizeLocation(involving id: CGWindowID) -> (workspace: Int, screen: NSScreen)? {
        for (key, maximizedID) in maximized {
            guard maximizedID == id || trees[key]?.allWindows.contains(where: { $0.windowID == id }) == true,
                  let screen = displayManager.screens.first(where: {
                      TilingKey(workspace: key.workspace, screen: $0) == key
                  }) else { continue }
            return (key.workspace, screen)
        }
        return nil
    }

    private func noteMaximizeChange(_ key: TilingKey, isOn: Bool) {
        let screen = displayManager.screens.first { TilingKey(workspace: key.workspace, screen: $0) == key }
        onMaximizeChanged(key.workspace, screen, isOn)
    }

    var maximizedWorkspaces: Set<Int> { Set(maximized.keys.map(\.workspace)) }

    func maximizedWindowID(onWorkspace workspace: Int) -> CGWindowID? {
        maximized.first { $0.key.workspace == workspace }?.value
    }

    func maximizedWindowID(onWorkspace workspace: Int, screen: NSScreen) -> CGWindowID? {
        maximized[TilingKey(workspace: workspace, screen: screen)]
    }

    func isMaximized(_ id: CGWindowID) -> Bool {
        maximized.values.contains(id)
    }

    func isCoveredByMaximized(_ id: CGWindowID) -> Bool {
        guard !maximized.isEmpty else { return false }
        return maximized.contains { key, maximizedID in
            maximizedID != id && trees[key]?.allWindows.contains { $0.windowID == id } == true
        }
    }

    func fullFrame(onWorkspace workspace: Int, screen: NSScreen) -> CGRect {
        let rect = layoutRect(for: TilingKey(workspace: workspace, screen: screen), screen: screen)
        return rect.insetBy(dx: outerPadding, dy: outerPadding)
    }

    func maximizedOffTarget(liveFrame: (CGWindowID) -> CGRect?) -> [(workspace: Int, screen: NSScreen)] {
        var out: [(workspace: Int, screen: NSScreen)] = []
        for (key, id) in maximized {
            guard let screen = displayManager.screens.first(where: {
                TilingKey(workspace: key.workspace, screen: $0) == key
            }), let live = liveFrame(id) else { continue }
            let target = fullFrame(onWorkspace: key.workspace, screen: screen)
            if abs(live.minX - target.minX) > TiledDriftMonitor.positionTolerance
                || abs(live.minY - target.minY) > TiledDriftMonitor.positionTolerance
                || abs(live.width - target.width) > TiledDriftMonitor.sizeTolerance
                || abs(live.height - target.height) > TiledDriftMonitor.sizeTolerance {
                out.append((key.workspace, screen))
            }
        }
        return out
    }

    private func maximizedIDForPass(key: TilingKey, tree: BSPTree,
                                    newcomers: Set<CGWindowID>) -> CGWindowID? {
        guard let id = maximized[key] else { return nil }
        let members = tree.allWindows.map(\.windowID)
        guard members.contains(id), members.count > 1, newcomers.isEmpty else {
            hyprLog(.notice, .tiling, "maximize ended: \(id) ws\(key.workspace) — tree changed")
            maximized.removeValue(forKey: key)
            return nil
        }
        return id
    }

    private func fillsRect(_ window: HyprWindow, rect: CGRect, generation: UInt64, key: TilingKey) -> Bool {
        let solo = BSPTree()
        guard solo.insert(window) else { return false }
        if case .accepted = applyVerifiedLayout(solo, in: rect, generation: generation,
                                                fitSource: "maximizeFill", fitScope: Self.fitScope(key),
                                                keepsPreShape: true) {
            return true
        }
        return false
    }

    private func retile(key: TilingKey, screen: NSScreen,
                        generation suppliedGeneration: UInt64? = nil,
                        keepsPreShape: Bool = false,
                        fitSource: String = "tile") -> LayoutApplicationOutcome {
        let t = tree(for: key)
        primeMinimumSizes(t.allWindows)
        let rect = layoutRect(for: key, screen: screen)
        let generation = suppliedGeneration ?? beginLayoutGeneration()

        t.root.resetSplitRatios()

        return applyTrackedLayout(t, in: rect, generation: generation, key: key,
                                  fitSource: fitSource, keepsPreShape: keepsPreShape)
    }

    private enum SwapFit {
        case fits
        case revalidatable([CGWindowID: UInt64])
        case refused
    }

    private struct SwapSide {
        let window: HyprWindow
        let key: TilingKey
        let screen: NSScreen
        let tree: BSPTree
    }

    private func swapSide(_ window: HyprWindow, workspace: Int, screen: NSScreen) -> SwapSide {
        let key = TilingKey(workspace: workspace, screen: screen)
        return SwapSide(window: window, key: key, screen: screen, tree: tree(for: key))
    }

    private func swapTrees(_ a: SwapSide, _ b: SwapSide) -> [SwapSide] {
        a.tree === b.tree ? [a] : [a, b]
    }

    private func exchangeLeaves(_ a: SwapSide, _ b: SwapSide) {
        guard let nodeA = a.tree.root.find(a.window), let nodeB = b.tree.root.find(b.window) else { return }
        nodeA.window = b.window
        nodeB.window = a.window
    }

    private func swapFit(_ a: SwapSide, _ b: SwapSide) -> SwapFit {
        let sides = swapTrees(a, b)
        for side in sides { primeMinimumSizes(side.tree.allWindows) }
        guard a.tree.contains(a.window) && b.tree.contains(b.window) else { return .refused }

        let snapshots = sides.map { $0.tree.snapshot() }
        defer { for (side, snapshot) in zip(sides, snapshots) { side.tree.restore(snapshot) } }

        func trial() -> Bool {
            for (side, snapshot) in zip(sides, snapshots) { side.tree.restore(snapshot) }
            exchangeLeaves(a, b)
            return sides.allSatisfy { side in
                side.tree.root.clearUserSetRatios()
                side.tree.root.resetSplitRatios()
                return layoutCanAccommodateKnownMinimums(side.tree, rect: layoutRect(for: side.key, screen: side.screen))
            }
        }
        if trial() { return .fits }

        var bypass: [CGWindowID: UInt64] = [:]
        for side in sides {
            bypass.merge(revalidationBypass(incoming: [a.window.windowID, b.window.windowID], key: side.key)) { $1 }
        }
        return withMinimaBypass(bypass, trial) ? .revalidatable(bypass) : .refused
    }

    func canSwapWindows(_ a: HyprWindow, _ b: HyprWindow,
                        onWorkspace workspace: Int, screen: NSScreen) -> Bool {
        canSwapWindows(a, onWorkspace: workspace, screen: screen,
                       with: b, onWorkspace: workspace, screen: screen)
    }

    func canSwapWindows(_ a: HyprWindow, onWorkspace workspaceA: Int, screen screenA: NSScreen,
                        with b: HyprWindow, onWorkspace workspaceB: Int, screen screenB: NSScreen) -> Bool {
        let fit = swapFit(swapSide(a, workspace: workspaceA, screen: screenA),
                          swapSide(b, workspace: workspaceB, screen: screenB))
        if case .refused = fit { return false }
        return true
    }

    @discardableResult
    func swapWindows(_ a: HyprWindow, _ b: HyprWindow, onWorkspace workspace: Int, screen: NSScreen) -> Bool {
        if case .accepted = swapWindowsOutcome(a, b, onWorkspace: workspace, screen: screen) { return true }
        return false
    }

    func swapWindowsOutcome(_ a: HyprWindow, _ b: HyprWindow, onWorkspace workspace: Int,
                            screen: NSScreen) -> LayoutApplicationOutcome? {
        swapWindowsOutcome(a, onWorkspace: workspace, screen: screen,
                           with: b, onWorkspace: workspace, screen: screen)
    }

    @discardableResult
    func swapWindows(_ a: HyprWindow, onWorkspace workspaceA: Int, screen screenA: NSScreen,
                     with b: HyprWindow, onWorkspace workspaceB: Int, screen screenB: NSScreen) -> Bool {
        if case .accepted = swapWindowsOutcome(a, onWorkspace: workspaceA, screen: screenA,
                                               with: b, onWorkspace: workspaceB, screen: screenB) {
            return true
        }
        return false
    }

    func swapWindowsOutcome(_ a: HyprWindow, onWorkspace workspaceA: Int, screen screenA: NSScreen,
                            with b: HyprWindow, onWorkspace workspaceB: Int,
                            screen screenB: NSScreen) -> LayoutApplicationOutcome? {
        let sideA = swapSide(a, workspace: workspaceA, screen: screenA)
        let sideB = swapSide(b, workspace: workspaceB, screen: screenB)
        let fit = swapFit(sideA, sideB)
        if case .refused = fit { return nil }
        return performSwap(sideA, sideB, fit: fit)
    }

    private func performSwap(_ a: SwapSide, _ b: SwapSide, fit: SwapFit) -> LayoutApplicationOutcome? {
        let held = heldWindowIDsSource()
        for window in [a.window, b.window] where held.contains(window.windowID)
            || isInNativeFullScreen(window) == nil {
            hyprLog(.notice, .tiling, "swap: \(window.windowID) did not answer — nothing moved")
            return .degraded(candidateReason: .readFailed(window.windowID, .cannotComplete),
                             restorationReason: nil, restorationAttempted: false,
                             actualFrames: [:], progress: FrameSizingProgressReport())
        }
        let sides = swapTrees(a, b)
        let before = sides.reduce(into: [CGWindowID: CGRect]()) { out, side in
            for (window, frame) in side.tree.layout(in: layoutRect(for: side.key, screen: side.screen),
                                                    gap: gapSize, padding: outerPadding) {
                out[window.windowID] = frame
            }
        }

        let snapshots = sides.map { $0.tree.snapshot() }
        exchangeLeaves(a, b)
        for side in sides { side.tree.root.clearUserSetRatios() }
        let reach: CGRect? = sides.count == 1 ? nil : sides
            .map { restorationRect(for: layoutRect(for: $0.key, screen: $0.screen)) }
            .reduce(CGRect.null) { $0.union($1) }
        var endedMaximize: [TilingKey: CGWindowID] = [:]
        if sides.count > 1 {
            for side in sides {
                guard let id = maximized.removeValue(forKey: side.key) else { continue }
                endedMaximize[side.key] = id
                hyprLog(.notice, .tiling, "maximize ended: \(id) ws\(side.key.workspace) — swap across screens")
            }
        }
        let announce = onTeleportWillWrite
        if let announce {
            announce(plannedSwapMoves(sides, before: before))
            onTeleportWillWrite = nil
        }
        defer { if announce != nil { onTeleportWillWrite = announce } }
        let generation = beginLayoutGeneration()
        var accepted: LayoutApplicationOutcome?
        for (index, side) in sides.enumerated() {
            let rect = layoutRect(for: side.key, screen: side.screen)
            let apply = {
                self.applyTrackedLayout(side.tree, in: rect, generation: generation, key: side.key,
                                        restorationUsableFrame: reach,
                                        fitSource: "swap", keepsPreShape: true)
            }
            let outcome: LayoutApplicationOutcome
            switch fit {
            case .fits:
                outcome = apply()
            case let .revalidatable(bypass):
                outcome = withMinimaBypass(bypass, apply)
            case .refused:
                return nil
            }
            switch outcome {
            case .accepted:
                accepted = outcome
            case .rejectedRestored, .degraded:
                guard layoutGeneration == generation else { return outcome }
                hyprLog(.debug, .lifecycle, "swap frame application failed — restoring tree")
                for (side, snapshot) in zip(sides, snapshots) { side.tree.restore(snapshot) }
                for (key, id) in endedMaximize { maximized[key] = id }
                if index > 0 {
                    let again = beginLayoutGeneration()
                    for side in sides {
                        _ = applyTrackedLayout(side.tree, in: layoutRect(for: side.key, screen: side.screen),
                                               generation: again, key: side.key, restorationUsableFrame: reach,
                                               fitSource: "swapUndo", keepsPreShape: true)
                    }
                }
                return outcome
            }
        }
        if sides.count > 1 {
            admit([a.window.windowID], toWorkspace: b.key.workspace)
            admit([b.window.windowID], toWorkspace: a.key.workspace)
            hyprLog(.notice, .tiling, "swap across screens: \(a.window.windowID)→ws\(b.key.workspace) "
                    + "\(b.window.windowID)→ws\(a.key.workspace)")
        }
        return accepted
    }

    private func plannedSwapMoves(_ sides: [SwapSide], before: [CGWindowID: CGRect]) -> [TeleportMove] {
        let held = heldWindowIDsSource()
        var originals: [CGWindowID: CGRect] = [:]
        var targets: [(CGWindowID, CGRect)] = []
        for side in sides {
            let rect = layoutRect(for: side.key, screen: side.screen)
            let candidate = side.tree.deepClone()
            let known = knownMinimumConflicts(in: candidate, rect: rect)
            if !known.isEmpty {
                candidate.adjustForMinSizes(known, in: rect, gap: gapSize, padding: outerPadding)
            }
            for (window, frame) in candidate.layout(in: rect, gap: gapSize, padding: outerPadding)
            where !held.contains(window.windowID) {
                targets.append((window.windowID, frame))
                originals[window.windowID] = windowServerFrame(window.windowID) ?? before[window.windowID]
            }
        }
        return TeleportPlanner.moves(originals: originals, targets: targets)
    }

    @discardableResult
    func toggleSplit(_ window: HyprWindow, onWorkspace workspace: Int,
                     screen: NSScreen) -> LayoutApplicationOutcome {
        let key = TilingKey(workspace: workspace, screen: screen)
        let t = tree(for: key)
        let rect = layoutRect(for: key, screen: screen)
        let snapshot = t.snapshot()
        let generation = beginLayoutGeneration()
        t.toggleSplit(for: window, in: rect, gap: gapSize, padding: outerPadding)
        let outcome = retile(key: key, screen: screen, generation: generation,
                             keepsPreShape: true, fitSource: "toggleSplit")
        if case .accepted = outcome { return outcome }
        if layoutGeneration == generation { t.restore(snapshot) }
        return outcome
    }

    @discardableResult
    func resizeInDirection(_ window: HyprWindow, direction: Direction,
                           onWorkspace workspace: Int, screen: NSScreen) -> LayoutApplicationOutcome? {
        let key = TilingKey(workspace: workspace, screen: screen)
        let t = tree(for: key)
        let rect = layoutRect(for: key, screen: screen)

        guard let leaf = t.root.find(window) else { return nil }
        let snapshot = t.snapshot()
        let generation = beginLayoutGeneration()

        let axis: SplitDirection = (direction == .left || direction == .right) ? .horizontal : .vertical
        let positive = (direction == .right || direction == .down)

        var node = leaf
        var didResize = false
        while let parent = node.parent {
            guard let parentRect = t.rectForNode(parent, in: rect, gap: gapSize, padding: outerPadding) else {
                node = parent
                continue
            }
            guard parent.direction(for: parentRect) == axis else {
                node = parent
                continue
            }

            let delta: CGFloat = positive ? TilingConfig.resizeStep : -TilingConfig.resizeStep
            let newRatio = min(max(parent.splitRatio + delta, TilingConfig.minRatio), TilingConfig.maxRatio)
            guard newRatio != parent.splitRatio else { break }
            parent.splitRatio = newRatio
            parent.userSetRatio = true
            didResize = true
            hyprLog(.debug, .tiling, "resizeDirection \(direction): ratio → \(String(format: "%.2f", newRatio))")
            break
        }

        guard didResize else { return nil }
        let outcome = retile(key: key, screen: screen, generation: generation,
                             keepsPreShape: true, fitSource: "resize")
        if case .accepted = outcome { return outcome }
        if layoutGeneration == generation { t.restore(snapshot) }
        return outcome
    }

    func admissionOutlook(_ window: HyprWindow, onWorkspace workspace: Int,
                          screen: NSScreen) -> AdmissionOutlook {
        let key = TilingKey(workspace: workspace, screen: screen)
        let t = tree(for: key)
        if t.root.isEmpty {
            logOutlook([], incoming: window.windowID, workspace: workspace, verdict: "fits")
            return .fits
        }
        var toPrime = t.allWindows
        toPrime.append(window)
        primeMinimumSizes(toPrime)
        let rect = layoutRect(for: key, screen: screen)
        let depth = maxDepth(for: screen)

        var honoured: [FitRefusal] = []
        if fittingLeaf(for: window, in: t, maxDepth: depth, rect: rect,
                       noting: { honoured.append(self.refusal($0, incoming: window)) }) != nil {
            logOutlook([], incoming: window.windowID, workspace: workspace, verdict: "fits")
            return .fits
        }

        var bypassed: [FitRefusal] = []
        let found: BSPNode? = withRevalidationBypass(incoming: [window.windowID], key: key) {
            fittingLeaf(for: window, in: t, maxDepth: depth, rect: rect,
                        noting: { bypassed.append(self.refusal($0, incoming: window)) })
        }
        if found != nil {
            logOutlook(honoured, incoming: window.windowID, workspace: workspace, verdict: "revalidatable")
            return .revalidatable(honoured)
        }
        logOutlook(bypassed, incoming: window.windowID, workspace: workspace, verdict: "refused")
        return .refused(bypassed)
    }

    private func refusal(_ slot: LayoutEngine.SlotRefusal, incoming: HyprWindow) -> FitRefusal {
        var source = FitRefusal.Source.structural
        if !slot.depthExhausted {
            var provenances: [MinSizeProvenance] = []
            if slot.incomingMinimum != .zero {
                provenances.append(minSizes.entry(for: incoming.windowID)?.provenance ?? .seeded)
            }
            if slot.tenantMinimum != .zero, let tenant = slot.tenantID {
                provenances.append(minSizes.entry(for: tenant)?.provenance ?? .seeded)
            }
            if provenances.contains(.observed) {
                source = .learned
            } else if provenances.contains(.appHint) {
                source = .appHint
            } else if provenances.contains(.seeded) {
                source = .seeded
            }
        }
        return FitRefusal(incoming: incoming.windowID, tenant: slot.tenantID, slot: slot.slot,
                          incomingMinimum: slot.incomingMinimum, tenantMinimum: slot.tenantMinimum,
                          axis: slot.axis, source: source)
    }

    private func logOutlook(_ refusals: [FitRefusal], incoming: CGWindowID,
                            workspace: Int, verdict: String) {
        for r in refusals {
            hyprLog(.notice, .tiling, "fit refusal: incoming=\(r.incoming) ws\(workspace)"
                    + " tenant=\(r.tenant.map(String.init) ?? "none") slot=\(Self.sizeText(r.slot))"
                    + " needIncoming=\(Self.sizeText(r.incomingMinimum))"
                    + " needTenant=\(Self.sizeText(r.tenantMinimum))"
                    + " axis=\(r.axis) source=\(r.source.rawValue)")
        }
        hyprLog(.notice, .tiling, "fit outlook: incoming=\(incoming) ws\(workspace)"
                + " verdict=\(verdict) refusals=\(refusals.count)")
    }

    private static func sizeText(_ size: CGSize) -> String {
        String(format: "%gx%g", Double(size.width), Double(size.height))
    }

    private func withRevalidationBypass<T>(incoming: Set<CGWindowID>, key: TilingKey,
                                           _ body: () -> T) -> T {
        withMinimaBypass(revalidationBypass(incoming: incoming, key: key), body)
    }

    var heldWindowIDsSource: () -> Set<CGWindowID> = { [] }

    var isInNativeFullScreen: (HyprWindow) -> Bool? = { _ in false }

    var splitTargetSource: () -> CGWindowID? = { nil }

    var newcomerOriginSource: (CGWindowID) -> CGRect? = { _ in nil }

    private var passHeldIDs: Set<CGWindowID>?
    private var passKeepsPreShape = false

    var isKeepingPreShape: Bool { passKeepsPreShape }

    func keepingPreShape<T>(_ body: () -> T) -> T {
        let previous = passKeepsPreShape
        passKeepsPreShape = true
        defer { passKeepsPreShape = previous }
        return body()
    }

    private var passRetesting = false

    private func retesting<T>(_ body: () -> T) -> T {
        let previous = passRetesting
        passRetesting = true
        defer { passRetesting = previous }
        return body()
    }
    private var maximized: [TilingKey: CGWindowID] = [:] {
        didSet {
            for key in oldValue.keys where maximized[key] == nil { noteMaximizeChange(key, isOn: false) }
            for key in maximized.keys where oldValue[key] == nil { noteMaximizeChange(key, isOn: true) }
        }
    }
    var onMaximizeChanged: (_ workspace: Int, _ screen: NSScreen?, _ isOn: Bool) -> Void = { _, _, _ in }
    var onTeleportWillWrite: (([TeleportMove]) -> Void)?
    var windowServerFrame: (CGWindowID) -> CGRect? = { _ in nil }
    private var passMaximizedID: CGWindowID?
    private var heldWindowIDs: Set<CGWindowID> { passHeldIDs ?? [] }
    private var passFullScreenIDs: Set<CGWindowID> = []

    private func passHold(for windows: [HyprWindow]) -> Set<CGWindowID> {
        heldWindowIDsSource().subtracting(windows.map(\.windowID))
    }

    private var heldByKey: [TilingKey: Set<CGWindowID>] = [:]

    func releaseHeldWindows(readable: Set<CGWindowID>) -> Set<CGWindowID> {
        var released: Set<CGWindowID> = []
        for (key, held) in heldByKey {
            let back = held.intersection(readable)
            guard !back.isEmpty else { continue }
            released.formUnion(back)
            let rest = held.subtracting(back)
            if rest.isEmpty { heldByKey.removeValue(forKey: key) } else { heldByKey[key] = rest }
        }
        return released
    }

    func heldMembers(onWorkspace workspace: Int) -> Set<CGWindowID> {
        heldByKey.filter { $0.key.workspace == workspace }.values.reduce(into: []) { $0.formUnion($1) }
    }

    private func forgetHeld(_ windowID: CGWindowID) {
        for (key, held) in heldByKey where held.contains(windowID) {
            let rest = held.subtracting([windowID])
            if rest.isEmpty { heldByKey.removeValue(forKey: key) } else { heldByKey[key] = rest }
        }
    }

    private var unwrittenWindowIDs: Set<CGWindowID> {
        let unwritten = heldWindowIDs.union(passFullScreenIDs)
        guard let passMaximizedID else { return unwritten }
        return unwritten.union([passMaximizedID])
    }

    private func writable(_ layouts: [(HyprWindow, CGRect)]) -> [(HyprWindow, CGRect)] {
        let kept = unwrittenWindowIDs.isEmpty ? layouts : layouts.filter { !unwrittenWindowIDs.contains($0.0.windowID) }
        return withoutFitDrops(kept)
    }

    private func withoutFitDrops(_ layouts: [(HyprWindow, CGRect)]) -> [(HyprWindow, CGRect)] {
        guard !passFitDrops.isEmpty else { return layouts }
        let caught = layouts.filter { passFitDrops.contains($0.0.windowID) }.map(\.0.windowID)
        guard !caught.isEmpty else { return layouts }
        hyprLog(.fault, .tiling, "layout write of a fit drop refused: ids=\(caught.sorted())"
                + " — dropped for fit this pass, yet a layout still held them")
        assertionFailure("layout holds a window dropped for fit: \(caught.sorted())")
        return layouts.filter { !passFitDrops.contains($0.0.windowID) }
    }

    private struct SlotMemory {
        let key: TilingKey
        let besideIDs: Set<CGWindowID>
        let wasLeft: Bool
        let direction: SplitDirection?
        let directionIsAutomatic: Bool
        let ratio: CGFloat
        let userSet: Bool

        func naming(_ new: CGWindowID, insteadOf old: CGWindowID) -> SlotMemory {
            SlotMemory(key: key, besideIDs: besideIDs.subtracting([old]).union([new]), wasLeft: wasLeft,
                       direction: direction, directionIsAutomatic: directionIsAutomatic,
                       ratio: ratio, userSet: userSet)
        }
    }

    private var slotMemory: [CGWindowID: SlotMemory] = [:]

    private func rememberSlot(of window: HyprWindow, in tree: BSPTree, key: TilingKey) {
        slotMemory.removeValue(forKey: window.windowID)
        guard let node = tree.root.find(window), let parent = node.parent else { return }
        let wasLeft = parent.left === node
        guard let sibling = wasLeft ? parent.right : parent.left else { return }
        let besideIDs = Set(sibling.allWindows().map(\.windowID))
        guard !besideIDs.isEmpty else { return }
        slotMemory[window.windowID] = SlotMemory(key: key, besideIDs: besideIDs, wasLeft: wasLeft,
                                                 direction: parent.splitOverride,
                                                 directionIsAutomatic: parent.splitOverrideIsAutomatic,
                                                 ratio: parent.splitRatio, userSet: parent.userSetRatio)
    }

    func forgetRememberedSlot(_ windowID: CGWindowID) {
        FrameSuspects.shared.forget(windowID: windowID)
        guard slotMemory.removeValue(forKey: windowID) != nil else { return }
        hyprLog(.debug, .tiling, "slot forgotten: \(windowID) reopened after a close")
    }

    private func restoreRememberedSlot(for window: HyprWindow, in tree: BSPTree,
                                       key: TilingKey, rect: CGRect, maxDepth: Int) -> Bool {
        guard let memory = slotMemory[window.windowID] else { return false }
        guard memory.key == key else {
            slotMemory.removeValue(forKey: window.windowID)
            return false
        }
        guard let target = tree.node(holdingExactly: memory.besideIDs) else { return false }
        slotMemory.removeValue(forKey: window.windowID)
        guard let deepest = target.allLeavesRightToLeft().map(\.depth).max(), deepest < maxDepth,
              let targetRect = tree.rectForNode(target, in: rect, gap: gapSize, padding: outerPadding)
        else { return false }
        let direction = memory.direction ?? target.direction(for: targetRect)
        let tenantMinimum = target.allWindows().map { minimumSize(for: $0) }.reduce(CGSize.zero) {
            CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
        }
        guard layoutEngine.pairFit(tenantMinimum, minimumSize(for: window),
                                   in: targetRect, dir: direction).fits else { return false }
        tree.insert(window, beside: target, onLeft: memory.wasLeft, direction: direction,
                    automatic: memory.direction == nil || memory.directionIsAutomatic,
                    ratio: memory.ratio, userSet: memory.userSet)
        hyprLog(.notice, .tiling, "slot restored: \(window.windowID) back beside "
                + "\(memory.besideIDs.sorted()) on ws\(key.workspace)")
        return true
    }

    private func withMinimaBypass<T>(_ bypass: [CGWindowID: UInt64],
                                     _ body: () -> T) -> T {
        let previous = minimaBypass
        minimaBypass = bypass
        defer { minimaBypass = previous }
        return body()
    }

    private func withoutMinimaBypass<T>(_ body: () -> T) -> T {
        let previous = minimaBypass
        minimaBypass = nil
        defer { minimaBypass = previous }
        return body()
    }

    private func revalidationBypass(incoming: Set<CGWindowID>, key: TilingKey) -> [CGWindowID: UInt64] {
        var bypass: [CGWindowID: UInt64] = [:]
        for id in incoming { bypass[id] = Self.revalidationBypassBefore }
        for window in trees[key]?.allWindows ?? [] {
            bypass[window.windowID] = Self.revalidationBypassBefore
        }
        return bypass
    }

    @discardableResult
    func revalidateAdmission(_ windows: [HyprWindow], incoming: Set<CGWindowID>,
                             onWorkspace workspace: Int, screen: NSScreen,
                             restorationReach: CGRect? = nil) -> AdmissionResult {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        let key = TilingKey(workspace: workspace, screen: screen)
        let bypass = revalidationBypass(incoming: incoming, key: key)
        hyprLog(.notice, .tiling, "minima revalidation attempt: ws\(workspace)"
                + " incoming=[\(incoming.sorted().map(String.init).joined(separator: ", "))]"
                + " bypassing=[\(bypass.keys.sorted().map(String.init).joined(separator: ", "))]")
        return retesting {
            retryAdmission(windows, onWorkspace: workspace, screen: screen,
                           bypassingMinimaBefore: bypass,
                           restorationReach: restorationReach)
        }
    }

    func prepareSoleWindowTransfer(_ window: HyprWindow, sourceWindows: [HyprWindow],
                                   fromWorkspace sourceWorkspace: Int,
                                   toWorkspace workspace: Int, screen: NSScreen,
                                   restorationReach: CGRect)
        -> SoleWindowTransferResult {
        let generation = beginLayoutGeneration()
        let captured = readbackPoller.captureFrames(sourceWindows, generation: generation)
        guard case .accepted = captured.verdict,
              captured.actualFrames.count == sourceWindows.count,
              let moverOriginal = captured.actualFrames[window.windowID] else {
            return .refusedRestored(captured.verdict.failure ?? .windowUnavailable(window.windowID))
        }
        let candidate = BSPTree()
        primeMinimumSizes([window])
        let key = TilingKey(workspace: workspace, screen: screen)
        let outcome: LayoutApplicationOutcome? = withRevalidationBypass(
            incoming: [window.windowID], key: key
        ) {
            guard smartInsertFitting(window, into: candidate, maxDepth: maxDepth(for: screen),
                                     rect: layoutRect(for: key, screen: screen)) else { return nil }
            return applyVerifiedLayout(
                candidate, in: layoutRect(for: key, screen: screen), generation: generation,
                originalFrames: [window.windowID: moverOriginal],
                restorationUsableFrame: restorationReach, keepsPreShape: true)
        }
        guard let outcome else { return .refusedRestored(.noFittingSlot(window.windowID)) }
        switch outcome {
        case .accepted where layoutGeneration == generation:
            return .prepared(PreparedSoleWindowTransfer(
                generation: generation, workspace: workspace, screen: screen,
                candidate: candidate, originals: captured.actualFrames, windows: sourceWindows,
                restorationReach: restorationReach))
        case let .rejectedRestored(reason, _, _):
            return .refusedRestored(reason)
        case let .degraded(reason, _, _, _, progress):
            if !progress.possiblyWritten.isEmpty {
                markWorkspaceGeometryUnverified(
                    sourceWorkspace, screen: screen,
                    windowIDs: Set(sourceWindows.map(\.windowID)))
            }
            return .degraded(reason)
        case .accepted:
            markWorkspaceGeometryUnverified(
                sourceWorkspace, screen: screen,
                windowIDs: Set(sourceWindows.map(\.windowID)))
            return .degraded(.superseded)
        }
    }

    func markWorkspaceGeometryUnverified(_ workspace: Int, screen: NSScreen,
                                         windowIDs: Set<CGWindowID>) {
        let key = TilingKey(workspace: workspace, screen: screen)
        ledger.mark(key, windowIDs: windowIDs, insertedIDs: [], restored: false)
    }

    func commitPreparedSoleWindowTransfer(_ prepared: PreparedSoleWindowTransfer) -> Bool {
        guard layoutGeneration == prepared.generation else { return false }
        let key = TilingKey(workspace: prepared.workspace, screen: prepared.screen)
        guard trees[key]?.allWindows.isEmpty ?? true else { return false }
        trees[key] = prepared.candidate
        admittedWindowIDs[prepared.workspace] = []
        admit(prepared.candidate.allWindows.map(\.windowID), toWorkspace: prepared.workspace)
        clearLayoutMarks(key)
        return true
    }

    func parkPreparedSourceWindows(_ prepared: PreparedSoleWindowTransfer,
                                   excluding windowID: CGWindowID, at position: CGPoint,
                                   displayFrames: [CGRect]) -> SoleWindowParkingResult {
        guard layoutGeneration == prepared.generation else { return .degraded(.superseded) }
        let windows = prepared.windows.filter { $0.windowID != windowID }
        let byID = Dictionary(windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let isCurrent = { [weak self] in self?.layoutGeneration == prepared.generation }
        let attempt = ParkAttempt(io: frameSizingIOFactory(byID) { [weak self] in self?.layoutGeneration ?? .max },
                                  isCurrent: isCurrent)
        return attempt.run(windowIDs: windows.map(\.windowID), originals: prepared.originals,
                           at: position, displayFrames: displayFrames)
    }

    func capturedFrame(for windowID: CGWindowID,
                       in prepared: PreparedSoleWindowTransfer) -> CGRect? {
        prepared.originals[windowID]
    }

    func restorePreparedSoleWindowTransfer(_ prepared: PreparedSoleWindowTransfer)
        -> SoleWindowTransferRestoration {
        guard layoutGeneration == prepared.generation else { return .degraded(.superseded) }
        let layouts = prepared.windows.compactMap { window in
            prepared.originals[window.windowID].map { (window, $0) }
        }
        let result = readbackPoller.applyRestoration(
            layouts, usableFrame: prepared.restorationReach,
            gap: gapSize, generation: prepared.generation)
        if case .accepted = result.verdict { return .restored }
        return .degraded(result.verdict.failure ?? .attemptsExhausted)
    }

    func removeWindowMembershipOnly(_ window: HyprWindow, fromWorkspace workspace: Int) {
        admittedWindowIDs[workspace]?.remove(window.windowID)
        forgetHeld(window.windowID)
        for (key, tree) in trees where key.workspace == workspace && tree.contains(window) {
            tree.remove(window)
            tree.root.pruneEmptyNodes()
            tree.root.resetSplitRatios()
            ledger.noteVacated(key)
            if tree.allWindows.isEmpty {
                dropTree(key)
            }
        }
    }

    func canFitWindows(_ windows: [HyprWindow], onWorkspace workspace: Int, screen: NSScreen) -> Bool {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        return withoutMinimaBypass { fitWindows(windows, onWorkspace: workspace, screen: screen) }
    }

    func projectedAdmissionOutlook(_ windows: [HyprWindow], incoming: Set<CGWindowID>,
                                   onWorkspace workspace: Int, screen: NSScreen) -> AdmissionOutlook {
        let previousHold = passHeldIDs
        passHeldIDs = passHold(for: windows)
        defer { passHeldIDs = previousHold }
        if canFitWindows(windows, onWorkspace: workspace, screen: screen) { return .fits }
        let key = TilingKey(workspace: workspace, screen: screen)
        let bypassed = withRevalidationBypass(incoming: incoming, key: key) {
            fitWindows(windows, onWorkspace: workspace, screen: screen)
        }
        return bypassed ? .revalidatable([]) : .refused([])
    }

    private func fitWindows(_ windows: [HyprWindow], onWorkspace workspace: Int, screen: NSScreen) -> Bool {
        let ids = Set(windows.map(\.windowID))
        guard ids.count == windows.count else { return false }
        let key = TilingKey(workspace: workspace, screen: screen)
        let candidate = trees[key]?.deepClone() ?? BSPTree()
        for window in candidate.allWindows
        where !ids.contains(window.windowID) && !heldWindowIDs.contains(window.windowID) {
            candidate.remove(window)
        }
        candidate.root.pruneEmptyNodes()
        candidate.root.resetSplitRatios()
        primeMinimumSizes(windows)
        let rect = layoutRect(for: key, screen: screen)
        var target = splitTarget(in: candidate)
        for window in windows where !candidate.contains(window) {
            guard smartInsertFitting(window, into: candidate, maxDepth: maxDepth(for: screen), rect: rect,
                                     splitting: target) else { return false }
            if target != nil { target = window.windowID }
        }
        return true
    }

    func forceInsertWindow(_ window: HyprWindow, toWorkspace workspace: Int, on screen: NSScreen,
                           bypassingLearnedMinima: Bool = false,
                           honoringFixedSize: Bool = false) -> ForceInsertResult {
        fitDroppedIDs.removeValue(forKey: window.windowID)
        let key = TilingKey(workspace: workspace, screen: screen)
        guard !bypassingLearnedMinima else {
            return withRevalidationBypass(incoming: [window.windowID], key: key) {
                forceInsertWindow(window, toWorkspace: workspace, on: screen)
            }
        }
        if honoringFixedSize, trees[key]?.contains(window) != true, let fixed = minSizes.fixedSize(for: window),
           fixedLengthRefuses(fixed, window, tree: trees[key] ?? BSPTree(), maxDepth: maxDepth(for: screen),
                              rect: layoutRect(for: key, screen: screen), splitting: nil) {
            hyprLog(.notice, .tiling, "force insert refused before writing: \(window.windowID) keeps its"
                    + " \(fixed.axis.rawValue) at \(String(format: "%g", Double(fixed.length)))")
            return .failed(.keepsFixedSize(fixed))
        }
        minSizes.forgetFixedSize(window)
        primeMinimumSizes([window])
        let live = trees[key]
        let rect = layoutRect(for: key, screen: screen)

        if live?.contains(window) == true { return .alreadyPresent }

        var refusedTenants: Set<CGWindowID> = []
        var lastRefusal: ForceInsertResult = .failed(.noFittingSlot)
        for _ in 0..<Self.forceInsertSlotTries {
            let candidate = live?.deepClone() ?? BSPTree()
            guard smartInsertFitting(window, into: candidate, maxDepth: maxDepth(for: screen), rect: rect,
                                     skippingTenants: refusedTenants) else {
                return lastRefusal
            }
            let tenant = Self.sibling(of: window, in: candidate)

            let generation = beginLayoutGeneration()
            let commit = commitForceInsert(candidate, live: live, key: key, rect: rect,
                                           window: window, generation: generation)
            guard commit.mayTryAnotherSlot, let tenant else { return commit.result }
            lastRefusal = commit.result
            refusedTenants.insert(tenant)
            hyprLog(.notice, .tiling, "force insert slot refused: \(window.windowID) beside \(tenant)")
        }
        return lastRefusal
    }

    private static let forceInsertSlotTries = 3

    private static func sibling(of window: HyprWindow, in tree: BSPTree) -> CGWindowID? {
        guard let node = tree.root.find(window), let parent = node.parent else { return nil }
        return (parent.left === node ? parent.right : parent.left)?.window?.windowID
    }

    private func commitForceInsert(_ candidate: BSPTree, live: BSPTree?, key: TilingKey,
                                   rect: CGRect, window: HyprWindow, generation: UInt64)
        -> (result: ForceInsertResult, mayTryAnotherSlot: Bool) {
        primeMinimumSizes(candidate.allWindows)
        candidate.root.resetSplitRatios()
        let outcome = applyTrackedLayout(candidate, in: rect, generation: generation, key: key,
                                         inserted: [window.windowID],
                                         fitSource: "floatToTile", keepsPreShape: true)
        guard publishes(outcome), layoutGeneration == generation else {
            let reason: FrameSizingFailure
            var restored = false
            switch outcome {
            case .accepted: reason = .superseded
            case let .rejectedRestored(r, _, _):
                reason = r
                restored = true
            case let .degraded(r, _, _, _, _): reason = r
            }
            hyprLog(.notice, .tiling, "force insert refused for \(window.windowID): \(reason)")
            return (.failed(.layoutRejected(reason)),
                    restored && reason.isGeometricRefusal && layoutGeneration == generation)
        }
        publish(candidate, over: live, key: key)
        admit(candidate.allWindows.map(\.windowID), toWorkspace: key.workspace)
        return (.inserted, false)
    }
}

extension TilingEngine.LayoutApplicationOutcome {
    var progress: FrameSizingProgressReport {
        switch self {
        case let .accepted(_, progress): return progress
        case let .rejectedRestored(_, _, progress): return progress
        case let .degraded(_, _, _, _, progress): return progress
        }
    }

    var actualFrames: [CGWindowID: CGRect] {
        switch self {
        case let .accepted(frames, _): return frames
        case let .rejectedRestored(_, frames, _): return frames
        case let .degraded(_, _, _, frames, _): return frames
        }
    }
}
