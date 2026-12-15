import XCTest
import Cocoa
@testable import OsXLand

final class ToggleSplitFallthroughRegressionTests: XCTestCase {
    private var displayManager: DisplayManager!
    private var tilingEngine: TilingEngine!
    private var workspaceManager: WorkspaceManager!
    private var stateCache: WindowStateCache!
    private var suppressions: SuppressionRegistry!
    private var focusBorder: FocusBorder!
    private var focusController: FocusStateController!
    private var dimmingOverlay: DimmingOverlay!
    private var accessibility: AccessibilityManager!
    private var cursorManager: CursorManager!
    private var keybindOverlay: KeybindOverlayController!
    private var appLauncher: AppLauncherManager!
    private var workspaceOrchestrator: WorkspaceOrchestrator!
    private var floatingController: FloatingWindowController!
    private var dispatcher: ActionDispatcher!
    private var config: UserConfig!
    private var screen: NSScreen!
    private var workspace: Int!

    override func setUpWithError() throws {
        let dm = DisplayManager()
        guard let primary = dm.screens.first else {
            throw XCTSkip("no NSScreen available — test requires a display")
        }
        screen = primary

        config = UserConfig()

        displayManager = DisplayManager()
        stateCache = WindowStateCache()
        suppressions = SuppressionRegistry()
        focusBorder = FocusBorder()
        focusController = FocusStateController(focusBorder: focusBorder)
        dimmingOverlay = DimmingOverlay()
        accessibility = AccessibilityManager()
        cursorManager = CursorManager()
        keybindOverlay = KeybindOverlayController()
        appLauncher = AppLauncherManager()

        workspaceManager = WorkspaceManager(displayManager: displayManager)
        tilingEngine = TilingEngine(displayManager: displayManager,
                                    frameSizingIOFactory: acceptingFrameSizingIOFactory())

        workspaceOrchestrator = WorkspaceOrchestrator(
            workspaceManager: workspaceManager,
            tilingEngine: tilingEngine,
            accessibility: accessibility,
            displayManager: displayManager,
            cursorManager: cursorManager,
            stateCache: stateCache,
            focusController: focusController,
            focusBorder: focusBorder,
            dimmingOverlay: dimmingOverlay,
            suppressions: suppressions,
            revalidation: MinimaRevalidation()
        )
        floatingController = FloatingWindowController(
            stateCache: stateCache,
            suppressions: suppressions,
            workspaceManager: workspaceManager,
            tilingEngine: tilingEngine,
            displayManager: displayManager,
            accessibility: accessibility,
            cursorManager: cursorManager,
            focusController: focusController,
            focusBorder: focusBorder,
            dimmingOverlay: dimmingOverlay
        )
        dispatcher = ActionDispatcher(
            stateCache: stateCache,
            accessibility: accessibility,
            displayManager: displayManager,
            cursorManager: cursorManager,
            workspaceManager: workspaceManager,
            tilingEngine: tilingEngine,
            focusController: focusController,
            focusBorder: focusBorder,
            keybindOverlay: keybindOverlay,
            appLauncher: appLauncher,
            workspaceOrchestrator: workspaceOrchestrator,
            floatingController: floatingController,
            config: config
        )

        workspace = workspaceManager.workspaceForScreen(screen)
    }

    private func tree() -> BSPTree? {
        tilingEngine.existingTree(forWorkspace: workspace, screen: screen)
    }

    private func seedTwoWindowTree() -> (HyprWindow, HyprWindow) {
        let w1 = makeWindow(id: 1)
        let w2 = makeWindow(id: 2)
        tilingEngine.seedTree([w1, w2], onWorkspace: workspace, screen: screen)
        return (w1, w2)
    }

    func testToggleSplitMutatesTreeExactlyOnce() {
        let (w1, _) = seedTwoWindowTree()
        guard let tree = tree(),
              let leaf = tree.root.find(w1),
              let parent = leaf.parent else {
            XCTFail("expected 2-window tree with parent node")
            return
        }

        let screenRect = displayManager.cgRect(for: screen)
        let dwindleDefault: SplitDirection = screenRect.width >= screenRect.height ? .horizontal : .vertical
        XCTAssertEqual(parent.splitOverride, dwindleDefault, "the insert pins the computed axis")
        XCTAssertTrue(parent.splitOverrideIsAutomatic)

        dispatcher.currentFocusedWindow = { w1 }

        dispatcher.dispatch(.toggleSplit)

        let expectedAfterOneToggle: SplitDirection = (dwindleDefault == .horizontal) ? .vertical : .horizontal

        XCTAssertNotNil(parent.splitOverride, "splitOverride should be set after toggle")
        XCTAssertEqual(parent.splitOverride, expectedAfterOneToggle,
                       "single toggle should flip exactly once — double-toggle would leave \(dwindleDefault)")
        XCTAssertFalse(parent.splitOverrideIsAutomatic, "a togglesplit pin is the user's")
    }
}
