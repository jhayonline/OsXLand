import Cocoa
import Combine
import notify

class WindowManager {
    let accessibility = AccessibilityManager()
    let hotkeyManager = HotkeyManager()
    let displayManager = DisplayManager()
    let cursorManager = CursorManager()
    let appLauncher = AppLauncherManager()
    let config: UserConfig
    let focusBorder = FocusBorder()
    let focusBrackets = FocusBrackets()
    let dimmingOverlay = DimmingOverlay()
    let focusGlide = FocusGlide()
    let floaterStandIn = FloaterStandIn()
    private let standInPressTap = StandInPressTap()
    private let trackpadSwipeTap = TrackpadSwipeTap()
    private let screenshotPicker = ScreenshotPickerWatcher()
    let mouseTracker = MouseTrackingManager()
    let keybindOverlay = KeybindOverlayController()
    let workspaceOverview = WorkspaceOverviewController()
    let notch = NotchController()

    private let statusExporter: StatusExporter = {
        let publisher = StatusFilePublisher()
        return StatusExporter(
            schedule: { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) },
            publish: publisher.publish, clear: publisher.clear)
    }()
    private var statusConfigObservation: AnyCancellable?
    private var notchConfigObservations: [AnyCancellable] = []
    private var standInSwitchObservation: AnyCancellable?
    private var swipeSwitchObservation: AnyCancellable?
    private var floatingRuleSync: FloatingRuleSync?
    private(set) lazy var floatingRuleCommands = FloatingRuleCommands(config: config)
    let windowRulesOverlay = WindowRulesOverlayController()
    let failedTilePrompt = FailedTilePromptController()
    let superMisses = SuperMissResponder()
    private let failedTilePolicy = FailedTilePromptPolicy(defaults: .standard)
    let swipeConflictNotice = SwipeConflictNoticeController()
    private let swipeConflictPolicy = SwipeConflictNoticePolicy(defaults: .standard)
    var holdsNotices: () -> Bool = { false }

    private(set) var workspaceManager: WorkspaceManager!
    private(set) var tilingEngine: TilingEngine!

    let stateCache = WindowStateCache()

    let focusController: FocusStateController

    private var discovery: WindowDiscoveryService!

    private let axNotifications = AXNotificationService()

    private(set) var floatingController: FloatingWindowController!

    private let tiledFocusRouter = TiledFocusRouter()
    private var realClickInProgress = false
    private var restackRefreshPending = false

    private var tiledDrag: TiledDragController!
    private var tiledDragFeedback: TiledDragFeedbackCoordinator!

    private var actionDispatcher: ActionDispatcher!

    private var statusPresenter: WorkspaceStatusPresenter!
    private var placement: WindowPlacement!
    private var focusResolver: FocusResolver!

    private var workspaceOrchestrator: WorkspaceOrchestrator!
    private var scratchpad: ScratchpadController!

    private var pollingScheduler: PollingScheduler!

    private let admissionRecovery = AdmissionRecovery()
    private let minimaRevalidation = MinimaRevalidation()

    private var admissionPass: AdmissionPass {
        AdmissionPass(engine: tilingEngine, revalidation: minimaRevalidation,
                      recovery: admissionRecovery)
    }

    private let driftMonitor = TiledDriftMonitor()

    private var dumpStateSignalSource: DispatchSourceSignal?

    private var lastPollAt: Date?

    private var discoveryFollowUp = DiscoveryFollowUp()
    private var unseenWindowWatch = UnseenWindowWatch()
    private var createdWalkGate = CreatedWalkGate()
    private var stalePress = StalePressCheck()

    private var mouseMoveMonitor: Any?
    private var mouseDownMonitor: Any?
    private var mouseUpMonitor: Any?
    private var mouseDragMonitor: Any?
    private var cursorScreenWatch = CursorScreenWatch()
    private var mouseDragLifecycle = MouseDragLifecycleState()
    private var mouseButtonDown: Bool { mouseDragLifecycle.buttonDown }
    private var mouseDraggedSinceDown: Bool { mouseDragLifecycle.sawDragEvent }
    private var mouseDownPointCG: CGPoint?
    private var mouseDownFloatingWindowID: CGWindowID = 0
    private var mouseDownFloatingFrame: CGRect?
    private var mouseDownFloatingCursorCG: CGPoint?

    private var preDragFocusedID: CGWindowID {
        get { mouseDragLifecycle.preDragFocusedID }
        set { mouseDragLifecycle.preDragFocusedID = newValue }
    }

    private lazy var dimDrag = FloatingDimDragTracker(
        setCarve: { [weak self] id, rect in
            guard let self, self.floaterDragFollow.carve else { return }
            self.dimmingOverlay.setDragOverride(id: id, rect: rect)
        },
        setLiveFrame: { [weak self] id, frame in
            guard let self, self.floaterDragFollow.outline else { return }
            self.focusBorder.followFloaterDrag(id, to: frame)
        },
        clearCarve: { [dimmingOverlay, focusBorder] in
            dimmingOverlay.clearDragOverride()
            focusBorder.endFloaterDrag()
        })
    private var floaterDragFollow = FloaterDragFollow(carve: false, outline: false)

    private lazy var chromeFollow = ChromeFrameFollow(
        isTracked: { [weak self] id in self?.chromeTracks(id) ?? false },
        follow: { [weak self] ids in self?.followMovedWindows(ids) ?? [] },
        settle: { [weak self] in self?.settleMovedWindows() })

    private var superHeld = false

    private var dockActivationToken: UInt64 = 0

    private var universalControl = UniversalControlHold()
    private var universalControlToken: Int32 = NOTIFY_TOKEN_INVALID
    private var lastHoverFrontAt: TimeInterval = 0
    #if DEBUG
    private var debugUniversalControlObserver: NSObjectProtocol?
    #endif

    let suppressions = SuppressionRegistry()

    private lazy var configUpdateCoordinator = ConfigUpdateCoordinator(
        initial: RuntimeConfigState(config))
    private var isRunning = false

    private var lastDisplayFingerprint: String = ""
    private var lastSystemInterruptionAt = Date.distantPast
    private lazy var keyboardArrivals = KeyboardArrivalWatcher { reason in
        hyprLog(.notice, .lifecycle, "\(reason) — checking the Caps Lock remap")
        KeyRemapper.reassertSuperKey(UserConfig.shared.superKey, enabled: UserConfig.shared.enabled)
    }
    private var destroyRecheck = DestroyRecheck()
    private var displayChangeGeneration = 0
    private var displayTransitionPending = false
    private var settledDisplayKey = ""
    private var didRunInitialTile = false
    var hasSettledAfterLaunch: Bool { didRunInitialTile }
    private var retileAfterNextPoll = false
    private let layoutStore = LayoutSnapshotStore.shared
    private let relaunchHandoffStore = RelaunchHandoffStore.shared

    init(config: UserConfig) {
        self.config = config
        self.focusController = FocusStateController(focusBorder: focusBorder)
        self.workspaceManager = WorkspaceManager(displayManager: displayManager)
        self.workspaceManager.onParkFailed = { [weak self] in self?.pollingScheduler.schedule(after: 0.3, trigger: .park) }
        self.workspaceManager.onRevealDeferred = { [weak self] in self?.pollingScheduler.schedule(after: 0.3, trigger: .reveal) }
        self.tilingEngine = TilingEngine(displayManager: displayManager)
        self.tilingEngine.keepFixedSizeHints(in: .shared)
        self.tilingEngine.declaredMinimum = { DeclaredSizeLimits.read($0)?.min }
        self.tilingEngine.declaresFixedSize = { DeclaredSizeLimits.read($0)?.isFixedSize == true }
        self.discovery = WindowDiscoveryService(
            stateCache: stateCache,
            accessibility: accessibility,
            displayManager: displayManager,
            workspaceManager: workspaceManager
        )
        self.discovery.windowSpaces = WindowSpaces.answers
        self.discovery.windowsOnFullScreenSpaces = WindowSpaces.onShownFullScreenSpace
        self.floatingController = FloatingWindowController(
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
        self.workspaceOrchestrator = WorkspaceOrchestrator(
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
            revalidation: minimaRevalidation
        )
        self.workspaceOrchestrator.focusBrackets = focusBrackets
        self.workspaceOrchestrator.screenUnderCursor = { [weak self] in self?.displayManager.screenUnderCursor() }
        self.workspaceOrchestrator.keepsCursorOnSwitch = { [weak self] in
            self?.config.keepCursorOnWorkspaceSwitch ?? false
        }
        self.workspaceOrchestrator.currentFocusedWindow = { [weak self] in self?.focusResolver.currentFocusedWindow() }
        self.workspaceOrchestrator.updateFocusBorder = { [weak self] w in self?.updateFocusBorder(for: w) }
        self.workspaceOrchestrator.updatePositionCache = { [weak self] in self?.updatePositionCache() }
        self.workspaceOrchestrator.tileAllVisibleSpaces = { [weak self] windows in
            self?.tileAllVisibleSpaces(windows: windows)
        }
        self.workspaceOrchestrator.windowsParked = { [weak self] in
            self?.mouseTracker.invalidateWindowListCache()
        }
        self.workspaceOrchestrator.retile = { [weak self] prepare, completion in
            self?.retile(windows: self?.knownWindowsForPress(), prepare: prepare, completion: completion)
        }
        self.workspaceOrchestrator.onWillSwitch = { [weak self] workspace, screen in
            self?.workspaceOverview.showSwitchHUD(workspace: workspace, screen: screen)
        }
        self.workspaceOrchestrator.didRevealFloaters = { [weak self] ids in
            guard let self, self.isRunning, self.floaterStandIn.isEnabled, !self.scratchpad.isVisible,
                  let stack = WindowStacking.onScreen() else { return }
            let slots = self.tilingEngine.intendedTileRects()
                .filter { ids.contains($0.key) && !self.stateCache.floatingWindowIDs.contains($0.key) }
            let excluded = self.stateCache.popupWindowIDs.union(ids.filter { self.scratchpad.contains($0) })
            let decision = FloaterStandInPlan.revealPictures(
                kept: self.floaterStandIn.keptFrames, revealed: ids,
                floating: self.stateCache.floatingWindowIDs, hidden: self.stateCache.hiddenWindowIDs,
                excluded: excluded, tileSlots: Array(slots.values), in: stack)
            for (id, block) in decision.drop {
                self.floaterStandIn.forget(id, reason: "workspace reveal: \(block.rawValue)")
            }
            self.floaterStandIn.showKept(decision.show,
                                         trigger: "workspace reveal")
        }
        self.workspaceOrchestrator.willParkOutgoing = { [weak self] ids in
            for id in ids { self?.floaterStandIn.hide(id, reason: "workspace switch") }
        }
        self.workspaceOrchestrator.willFocusSwitchPick = { [weak self] w in
            self?.showStandInsBeforeFocus(w, trigger: "switch focus")
        }
        self.workspaceOrchestrator.onRevealMissed = { [weak self] in self?.pollingScheduler.schedule(after: 0.3, trigger: .reveal) }
        self.workspaceOrchestrator.onFloatersRevealed = { [weak self] windows in self?.markRevealedFloaters(windows) }
        self.workspaceOrchestrator.onDidSwitch = { [weak self] workspace, _ in
            self?.statusPresenter.lastSwitchedWorkspace = workspace
            self?.statusPresenter.updateMenuBarState()
            self?.refreshWorkspaceOverview()
        }
        self.workspaceOrchestrator.floatRule = { [weak self] window in
            self?.floatingController.floatRule(for: window)
        }
        self.workspaceOrchestrator.noteManualTile = { [weak self] id in
            self?.floatingController.noteManualChoice(id, floating: false)
        }
        self.workspaceOrchestrator.isScratchpadWindow = { [weak self] id in
            self?.scratchpad.contains(id) ?? false
        }
        self.workspaceOrchestrator.noteAdmission = { [weak self] result in
            self?.admissionRecovery.note(result)
        }
        self.workspaceOverview.screenUnderCursor = { [weak self] in self?.displayManager.screenUnderCursor() }
        self.keybindOverlay.screenUnderCursor = { [weak self] in self?.displayManager.screenUnderCursor() }
        self.workspaceOverview.onSelectWorkspace = { [weak self] workspace in
            guard let self, self.config.enabled else { return }
            self.handleAction(.switchWorkspace(workspace))
        }
        self.workspaceOverview.onSelectWindow = { [weak self] workspace, windowID in
            guard let self, self.config.enabled else { return }
            self.scratchpad.hide(reason: .workspaceAction)
            self.workspaceOrchestrator.switchWorkspace(workspace, preferredWindowID: windowID)
        }
        self.scratchpad = ScratchpadController(
            workspaceManager: workspaceManager,
            stateCache: stateCache,
            accessibility: accessibility,
            displayManager: displayManager,
            tilingEngine: tilingEngine,
            focusController: focusController,
            focusBorder: focusBorder,
            suppressions: suppressions
        )
        scratchpad.screenUnderCursor = { [weak self] in self?.displayManager.screenUnderCursor() }
        scratchpad.currentFocusedWindow = { [weak self] in self?.focusResolver.currentFocusedWindow() }
        scratchpad.updatePositionCache = { [weak self] in self?.updatePositionCache() }
        scratchpad.updateFocusBorder = { [weak self] w in self?.updateFocusBorder(for: w) }
        scratchpad.refocusUnderCursor = { [weak self] in self?.mouseTracker.refocusUnderCursor() }
        scratchpad.isNeverTile = { [weak self] w in self?.floatingController.isNeverTile(w) ?? false }
        scratchpad.noteManualChoice = { [weak self] id, floating in
            self?.floatingController.noteManualChoice(id, floating: floating)
        }
        scratchpad.retile = { [weak self] prepare, completion in
            self?.retile(prepare: prepare, completion: completion)
        }
        scratchpad.homeScratchpad = { [weak self] id in
            guard let self else { return nil }
            let window = self.stateCache.cachedWindows[id]
            let pid = self.stateCache.windowOwners[id] ?? window?.ownerPID
            guard let bundleID = window?.bundleID
                    ?? pid.flatMap({ NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) else {
                return self.scratchpad.scratchpad(of: id)
            }
            guard case .scratchpad(let home)? = ActionDispatcher.home(
                bundleID: bundleID, isQuickLookPanel: window?.isQuickLookPanel ?? false,
                rules: self.config.windowRules) else { return nil }
            return home
        }
        scratchpad.scratchpadApps = { [weak self] id in
            self?.config.windowRules.filter { $0.workspace == id.workspace }.map(\.bundleID) ?? []
        }
        scratchpad.scratchpadExists = { [weak self] id in
            id.isMain || (self?.config.scratchpads.contains { $0.id == id.workspace } ?? false)
        }
        scratchpad.scratchpadName = { [weak self] id in
            self?.config.scratchpadName(id) ?? ScratchpadDefinition.defaultName(for: id.workspace)
        }
        scratchpad.appName = { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
                ?? appDisplayName(for: bundleID)
        }
        scratchpad.appState = { [weak self] bundleID in
            self?.scratchpadAppState(bundleID) ?? .notRunning
        }
        scratchpad.reviveApp = { [weak self] bundleID, state in
            self?.appLauncher.revive(bundleID: bundleID, state: state)
        }
        scratchpad.showHUD = { [weak self] caption, title, detail, failed in
            guard let self, let screen = self.displayManager.screenUnderCursor() else { return }
            let target = self.workspaceManager.isMonitorDisabled(screen)
                ? self.displayManager.screens.first { !self.workspaceManager.isMonitorDisabled($0) }
                : screen
            guard let target else { return }
            self.workspaceOverview.showStatusHUD(caption: caption, title: title, detail: detail,
                                                 failed: failed, screen: target)
        }
        scratchpad.endMaximize = { [weak self] w in self?.actionDispatcher.endMaximize(involving: w) }
        scratchpad.raiseScrim = { [weak self] in
            guard let self else { return }
            self.floaterStandIn.hideAll(reason: "scratchpad")
            self.refreshDimming()
            self.dimmingOverlay.orderFrontAll()
        }
        scratchpad.lowerScrimBelow = { [weak self] wid in
            self?.dimmingOverlay.orderBelow(windowNumber: Int(wid))
        }
        self.pollingScheduler = PollingScheduler { [weak self] in
            self?.pollWindowChanges()
        }
        pollingScheduler.isSuppressed = { [weak self] in
            guard let self else { return false }
            if self.stalePress.isStale(pressHeld: self.mouseButtonDown,
                                       physicalDown: self.mouseTracker.isPhysicalButtonDown(),
                                       now: CFAbsoluteTimeGetCurrent()) {
                hyprLog(.notice, .mouse, "press state stuck with no button held — clearing so the deferred poll runs")
                self.clearStalePress()
            }
            return self.mouseButtonDown
                || self.tiledDrag.isFinishingDrag
                || self.suppressions.isSuppressed(.workspaceTransition)
        }
        pollingScheduler.suppressionReason = { [weak self] in
            guard let self else { return "stopped" }
            if self.mouseButtonDown { return "mouse button down" }
            if self.tiledDrag.isFinishingDrag { return "tiled drag finishing" }
            let left = self.suppressions.remaining(.workspaceTransition).map { " (\(Int(($0 * 1000).rounded()))ms left)" } ?? ""
            return "workspace transition" + left
        }
        pollingScheduler.suppressionEndsIn = { [weak self] in
            guard let self, !self.mouseButtonDown, !self.tiledDrag.isFinishingDrag else { return nil }
            return self.suppressions.remaining(.workspaceTransition)
        }
        pollingScheduler.admitsNewWindowsDuringHold = { [weak self] in
            guard let self else { return false }
            return SwitchHoldAdmission.allows(
                heldOnlyBySwitch: self.suppressions.isHeldOnlyByWorkspaceSwitch(.workspaceTransition),
                switchSettled: self.workspaceOrchestrator.isSwitchSettled,
                mouseButtonDown: self.mouseButtonDown,
                finishingDrag: self.tiledDrag.isFinishingDrag,
                displayTransitionPending: self.displayTransitionPending,
                sessionInterrupted: self.discovery.isSessionInterrupted)
        }
        pollingScheduler.onAdmitDuringHold = { [weak self] in self?.admitNewWindowsDuringHold() }
        pollingScheduler.onListCheck = { [weak self] in self?.checkWindowListForUnseen() }

        hotkeyManager.onAction = { [weak self] action in
            guard let self else { return }
            self.discovery.endSessionInterruption(evidence: "hotkey press")
            self.performUserAction(action)
        }

        hotkeyManager.sharesHomeMonitor = { [weak self] a, b in
            guard let wm = self?.workspaceManager,
                  let sa = wm.homeScreenForWorkspace(a),
                  let sb = wm.homeScreenForWorkspace(b) else { return false }
            return wm.screenID(for: sa) == wm.screenID(for: sb)
        }

        hotkeyManager.onSuperKeyDown = { [weak self] in
            guard let self, self.config.enabled else { return }
            self.superHeld = true
            let mousePressActive = self.mouseDragLifecycle.buttonDown
            self.mouseDragLifecycle.noteSuperKeyDown()
            self.tiledDrag.refreshPreview()
            if !mousePressActive {
                if self.mouseTracker.menuTracking {
                    hyprLog(.debug, .focus, "ensureFocus skipped: menu tracking")
                } else if let popup = self.mouseTracker.openPopup(maxAge: 0) {
                    hyprLog(.notice, .focus, "ensureFocus skipped: popup wid=\(popup.windowID) layer=\(popup.layer)")
                } else {
                    self.focusResolver.ensureFocus()
                }
            }
            self.showFocusBracketsForCurrentFocus()
            NotificationCenter.default.post(name: .osXLandSuperKeyChanged, object: nil, userInfo: ["down": true])
        }
        hotkeyManager.onSuperMiss = { [weak self] miss in
            guard let self else { return }
            self.superMisses.handle(miss, hotkeys: self.hotkeyManager, superKey: self.config.superKey,
                                   enabled: self.config.enabled,
                                   osXLandButtonDown: self.mouseButtonDown,
                                   menuTracking: self.mouseTracker.menuTracking)
        }
        hotkeyManager.onSuperKeyUp = { [weak self] in
            self?.superHeld = false
            self?.focusBrackets.hide()
            self?.reassertFocusBorderAfterSuperRelease()
            NotificationCenter.default.post(name: .osXLandSuperKeyChanged, object: nil, userInfo: ["down": false])
        }

        mouseTracker.isFocusFollowsMouseEnabled = { [weak self] in self?.config.focusFollowsMouse ?? false }
        mouseTracker.hoverThrottleInterval = { [weak self] in
            1.0 / Double(HoverResponseRate.effectiveHz(
                for: self?.config.mouseHoverPollHz ?? UserConfigDefaults.mouseHoverPollHz))
        }
        mouseTracker.isMouseButtonDown = { [weak self] in self?.mouseButtonDown ?? false }
        mouseTracker.onStalePress = { [weak self] in self?.clearStalePress() }
        mouseTracker.mouseTargetAt = { [weak self] point in
            guard let self else { return 0 }
            let number = NSWindow.windowNumber(at: self.displayManager.flippedY(point),
                                               belowWindowWithWindowNumber: 0)
            return CGWindowID(clamping: number)
        }
        mouseTracker.primaryScreenHeight = { [weak self] in self?.displayManager.primaryScreenHeight ?? 0 }
        mouseTracker.screenAt = { [weak self] pt in self?.displayManager.screen(at: pt) }
        mouseTracker.floatingWindowIDs = { [weak self] in self?.stateCache.floatingWindowIDs ?? [] }
        mouseTracker.modalHolder = { [weak self] w in self?.modalPopUp(holding: w) }
        mouseTracker.isPopupWindow = { [weak self] wid in
            guard let self else { return false }
            return self.stateCache.popupWindowIDs.contains(wid)
                || self.stateCache.cachedWindows[wid]?.isPopUpWindow == true
        }
        mouseTracker.isWindowVisible = { [weak self] wid in self?.focusResolver.isInteractive(wid) ?? false }
        mouseTracker.isOwnUIOpen = { OwnPanelTracker.shared.isAnyOpen }
        mouseTracker.cachedWindow = { [weak self] wid in self?.stateCache.cachedWindows[wid] }
        mouseTracker.tiledPositions = { [weak self] in
            guard let self else { return [:] }
            guard self.scratchpad.isVisible else { return self.stateCache.tiledPositions }
            return self.stateCache.tiledPositions.filter { self.scratchpad.isSummoned($0.key) }
        }
        mouseTracker.onFocusForFFM = { [weak self] w in self?.focusForFFM(w) }
        mouseTracker.onUnmanagedTopmost = { [weak self] w in self?.pollIfUnseen(underPointer: w) }
        mouseTracker.standInFloaterAt = { [weak self] point in self?.floaterStandIn.floater(at: point) }
        mouseTracker.onUpdateFocusBorder = { [weak self] w in self?.updateFocusBorder(for: w) }
        mouseTracker.isMouseFocusSuppressed = { [weak self] in self?.suppressions.isSuppressed(.mouseFocus) ?? false }
        mouseTracker.lastFocusedID = { [weak self] in self?.focusController.lastFocusedID ?? 0 }
        mouseTracker.recordFocus = { [weak self] id, reason in self?.focusController.recordFocus(id, reason: reason) }

        accessibility.cachedWindowLookup = { [weak self] wid in self?.stateCache.cachedWindows[wid] }

        floatingController.retile = { [weak self] prepare in
            self?.retile(prepare: prepare)
        }
        floatingController.updateFocusBorder = { [weak self] w in
            self?.markFloaterOrderUnsettled(w.windowID, reason: "floater focus")
            self?.updateFocusBorder(for: w)
        }
        floatingController.updatePositionCache = { [weak self] in self?.updatePositionCache() }
        floatingController.isMenuTracking = { [weak self] in self?.mouseTracker.menuTracking ?? false }
        floatingController.isScratchpadVisible = { [weak self] in self?.scratchpad.isVisible ?? false }
        floatingController.excludedBundleIDs = { [weak self] in Set(self?.config.excludedBundleIDs ?? []) }
        floatingController.floatingRules = { [weak self] in self?.config.floatingRules ?? [] }
        discovery.hasManualChoice = { [weak self] id in self?.floatingController.manualChoice(for: id) != nil }
        floatingController.isDisplayTransitionPending = { [weak self] in self?.displayTransitionPending ?? false }
        floatingController.onMaximizeEnded = { [weak self] screen in
            self?.workspaceOverview.showFullscreenHUD(isOn: false, screen: screen)
            self?.statusPresenter.updateMenuBarState()
        }
        floatingController.findPopup = { [weak self] windows, front in
            self?.mouseTracker.livePopup(in: windows, frontmostPID: front)
        }
        floatingController.drawnFrame = { $0.onScreenFrame() }
        floatingController.axFrame = { $0.frame }
        floatingController.restoreFrame = { [weak self] w, frame in
            guard let self else { return }
            let plan = FloatingFramePlacement.Plan(
                requested: frame, target: frame,
                source: self.displayManager.screen(containingMostOf: frame),
                destination: self.displayManager.screen(containingMostOf: frame), usable: nil)
            hyprLog(.notice, .floating, FloatingFramePlacement.logLine(
                windowID: w.windowID, reason: "float→tile refused, back to its frame before SUPER+T",
                from: w.frame, plan: plan))
            w.setFrame(frame)
        }
        floatingController.willTryTile = { [weak self] w in self?.clearMarksForTileAttempt(w) }
        wireFloaterStandIn()
        floatingController.didTryTile = { [weak self] w in
            guard let self, self.isRunning else { return }
            self.updateFocusBorder(for: w)
        }
        floatingController.rejectFloatToTile = { [weak self] w, reason in
            guard let self, let frame = w.onScreenFrame()
                    ?? self.stateCache.cachedWindows[w.windowID]?.frame else { return }
            self.focusBorder.flashError(around: frame, windowID: w.windowID,
                                        message: FloatToTileRejectionMessage.text(
                                            for: reason,
                                            toggleChord: self.config.keybinds
                                                .first { $0.action == .toggleFloating }?.chordText))
        }
        floatingController.refuseFloatToTile = { [weak self] w, message in
            guard let self, let frame = w.onScreenFrame()
                    ?? self.stateCache.cachedWindows[w.windowID]?.frame else { return }
            self.focusBorder.flashError(around: frame, windowID: w.windowID, message: message)
        }

        floatingController.onRestack = { [weak self] in self?.scheduleRestackRefresh(after: 0.02) }

        tiledFocusRouter.raiseFloatersBeforeFocus = { [weak self] target in
            self?.showStandInsBeforeFocus(target, trigger: "pre-raise")
            self?.floatingController.raiseFloatersBeforeFocus(target)
        }
        tiledFocusRouter.liftOverFloaters = { [weak self] target in
            self?.floatingController.liftOverFloaters(target)
        }
        suppressions.frontmostPID = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        tiledFocusRouter.noteActivation = { [weak self] pid in self?.suppressions.expectActivation(of: pid) }
        HyprWindow.activationObserver = { [weak self] pid in self?.suppressions.expectActivation(of: pid) }
        HyprWindow.modalHolder = { [weak self] w in self?.modalPopUp(holding: w) }
        workspaceOrchestrator.modalHolder = { [weak self] w in self?.modalPopUp(holding: w) }
        let usualFocus = tiledFocusRouter.usualFocus
        tiledFocusRouter.usualFocus = { [weak self] window, fallback in
            usualFocus(window, fallback)
            self?.scheduleRestackRefresh(after: 0.1)
        }

        wireAdmissionRecovery()
        admissionRecovery.terminalOutcome = { [weak self] workspace, screen, result in
            self?.tiledDragFeedback.reconcileRecovery(workspace: workspace, screen: screen,
                                                      result: result)
        }

        self.tiledDragFeedback = makeTiledDragFeedback()
        self.tiledDrag = TiledDragController(
            config: config,
            displayManager: displayManager,
            tilingEngine: tilingEngine,
            workspaceManager: workspaceManager,
            stateCache: stateCache,
            minimaRevalidation: minimaRevalidation,
            scratchpad: scratchpad,
            focusController: focusController,
            focusBorder: focusBorder,
            focusBrackets: focusBrackets,
            feedback: tiledDragFeedback)
        tiledDrag.isManagerRunning = { [weak self] in self?.isRunning ?? false }
        tiledDrag.pressPoint = { [weak self] in self?.mouseDownPointCG }
        tiledDrag.releaseRequestsSwap = { [weak self] in
            guard let self else { return false }
            return self.mouseDragLifecycle.releaseRequestsSwap(superHeld: self.superHeld)
        }
        tiledDrag.visibleFloatingWindows = { [weak self] in self?.focusResolver.visibleFloatingWindows() ?? [] }
        tiledDrag.pressHit = { [weak self] point in
            guard let self, self.mouseTracker.stackedWindows() != nil else { return nil }
            return self.mouseTracker.hitTest(at: point)
        }
        tiledDrag.isFullscreenSuppressed = { [weak self] w in self?.isFullscreenSuppressed(focused: w) ?? false }
        tiledDrag.refreshDimming = { [weak self] rects in self?.refreshDimming(tiledRectsOverride: rects) }
        tiledDrag.schedulePoll = { [weak self] in self?.pollingScheduler.schedule(trigger: .drag) }
        focusBorder.onErrorFeedbackFinishedToken = { [weak self] token in
            self?.tiledDragFeedback.errorFinished(token: token)
        }
        focusBorder.onErrorFeedbackFinished = { [weak self] in
            guard let self else { return }
            guard self.isRunning, self.config.showFocusBorder,
                  let focused = self.focusResolver.currentFocusedWindow() else { return }
            self.updateFocusBorder(for: focused)
        }
        driftMonitor.isSuspended = { [weak self] in
            guard let self else { return true }
            return self.mouseButtonDown
                || self.tiledDrag.isFinishingDrag
                || self.displayTransitionPending
                || self.suppressions.isSuppressed(.workspaceTransition)
        }

        self.actionDispatcher = ActionDispatcher(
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
        actionDispatcher.currentFocusedWindow = { [weak self] in self?.focusResolver.currentFocusedWindow() }
        actionDispatcher.updateFocusBorder = { [weak self] w in self?.updateFocusBorder(for: w) }
        actionDispatcher.updatePositionCache = { [weak self] in self?.updatePositionCache() }
        actionDispatcher.screenUnderCursor = { [weak self] in self?.displayManager.screenUnderCursor() }
        actionDispatcher.applyForgottenIDCleanup = { [weak self] id in self?.applyForgottenIDExternalCleanup(id) }
        actionDispatcher.retile = { [weak self] windows in
            self?.retile(windows: windows) ?? []
        }
        actionDispatcher.refocusUnderCursor = { [weak self] in self?.mouseTracker.refocusUnderCursor() }
        actionDispatcher.refreshPositionCache = { [weak self] windows in
            self?.updatePositionCache(windows: windows)
        }
        actionDispatcher.isMenuTracking = { [weak self] in self?.mouseTracker.menuTracking ?? false }
        actionDispatcher.heldWindowIDs = { [weak self] in
            guard let self else { return [] }
            return self.heldWindowIDs
        }
        actionDispatcher.openPopup = { [weak self] in self?.mouseTracker.openPopup(maxAge: 0) }
        actionDispatcher.focusWindow = { [weak self] w, reason in
            self?.tiledFocusRouter.focus(w, reason: reason, fallback: .activate)
        }
        actionDispatcher.modalHolder = { [weak self] w in self?.modalPopUp(holding: w) }
        actionDispatcher.toggleScratchpad = { [weak self] in self?.scratchpad.toggle(.main) }
        actionDispatcher.moveToScratchpad = { [weak self] in self?.scratchpad.sendFocusedWindow() }
        actionDispatcher.toggleCustomScratchpad = { [weak self] id in self?.scratchpad.pressKey(id) }
        actionDispatcher.scratchpadLayer = { [weak self] in self?.scratchpad.visibleLayer }
        actionDispatcher.scratchpadLayoutChanged = { [weak self] in self?.scratchpad.syncTiledFrames() }
        actionDispatcher.refocusScratchpad = { [weak self] in
            self?.scratchpad.refocusMember(reason: "ensureInvariant-scratchpad")
        }
        actionDispatcher.admitToScratchpad = { [weak self] w in self?.scratchpad.admitNewWindow(w) ?? false }
        actionDispatcher.adoptPinnedToScratchpad = { [weak self] w, target in
            guard let self else { return }
            self.scratchpad.adoptPinned(w, into: target, summon: !self.displayTransitionPending)
        }
        actionDispatcher.scratchpadDiscovery = { [weak self] gone, returned in
            self?.scratchpad.noteDiscovery(goneIDs: gone, returned: returned)
        }
        actionDispatcher.scratchpadTabSwitch = { [weak self] hidden, shown in
            self?.scratchpad.noteTabSwitch(from: hidden, to: shown)
        }
        actionDispatcher.enforceScratchpadFocus = { [weak self] in self?.scratchpad.enforceFocus() }
        actionDispatcher.saveLayout = { [weak self] in self?.saveLayoutSnapshot(manual: true) }
        actionDispatcher.restoreLayout = { [weak self] in self?.restoreLayoutSnapshot(manual: true) }
        actionDispatcher.retileAll = { [weak self] in self?.retileAllRequested() }
        actionDispatcher.showWindowRules = { [weak self] in
            guard let self else { return }
            if self.windowRulesOverlay.isShowing {
                self.windowRulesOverlay.close()
                return
            }
            guard let focused = self.focusResolver.currentFocusedWindow() else { return }
            self.showWindowRules(for: focused.windowID)
        }
        floatingRuleCommands.window = { [weak self] id in
            guard let self, self.stateCache.knownWindowIDs.contains(id),
                  !self.stateCache.hiddenWindowIDs.contains(id) else { return nil }
            return self.stateCache.cachedWindows[id]
        }
        floatingRuleCommands.isFloating = { [weak self] id in self?.stateCache.floatingWindowIDs.contains(id) ?? false }
        floatingRuleCommands.clearManualChoice = { [weak self] id in self?.floatingController.forgetManualChoice(id) }
        failedTilePrompt.chooseRules = { [weak self] id in self?.showWindowRules(for: id) }
        windowRulesOverlay.restoreFocus = { [weak self] id in
            guard let self, let window = self.stateCache.cachedWindows[id] else { return }
            window.focus()
            self.focusController.recordFocus(id, reason: "rules-overlay-closed")
        }
        windowRulesOverlay.perform = { [weak self] row, match, id in
            guard let commands = self?.floatingRuleCommands else { return }
            switch row {
            case .floatApp: commands.setAppRule(id, action: .float)
            case .tileApp: commands.setAppRule(id, action: .tile)
            case .floatTitle: if let match { commands.setTitleRule(id, match: match, action: .float) }
            case .tileTitle: if let match { commands.setTitleRule(id, match: match, action: .tile) }
            case .forget: commands.forget(id)
            }
        }
        floatingRuleCommands.refuse = { [weak self] window, message in
            guard let self, let frame = window.frame ?? self.stateCache.cachedWindows[window.windowID]?.frame else {
                NSSound.beep()
                return
            }
            self.focusBorder.flashError(around: frame, windowID: window.windowID, message: message)
        }
        actionDispatcher.exemptFromDrift = { [weak self] id in self?.discovery.exemptFromDrift(id) }
        actionDispatcher.endDriftExemption = { [weak self] id in self?.discovery.endDriftExemption(id) }
        actionDispatcher.cancelAdmissionRecovery = { [weak self] id, reason in
            self?.admissionRecovery.cancel(id, reason: reason)
        }
        actionDispatcher.followPinnedWindow = { [weak self] windowID, workspace in
            guard let self else { return }
            guard !self.displayTransitionPending else {
                hyprLog(.notice, .lifecycle, "window rule follow dropped mid-display-transition")
                return
            }
            self.scratchpad.hide(reason: .workspaceAction)
            self.workspaceOrchestrator.switchWorkspace(workspace, preferredWindowID: windowID)
        }

        self.statusPresenter = WorkspaceStatusPresenter(
            config: config,
            accessibility: accessibility,
            displayManager: displayManager,
            workspaceManager: workspaceManager,
            tilingEngine: tilingEngine,
            stateCache: stateCache,
            scratchpad: scratchpad,
            focusController: focusController)
        self.placement = WindowPlacement(
            config: config,
            accessibility: accessibility,
            displayManager: displayManager,
            workspaceManager: workspaceManager,
            tilingEngine: tilingEngine,
            stateCache: stateCache,
            floatingController: floatingController,
            scratchpad: scratchpad,
            actionDispatcher: actionDispatcher,
            workspaceOrchestrator: workspaceOrchestrator)
        self.focusResolver = FocusResolver(
            displayManager: displayManager,
            workspaceManager: workspaceManager,
            stateCache: stateCache,
            accessibility: accessibility,
            focusController: focusController,
            focusBorder: focusBorder,
            scratchpad: scratchpad,
            suppressions: suppressions,
            tiledFocusRouter: tiledFocusRouter)
        focusResolver.updateFocusBorder = { [weak self] w in self?.updateFocusBorder(for: w) }

        configureStatusExport()
        configureLiveConfigUpdates()
        hotkeyManager.updateSuperKey(config.superKey)
        hotkeyManager.updateKeybinds(config.keybinds)
        hotkeyManager.start()
        hotkeyManager.updateTilingEnabled(config.enabled)
        hotkeyManager.updateDoubleTapCapsLock(config.doubleTapSuperTogglesCapsLock)
    }

    private func configureStatusExport() {
        statusExporter.isEnabled = { [weak self] in
            guard let self else { return false }
            return self.isRunning && self.config.statusExportEnabled
        }
        statusExporter.hookCommand = { [weak self] in self?.config.statusHookCommand }
        statusExporter.snapshot = { [weak self] in self?.statusPresenter.statusSnapshot() }
        notch.contentSource = { [weak self] in
            guard let self, self.isRunning else { return nil }
            return (self.statusPresenter.statusSnapshot(), self.workspaceManager.enabledScreensLeftToRight())
        }
        notch.onSelectWorkspace = { [weak self] workspace in self?.handleAction(.switchWorkspace(workspace)) }
        notch.opensOnHover = config.notchOpensOnHover
        notch.showsScreenshots = config.notchShowsScreenshots
        notchConfigObservations = [
            config.$showNotch.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] on in
                guard let self, self.isRunning else { return }
                if on { self.notch.start() } else { self.notch.stop() }
            },
            config.$notchOpensOnHover.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] on in
                self?.notch.opensOnHover = on
            },
            config.$notchShowsScreenshots.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] on in
                self?.notch.showsScreenshots = on
            },
        ]
        focusController.onChange = { [weak self] in
            self?.statusPresenter.lastSwitchedWorkspace = nil
            self?.statusExporter.noteChange()
            self?.notch.noteChange()
            self?.endMaximizeIfFocusLeft()
            self?.statusPresenter.updateMenuBarState()
        }
        tilingEngine.onMaximizeChanged = { [weak self] workspace, screen, isOn in
            guard let self, self.isRunning, !self.displayTransitionPending else { return }
            self.statusPresenter.updateMenuBarState()
            guard let screen, self.workspaceManager.isWorkspaceVisible(workspace) else { return }
            self.workspaceOverview.showFullscreenHUD(isOn: isOn, screen: screen)
        }
        statusPresenter.maximizedFloaterIDs = { [weak self] in self?.floatingController.maximizedIDs ?? [] }
        actionDispatcher.onFloaterMaximizeChanged = { [weak self] screen, isOn in
            self?.workspaceOverview.showFullscreenHUD(isOn: isOn, screen: screen)
            self?.statusPresenter.updateMenuBarState()
        }
        statusConfigObservation = config.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.statusExporter.noteChange()
            self?.notch.noteChange()
        }
        standInSwitchObservation = config.$keepFloatingWindowsInFront.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] on in
                guard let self else { return }
                hyprLog(.notice, .floating, "stand-in switch \(on ? "on" : "off")")
                if on { self.floaterStandIn.askForCaptureIfNeeded() }
                self.floaterStandIn.currentMode()
                if self.isRunning { self.refreshFloatingBorders() }
            }
        trackpadSwipeTap.onOpen = { [weak self] in self?.openSwipeOverview() ?? false }
        trackpadSwipeTap.onFlick = { [weak self] steps in self?.flickSwipe(steps) }
        trackpadSwipeTap.onSelect = { [weak self] steps in self?.workspaceOverview.moveSwipe(steps: steps) }
        trackpadSwipeTap.onCommit = { [weak self] steps in self?.liftSwipe(steps) }
        trackpadSwipeTap.onCancel = { [weak self] in self?.workspaceOverview.cancelSwipe() }
        trackpadSwipeTap.swipeDirection = { [weak self] in self?.config.swipeDirection ?? UserConfigDefaults.swipeDirection }
        swipeSwitchObservation = config.$swipeBetweenWorkspaces.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] on in
                self?.updateTrackpadSwipeTap(on: on)
            }
        floatingController.markRulesApplied()
        floatingRuleSync = FloatingRuleSync(
            config: config,
            applyLocalEdit: { [weak self] in self?.floatingRulesChanged() },
            rebase: { [weak self] in self?.floatingController.markRulesApplied() })
    }

    private func configureLiveConfigUpdates() {
        let coordinator = configUpdateCoordinator

        coordinator.onEnabled = { [weak self] enabled in
            guard let self else { return }
            self.hotkeyManager.updateTilingEnabled(enabled)
            KeyRemapper.applySuperKey(self.config.superKey, enabled: enabled)
            if enabled && !self.isRunning {
                hyprLog(.debug, .lifecycle, "config re-enabled, starting")
                self.start()
            } else if !enabled && self.isRunning {
                hyprLog(.debug, .lifecycle, "config disabled, stopping")
                self.stop()
            }
        }
        coordinator.onKeybinds = { [weak self] binds in
            self?.hotkeyManager.updateKeybinds(binds)
            hyprLog(.debug, .lifecycle, "keybinds reloaded (\(binds.count) binds)")
        }
        coordinator.onSuperKey = { [weak self] key in
            KeyRemapper.applySuperKey(key, enabled: self?.config.enabled ?? true)
            self?.hotkeyManager.updateSuperKey(key)
        }
        coordinator.onLayoutGeometry = { [weak self] gap, padding in
            guard let self else { return }
            self.tilingEngine.gapSize = gap
            self.tilingEngine.outerPadding = padding
            if self.isRunning { self.retile() }
        }
        coordinator.onMaximumSplits = { [weak self] splits in
            guard let self else { return }
            self.tilingEngine.maxSplitsPerMonitor = splits
            if self.isRunning { self.snapshotAndTile() }
            hyprLog(.debug, .lifecycle, "max splits updated: \(splits)")
        }
        coordinator.onDisabledMonitors = { [weak self] disabled in
            guard let self else { return }
            self.workspaceManager.disabledMonitors = disabled
            if self.isRunning { self.handleDisabledMonitorChange() }
            hyprLog(.debug, .lifecycle, "disabled monitors updated: \(disabled)")
        }
        coordinator.onOuterPaddingOverride = { [weak self] padding in
            guard let self else { return }
            self.tilingEngine.outerPaddingPerMonitor = padding
            if self.isRunning { self.retile() }
        }
        coordinator.onWorkspaceMonitors = { [weak self] mapping, perSet in
            guard let self else { return }
            self.workspaceManager.workspaceMonitors = mapping
            self.workspaceManager.workspaceMonitorsPerDisplaySet = perSet
            if self.isRunning { self.reconcileAfterDisplayChange() }
        }
        coordinator.onChrome = { [weak self] state, changes in
            self?.applyChromeConfig(state, changes: changes)
        }
        coordinator.onScratchpadRegion = { [weak self] inset in
            guard let self else { return }
            self.scratchpad.tiledRegionInset = inset
            if self.isRunning { self.scratchpad.relayoutVisibleLayer() }
        }
        coordinator.onScratchpadEntryMode = { [weak self] on in
            self?.scratchpad.tileNewMembers = on
        }
        coordinator.onDoubleTapCapsLock = { [weak self] on in
            self?.hotkeyManager.updateDoubleTapCapsLock(on)
        }
        coordinator.onScratchpadHomes = { [weak self] in
            guard let self, self.isRunning else { return }
            self.scratchpad.reconcileHomes()
        }

        coordinator.observe(config)
    }

    private func applyChromeConfig(_ state: RuntimeConfigState, changes: ChromeConfigChanges) {
        let focusColor = state.focusBorderColorHex.flatMap(NSColor.fromHex) ?? .hyprCyan
        let floatingColor = state.floatingBorderColorHex.flatMap(NSColor.fromHex) ?? .hyprMagenta
        let bracketColor = state.focusBracketColorHex.flatMap(NSColor.fromHex)
            ?? UserConfigDefaults.focusBracketColor

        if changes.contains(.focusFlash) {
            focusBorder.flashesOnFocus = state.focusBorderFlash
        }
        if changes.contains(.colors) {
            let trackedID = focusBorder.trackedWindowID ?? 0
            let trackedColor = stateCache.floatingWindowIDs.contains(trackedID)
                ? floatingColor : focusColor
            focusBorder.refreshAppearance(
                focusColor: trackedColor.cgColor,
                floatingColor: floatingColor.cgColor)
        }
        if changes.contains(.bracketAppearance) || changes.contains(.colors) {
            let markedID = focusBrackets.trackedWindowID ?? 0
            focusBrackets.applyAppearance(
                style: state.focusBracketStyle,
                color: FocusMarkColor.resolve(
                    focusedIsFloating: stateCache.floatingWindowIDs.contains(markedID),
                    markColor: bracketColor.cgColor,
                    floatingColor: floatingColor.cgColor),
                radius: state.focusBracketRadius,
                thickness: state.focusBracketThickness,
                length: state.focusBracketLength)
            if FocusBracketAppearanceUpdate.shouldShow(
                isRunning: isRunning,
                superHeld: superHeld,
                style: state.focusBracketStyle,
                isVisible: focusBrackets.isVisible) {
                showFocusBracketsForCurrentFocus()
            }
        }
        if changes.contains(.fadeDuration) {
            focusBorder.fadeDurationSec = state.chromeFadeDurationSec
            dimmingOverlay.fadeDurationSec = state.chromeFadeDurationSec
        }
        if changes.contains(.windowCornerRadius) {
            focusBorder.refreshCornerRadius()
        }
        if changes.contains(.visibility) {
            focusBorder.isEnabled = state.showFocusBorder
        }
        if changes.contains(.visibility) || changes.contains(.bracketAppearance) {
            focusBorder.setFloaterMarks(
                FloaterMarkStyle.resolve(showFocusBorder: state.showFocusBorder,
                                         bracketStyle: state.focusBracketStyle))
        }
        if changes.contains(.visibility) {
            if state.showFocusBorder, isRunning {
                let focusedID = focusBorder.trackedWindowID ?? focusController.lastFocusedID
                if let focused = stateCache.cachedWindows[focusedID] {
                    updateFocusBorder(for: focused)
                } else {
                    refreshFloatingBorders(windows: Array(stateCache.cachedWindows.values))
                }
            } else if isRunning {
                refreshFloatingBorders(windows: Array(stateCache.cachedWindows.values))
            }
        } else if changes.contains(.bracketAppearance), isRunning {
            refreshFloatingBorders(windows: Array(stateCache.cachedWindows.values))
        }
        if changes.contains(.dimming) || changes.contains(.windowCornerRadius) {
            if isRunning { refreshDimming() }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastDisplayFingerprint = displayFingerprint()
        floaterStandIn.askForCaptureIfNeeded()

        axNotifications.onFrameChange = { [weak self] id in self?.chromeFollow.noteFrameChange(id) }
        axNotifications.onEvent = { [weak self] kind, pid in
            guard let self else { return }
            hyprLog(.debug, .discovery, "ax event: \(kind) pid=\(pid)")
            self.discoveryFollowUp.noteEvent("\(kind)", pid: pid, now: CFAbsoluteTimeGetCurrent())
            switch kind {
            case .windowDestroyed:
                self.dropStandInsNoLongerAllowed("destroyed")
                self.destroyRecheck.noteDestroy(pid: pid)
                self.pollingScheduler.schedule(trigger: .destroy)
            case .windowCreated:
                break
            case .windowDeminiaturized:
                self.discoveryFollowUp.watch(pid: pid, reason: "\(kind)", blindRetry: true,
                                             now: CFAbsoluteTimeGetCurrent())
                let outcome = self.pollingScheduler.schedule(after: 0.2, trigger: .create, trailing: true)
                hyprLog(.notice, .discovery, "ax \(kind) pid=\(pid): \(outcome.description)"
                        + (self.pollHoldReason.map { ", polls held: \($0)" } ?? ""))
                if self.accessibility.isStalled(pid: pid), let stack = WindowStacking.onScreen() {
                    self.askStalledAppsSoon(self.unknownOnScreen(stack.filter { $0.ownerPID == pid }),
                                            via: "ax \(kind)", pollAfter: nil)
                }
            case .windowMiniaturized:
                self.dropStandInsNoLongerAllowed("minimized")
                self.pollingScheduler.schedule(after: 0.2)
            case .focusedWindowChanged:
                self.scheduleFocusPoll(pid: pid, via: "axFocus", after: 0.15)
                self.scheduleRestackRefresh(after: 0.05)
            case .mainWindowChanged:
                if let main = self.accessibility.focusedWindowID(ofPID: pid),
                   self.stateCache.hiddenWindowIDs.contains(main) {
                    self.pollingScheduler.schedule(after: 0.15, trigger: .focus)
                } else {
                    self.pollIfUnseenWindow(pid: pid, via: "axMain", after: 0.15)
                }
                self.scheduleRestackRefresh(after: 0.05)
            }
        }
        axNotifications.onWindowCreated = { [weak self] pid, created in
            self?.noteWindowCreated(pid: pid, created: created)
        }

        tilingEngine.gapSize = config.gapSize
        tilingEngine.outerPadding = config.outerPadding
        tilingEngine.maxSplitsPerMonitor = config.maxSplitsPerMonitor
        tilingEngine.outerPaddingPerMonitor = config.outerPaddingPerMonitor
        scratchpad.tiledRegionInset = config.scratchpadRegionInset
        scratchpad.tileNewMembers = config.scratchpadTileByDefault
        focusBorder.isEnabled = config.showFocusBorder
        focusBorder.flashesOnFocus = config.focusBorderFlash
        focusBorder.setFloaterMarks(floaterMarks)
        focusBorder.primaryScreenHeight = displayManager.primaryScreenHeight
        focusBorder.fadeDurationSec = config.chromeFadeDurationSec
        focusBrackets.primaryScreenHeight = displayManager.primaryScreenHeight
        focusBrackets.applyAppearance(
            style: config.focusBracketStyle,
            color: config.resolvedFocusBracketColor.cgColor,
            radius: config.resolvedFocusBracketRadius,
            thickness: config.resolvedFocusBracketThickness,
            length: config.resolvedFocusBracketLength)
        focusBorder.refreshAppearance(
            focusColor: config.resolvedFocusBorderColor.cgColor,
            floatingColor: config.resolvedFloatingBorderColor.cgColor)
        dimmingOverlay.fadeDurationSec = config.chromeFadeDurationSec
        workspaceManager.disabledMonitors = config.disabledMonitors
        workspaceManager.workspaceMonitors = config.workspaceMonitors
        workspaceManager.workspaceMonitorsPerDisplaySet = config.workspaceMonitorsPerDisplaySet
        hotkeyManager.updateSuperKey(config.superKey)
        hotkeyManager.updateKeybinds(config.keybinds)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.isRunning else { return }
            self.workspaceManager.initializeMonitors()
            self.settledDisplayKey = LayoutSnapshotStore.displayKey(screens: self.displayManager.screens)
            let resuming = self.didRunInitialTile
            let initialWindows = resuming ? self.reconcileAfterResume() : self.snapshotAndTile()
            if !resuming {
                self.didRunInitialTile = true
                let key = LayoutSnapshotStore.displayKey(screens: self.displayManager.screens)
                let handoff = self.relaunchHandoffStore.take(displayKey: key)
                if handoff != nil, LayoutSnapshotStore.hasUnnamedDisplay(key) {
                    hyprLog(.notice, .lifecycle, "relaunch handoff: ignored, a display has no name in '\(key)'")
                } else if let handoff {
                    self.restoreRelaunchHandoff(handoff, windows: initialWindows)
                } else if self.config.restoreLayoutOnLaunch {
                    self.restoreLayoutSnapshot(manual: false, windows: initialWindows)
                }
            }
            AXNotificationService.activateInitialSubscriptions(
                initialWindows: initialWindows,
                attach: self.axNotifications.attachToRunningApps,
                subscribe: self.axNotifications.ensureWindowSubscriptions
            )
            self.pollingScheduler.start()
            if resuming {
                self.retileAfterNextPoll = true
                self.pollingScheduler.reconcileTick()
            }
            self.statusPresenter.dumpState(reason: resuming ? "resume" : "startup")
        }

        signal(SIGUSR1, SIG_IGN)
        let dumpSignal = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        dumpSignal.setEventHandler { [weak self] in self?.statusPresenter.dumpState(reason: "SIGUSR1") }
        dumpSignal.resume()
        dumpStateSignalSource = dumpSignal

        startMouseTracking()
        updateTrackpadSwipeTap()
        screenshotPicker.onChange = { [weak self] open in
            guard let self, self.isRunning else { return }
            if open {
                self.dimmingOverlay.hideImmediately()
            } else {
                self.refreshDimming()
            }
        }
        screenshotPicker.start()

        let wsnc = NSWorkspace.shared.notificationCenter
        universalControl = UniversalControlHold()
        watchUniversalControlInput(UniversalControlHold.inputStateName())
        noteUniversalControl(NSWorkspace.shared.frontmostApplication)
        #if DEBUG
        if debugUniversalControlObserver == nil {
            debugUniversalControlObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.jhayonline.OsXLand.debug.universalControlStandIn"), object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                if let raw = note.userInfo?["bundleID"] as? String {
                    let id = raw.isEmpty ? nil : raw
                    hyprLog(.notice, .focus, "debug: Universal Control stand-in = \(id ?? "none")")
                    self.universalControl.standInBundleID = id
                }
                if let name = note.userInfo?["inputStateName"] as? String {
                    let key = name.isEmpty ? UniversalControlHold.inputStateName() : name
                    hyprLog(.notice, .focus, "debug: Universal Control input state read from \(key)")
                    self.watchUniversalControlInput(key)
                }
            }
        }
        #endif
        wsnc.addObserver(self, selector: #selector(appDidActivate(_:)),
                         name: NSWorkspace.didActivateApplicationNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(appDidLaunch(_:)),
                         name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(appDidTerminate(_:)),
                         name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(appVisibilityChanged(_:)),
                         name: NSWorkspace.didHideApplicationNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(appVisibilityChanged(_:)),
                         name: NSWorkspace.didUnhideApplicationNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(appDidDeactivate(_:)),
                         name: NSWorkspace.didDeactivateApplicationNotification, object: nil)

        wsnc.addObserver(self, selector: #selector(systemInterruption(_:)),
                         name: NSWorkspace.didWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(systemInterruption(_:)),
                         name: NSWorkspace.screensDidWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(systemInterruption(_:)),
                         name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(systemInterruption(_:)),
                         name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(systemInterruption(_:)),
                         name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemInterruption(_:)),
            name: NSNotification.Name("com.apple.screenIsLocked"), object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemInterruption(_:)),
            name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil
        )
        keyboardArrivals.start()

        wsnc.addObserver(self, selector: #selector(activeSpaceDidChange(_:)),
                         name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(menuTrackingBegan),
            name: NSNotification.Name("com.apple.HIToolbox.beginMenuTrackingNotification"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(menuTrackingEnded),
            name: NSNotification.Name("com.apple.HIToolbox.endMenuTrackingNotification"),
            object: nil
        )

        NotificationCenter.default.addObserver(
            self, selector: #selector(retileAllRequested),
            name: .osXLandRetileAll, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(tiledDropPreviewWorkspacesChanged),
            name: .osXLandWorkspaceChanged, object: nil
        )

        if config.showNotch { notch.start() }

        if LogConfig.persistentFileLog {
            hyprLog(.notice, .lifecycle, "file log: \(DebugLogFile.shared.fileURL.path)")
        }
        hyprLog(.debug, .lifecycle, "started")
    }

    func stop(keepPauseShortcut: Bool = true) {
        statusExporter.clear(quitting: !keepPauseShortcut)
        isRunning = false
        superHeld = false
        focusBrackets.hide()
        admissionRecovery.cancelAll(reason: "stop")
        minimaRevalidation.cancelAll(reason: "stop")
        discovery.endSessionInterruption(evidence: "stop")
        driftMonitor.reset()
        dumpStateSignalSource?.cancel()
        dumpStateSignalSource = nil
        tiledDrag.cancel()
        tiledDrag.endTiledDropPreview()
        tiledDragFeedback.reset()
        tilingEngine.endAllMaximized()
        floatingController.forgetAllMaximized()
        _ = tilingEngine.beginLayoutGeneration()
        restoreAllWindows()
        axNotifications.detachAll()
        pollingScheduler.stop()
        discoveryFollowUp = DiscoveryFollowUp()
        unseenWindowWatch = UnseenWindowWatch()
        createdWalkGate.reset()
        screenshotPicker.stop()
        stopMouseTracking()
        watchUniversalControlInput(nil)
        if !keepPauseShortcut { hotkeyManager.stop() }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        keyboardArrivals.stop()
        focusBorder.hide()
        focusBorder.hideFloatingBorders()
        floaterStandIn.reset(reason: "stopped")
        standInPressTap.stop()
        trackpadSwipeTap.stop()
        standInStack = nil
        notch.stop()
        dimmingOverlay.hideAll()
        hyprLog(.debug, .lifecycle, "stopped")
    }

    private func restoreAllWindows() {
        let allWindows = accessibility.getAllWindows()
        let mainScreen = displayManager.screens.first
        let screenRect = mainScreen.map { displayManager.cgRect(for: $0) }
            ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)

        for (wid, ws) in workspaceManager.allWindowWorkspaces() {
            guard !workspaceManager.isWorkspaceVisible(ws) else { continue }
            guard let window = allWindows.first(where: { $0.windowID == wid }) else { continue }

            if stateCache.floatingWindowIDs.contains(wid),
               let saved = workspaceManager.savedFloatingFrame(for: wid) {
                window.placeFloating(saved, reason: "stop, floating frame",
                                     displayManager: displayManager)
            } else if let original = stateCache.originalFrames[wid] {
                window.placeFloating(original, reason: "stop, original frame",
                                     displayManager: displayManager)
            } else {
                let x = screenRect.origin.x + 50
                let y = screenRect.origin.y + 50
                let w = min(screenRect.width * 0.6, 1200)
                let h = min(screenRect.height * 0.6, 800)
                window.placeFloating(CGRect(x: x, y: y, width: w, height: h),
                                     reason: "stop, cascade onto the main screen",
                                     on: mainScreen, displayManager: displayManager)
            }
        }

        for wid in workspaceManager.pendingRevealFloaters(floating: stateCache.floatingWindowIDs) {
            guard let window = allWindows.first(where: { $0.windowID == wid }),
                  let saved = workspaceManager.savedFloatingFrame(for: wid) else { continue }
            if let frame = window.frame, displayManager.screens.contains(where: {
                frame.isSubstantiallyVisible(on: displayManager.cgRect(for: $0))
            }) { continue }
            window.placeFloating(saved, reason: "stop, reveal still pending", displayManager: displayManager)
        }

        hyprLog(.debug, .lifecycle, "all windows restored to visible positions")
    }

    @objc private func menuTrackingBegan(_ note: Notification) {
        mouseTracker.menuTrackingBegan()
    }

    @objc private func menuTrackingEnded(_ note: Notification) {
        mouseTracker.menuTrackingEnded()
    }

    private func startMouseTracking() {
        mouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            self?.noteUniversalControlPointer()
            self?.mouseTracker.handleMouseMove()
            self?.noteCursorScreen()
        }
        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return }
            if !Self.isOwnSyntheticEvent(event) {
                self.universalControl.notePress(at: ProcessInfo.processInfo.systemUptime)
            }
            self.mouseDragLifecycle.beginPress(superHeld: self.superHeld)
            self.stalePress.reset()
            self.mouseDownFloatingWindowID = 0
            self.mouseDownFloatingFrame = nil
            let downCG = TiledDragEvent.point(event: event,
                                              primaryHeight: self.displayManager.primaryScreenHeight)
            let downNS = self.displayManager.flippedY(downCG)
            self.mouseDownPointCG = downCG
            self.mouseTracker.invalidateWindowListCache()
            self.notePressedFloater()
            self.tiledDrag.handleMouseDown(at: downCG)
            self.armFloaterDrag()
            if self.mouseTracker.menuTracking {
                hyprLog(.notice, .mouse, "leftMouseDown with menuTracking=true — clearing stuck flag")
                self.mouseTracker.menuTrackingEnded()
            }
            let hit = self.mouseTracker.hitTest(at: downCG, maxAge: 0)
            if case .window = hit, !self.superHeld, !Self.isOwnSyntheticEvent(event) {
                self.showStandInsForPress(at: downCG)
            }
            if case .blocked = hit {
                hyprLog(.debug, .mouse, "click on a raised window of the front app — focus tracker left alone")
            } else {
                self.syncFocusTrackerToCursor(at: downNS, hit: hit)
            }
            self.realClickInProgress = false
            if case .window = hit, !self.superHeld, !Self.isOwnSyntheticEvent(event) {
                self.realClickInProgress = true
            }
            if self.scratchpad.isVisible {
                let cgPoint = self.displayManager.flippedY(downNS)
                self.scratchpad.handleMouseDown(atCG: cgPoint, synthetic: Self.isOwnSyntheticEvent(event),
                                                pressedAt: event.timestamp)
            }
        }
        mouseDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard let self = self else { return }
            self.mouseDragLifecycle.observeDrag(superHeld: self.superHeld)
            self.tiledDrag.updateTiledDropPreview(event)
            self.dimDrag.update(cursorCG: self.displayManager.flippedY(NSEvent.mouseLocation))
            guard self.preDragFocusedID == 0 else { return }
            guard let tid = self.focusBorder.trackedWindowID else { return }
            guard self.stateCache.floatingWindowIDs.contains(tid) else { return }
            self.preDragFocusedID = tid
            self.focusBorder.hide()
            if !self.scratchpad.isVisible { self.dimmingOverlay.hideAll() }
        }
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            let shouldDetectDrag = self?.mouseDraggedSinceDown ?? false
            let draggedFloatingID = self?.mouseDownFloatingWindowID ?? 0
            let draggedFloatingFrame = self?.mouseDownFloatingFrame
            var floaterDragged = false
            self?.tiledDrag.endTiledDropPreview()
            if shouldDetectDrag { self?.endMaximizeIfMoved() }
            if let self {
                let primaryHeight = self.displayManager.primaryScreenHeight
                let releasePoint = TiledDragEvent.point(event: event, primaryHeight: primaryHeight)
                let isDrag = TiledDragEvent.isDrag(from: self.mouseDownPointCG,
                                                   to: releasePoint,
                                                   sawDragEvent: shouldDetectDrag)
                let travel = TiledDragEvent.travel(from: self.mouseDownPointCG, to: releasePoint)
                hyprLog(.debug, .mouse, "gesture: sawDragEvent=\(shouldDetectDrag) "
                        + "travel=\(travel.map { String(format: "%.1f", Double($0)) } ?? "?") "
                        + "threshold=\(String(format: "%g", Double(TilingConfig.dragThresholdPx))) "
                        + "drag=\(isDrag)")
                floaterDragged = isDrag && draggedFloatingID != 0
                if isDrag {
                    self.noteTutorialTouch(Self.tutorialTouchTarget(draggedFloatingID: draggedFloatingID,
                                                                    pressedTileID: self.tiledDrag.pressedTileID,
                                                                    focusedID: self.focusController.lastFocusedID))
                }
                let release = TiledDragEvent.release(
                    event: event,
                    primaryHeight: primaryHeight,
                    sawDragEvent: isDrag,
                    swapRequested: self.mouseDragLifecycle.releaseRequestsSwap(superHeld: self.superHeld))
                self.tiledDrag.handleMouseUp(release)
                let wasRealClick = self.realClickInProgress
                self.realClickInProgress = false
                if wasRealClick, !isDrag, !release.swapRequested {
                    DispatchQueue.main.asyncAfter(deadline: .now() + FloatingWindowController.clickRaiseDelay) { [weak self] in
                        guard let self, self.isRunning, !self.mouseButtonDown else { return }
                        self.floatingController.raiseBehind()
                    }
                }
                self.scheduleRestackRefresh(after: 0.06)
            }
            self?.mouseDragLifecycle.finishPress()
            self?.mouseTracker.invalidateWindowListCache()
            self?.mouseDownPointCG = nil
            self?.mouseDownFloatingWindowID = 0
            self?.mouseDownFloatingFrame = nil
            self?.mouseDownFloatingCursorCG = nil
            if self?.dimDrag.isArmed == true {
                self?.dimDrag.finish()
            }
            if floaterDragged { self?.chromeFollow.noteFrameChange(draggedFloatingID) }
            if draggedFloatingID != 0 {
                let noteDrag = floaterDragged
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    self?.updatePositionCache()
                    if noteDrag {
                        self?.noteFloaterDrag(draggedFloatingID, from: draggedFloatingFrame)
                    }
                }
            }
            if let id = self?.preDragFocusedID, id != 0 {
                self?.preDragFocusedID = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self = self, let w = self.stateCache.cachedWindows[id] else { return }
                    self.updateFocusBorder(for: w)
                    self.refreshFloatingBorders()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.mouseTracker.refocusUnderCursor(afterMouseUp: true)
            }
        }
    }

    private func noteCursorScreen() {
        guard displayManager.screens.count > 1, cursorScreenWatch.noteMove() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + CursorScreenWatch.delay) { [weak self] in
            guard let self, let cursorScreen = self.displayManager.screenUnderCursor() else { return }
            let screen = self.workspaceManager.screenID(for: cursorScreen)
            guard self.cursorScreenWatch.check(screen: screen) else { return }
            if self.workspaceManager.workspaceForScreen(cursorScreen) != self.statusPresenter.lastSwitchedWorkspace {
                self.statusPresenter.lastSwitchedWorkspace = nil
            }
            self.statusExporter.noteChange()
            guard self.isRunning, MenuBarStyle.stored == .compact else { return }
            self.statusPresenter.updateMenuBarState()
        }
    }

    private func stopMouseTracking() {
        mouseDragLifecycle.resetForStop()
        if let m = mouseMoveMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseDownMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseDragMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseUpMonitor { NSEvent.removeMonitor(m) }
        mouseMoveMonitor = nil
        mouseDownMonitor = nil
        mouseDragMonitor = nil
        mouseUpMonitor = nil
        tiledDrag.endTiledDropPreview()
        mouseDownPointCG = nil
        mouseDownFloatingWindowID = 0
        mouseDownFloatingFrame = nil
        mouseDownFloatingCursorCG = nil
        realClickInProgress = false
        dimDrag.finish()
    }

    private func clearStalePress() {
        mouseDragLifecycle.finishPress()
        tiledDrag.cancel()
        tiledDrag.endTiledDropPreview()
        mouseDownPointCG = nil
        mouseDownFloatingWindowID = 0
        mouseDownFloatingFrame = nil
        mouseDownFloatingCursorCG = nil
        realClickInProgress = false
        dimDrag.finish()
        mouseTracker.invalidateWindowListCache()
    }

    static func isOwnSyntheticEvent(_ event: NSEvent) -> Bool {
        guard let cg = event.cgEvent else { return false }
        return cg.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
    }

    private func scheduleRestackRefresh(after delay: TimeInterval) {
        guard isRunning, !restackRefreshPending,
              config.dimInactiveWindows || floaterMarks != .none || floaterStandIn.isEnabled,
              stateCache.floatingWindowIDs.contains(where: workspaceManager.isWindowVisible) else { return }
        restackRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.restackRefreshPending = false
            guard self.isRunning, !self.mouseButtonDown,
                  !self.tiledDrag.isFinishingDrag else { return }
            let fid = self.focusBorder.trackedWindowID ?? self.focusController.lastFocusedID
            guard !self.isFullscreenSuppressed(focused: self.stateCache.cachedWindows[fid]) else { return }
            self.mouseTracker.invalidateWindowListCache()
            self.refreshFloatingBorders()
            self.refreshDimming(fullScreenCheckedFor: fid)
        }
    }

    private func chromeTracks(_ id: CGWindowID) -> Bool {
        guard isRunning, workspaceManager.isWindowVisible(id) else { return false }
        return stateCache.floatingWindowIDs.contains(id)
            || focusBorder.trackedWindowID == id
            || (focusBrackets.isVisible && focusBrackets.trackedWindowID == id)
            || focusBorder.errorFeedbackTarget == id
    }

    private func followMovedWindows(_ ids: [CGWindowID]) -> [CGWindowID] {
        var notMoved: [CGWindowID] = []
        for id in ids where chromeTracks(id) {
            guard let frame = WindowStacking.bounds(of: id), frame.width > 1, frame.height > 1 else { continue }
            floaterStandIn.follow(id, to: frame)
            let drawn = [focusBorder.floaterOutlineFrame(id),
                         focusBorder.trackedWindowID == id ? focusBorder.frame : nil,
                         focusBrackets.isVisible && focusBrackets.trackedWindowID == id ? focusBrackets.frame : nil,
                         focusBorder.errorFeedbackTarget == id ? focusBorder.frame : nil]
            guard drawn.contains(where: { $0 != nil }) else { continue }
            guard drawn.contains(where: { $0 != nil && $0 != frame }) else {
                notMoved.append(id)
                continue
            }
            if drawn[0] != nil { focusBorder.followFloater(id, to: frame) }
            if drawn[1] != nil { focusBorder.updatePosition(frame) }
            if drawn[2] != nil { focusBrackets.updatePosition(frame) }
            if drawn[3] != nil { focusBorder.followErrorFlash(id, to: frame) }
        }
        return notMoved
    }

    private func settleMovedWindows() {
        guard isRunning, !mouseButtonDown, !tiledDrag.isFinishingDrag else { return }
        let fid = focusBorder.trackedWindowID ?? focusController.lastFocusedID
        guard !isFullscreenSuppressed(focused: stateCache.cachedWindows[fid]) else { return }
        mouseTracker.invalidateWindowListCache()
        refreshFloatingBorders()
        refreshDimming(fullScreenCheckedFor: fid)
    }

    private func clearMarksForTileAttempt(_ window: HyprWindow) {
        let id = window.windowID
        let plan = TileAttemptChrome.clearing(id, borderTrackedID: focusBorder.trackedWindowID,
                                              bracketsTrackedID: focusBrackets.trackedWindowID,
                                              errorFlashID: focusBorder.errorFeedbackTarget,
                                              scrimShowing: scratchpad.isVisible)
        if plan.outline { focusBorder.dropFloatingBorder(for: id) }
        floaterStandIn.hide(id, reason: "tile attempt")
        if plan.border || plan.errorFlash { focusBorder.hide(fade: false) }
        if plan.brackets { focusBrackets.hide(fade: false) }
        if plan.dim { dimmingOverlay.hideImmediately() }
        CATransaction.flush()
    }

    private func focusForFFM(_ window: HyprWindow) {
        if scratchpad.isVisible && !scratchpad.isSummoned(window.windowID) { return }

        _ = universalControlHoldsKeyboard()
        if universalControl.hoverFocus(window.windowID) == .visualOnly {
            hyprLog(.debug, .focus, "ffm \(window.windowID): front switch waits for Universal Control")
            updateFocusBorder(for: window)
            return
        }

        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        lastHoverFrontAt = ProcessInfo.processInfo.systemUptime
        let start = lastHoverFrontAt
        tiledFocusRouter.focus(window, reason: "ffm", fallback: .activateAndClick)
        let focused = ProcessInfo.processInfo.systemUptime
        updateFocusBorder(for: window)
        let ms = { (a: TimeInterval, b: TimeInterval) in Int(((b - a) * 1000).rounded()) }
        hyprLog(.debug, .focus, "ffm \(window.windowID): focus \(ms(start, focused))ms, "
                + "chrome \(ms(focused, ProcessInfo.processInfo.systemUptime))ms")
    }

    func modalPopUp(holding window: HyprWindow) -> HyprWindow? {
        guard window.popUp?.isModal != true else { return nil }
        return Self.modalHolder(of: window, among: stateCache.cachedWindows.values,
                                known: stateCache.knownWindowIDs, hidden: stateCache.hiddenWindowIDs,
                                isStillModal: { $0.isStillModal })
    }

    static func modalHolder<S: Sequence>(of window: HyprWindow, among windows: S,
                                         known: Set<CGWindowID>, hidden: Set<CGWindowID>,
                                         isStillModal: (HyprWindow) -> Bool) -> HyprWindow?
    where S.Element == HyprWindow {
        guard window.popUp?.isModal != true else { return nil }
        return windows.filter {
            $0.ownerPID == window.ownerPID && $0.windowID != window.windowID && $0.popUp?.isModal == true
                && known.contains($0.windowID) && !hidden.contains($0.windowID)
        }.sorted { $0.windowID > $1.windowID }.first(where: isStillModal)
    }

    private func isFullscreenSuppressed(focused window: HyprWindow?) -> Bool {
        if let w = window, w.isFullscreen { return true }
        if let app = NSWorkspace.shared.frontmostApplication {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appEl, AccessibilityManager.discoveryMessagingTimeout)
            var focusedRaw: AnyObject?
            let err = AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRaw)
            if Self.fullScreenCheckAnswered(err), let focusedEl = focusedRaw {
                AXUIElementSetMessagingTimeout(focusedEl as! AXUIElement, AccessibilityManager.discoveryMessagingTimeout)
                var fsRaw: AnyObject?
                let fsErr = AXUIElementCopyAttributeValue(focusedEl as! AXUIElement, "AXFullScreen" as CFString, &fsRaw)
                if Self.fullScreenCheckAnswered(fsErr), let n = fsRaw as? NSNumber, n.boolValue {
                    return true
                }
            }
        }
        return false
    }

    static func fullScreenCheckAnswered(_ error: AXError) -> Bool {
        AXFault.classify(error, .read) == .none
    }

    private func updateFocusBorder(for window: HyprWindow) {
        if isFullscreenSuppressed(focused: window) {
            focusBorder.hide()
            focusBorder.hideFloatingBorders()
            floaterStandIn.hideAll(reason: "full screen")
            focusBrackets.hide()
            dimmingOverlay.hideAll()
            return
        }
        let drawnFrame = window.onScreenFrame()
        if superHeld, let frame = drawnFrame {
            focusBrackets.applyAppearance(
                style: config.focusBracketStyle,
                color: focusMarkColor(for: window.windowID),
                radius: config.resolvedFocusBracketRadius,
                thickness: config.resolvedFocusBracketThickness,
                length: config.resolvedFocusBracketLength)
            focusBrackets.show(around: frame, windowID: window.windowID,
                               glide: focusGlide.traversal(from: focusBrackets.frame, to: frame))
            focusGlide.startTraversal()
        }
        if config.showFocusBorder, let frame = drawnFrame {
            focusBorder.accentCGColor = stateCache.floatingWindowIDs.contains(window.windowID)
                ? config.resolvedFloatingBorderColor.cgColor
                : config.resolvedFocusBorderColor.cgColor
            focusBorder.show(around: frame, windowID: window.windowID,
                             glide: focusGlide.traversal(from: focusBorder.frame, to: frame))
            focusGlide.startTraversal()
            refreshFloatingBorders()
        } else {
            focusBorder.hidePersistentBorder()
            refreshFloatingBorders()
        }
        refreshDimming(focusedID: window.windowID, fullScreenCheckedFor: window.windowID)
    }

    private func showFocusBracketsForCurrentFocus() {
        let fid = focusBorder.trackedWindowID ?? focusController.lastFocusedID
        guard fid != 0, let window = stateCache.cachedWindows[fid] else { return }
        if isFullscreenSuppressed(focused: window) { return }
        guard let frame = window.onScreenFrame() else { return }
        focusBrackets.applyAppearance(
            style: config.focusBracketStyle,
            color: focusMarkColor(for: fid),
            radius: config.resolvedFocusBracketRadius,
            thickness: config.resolvedFocusBracketThickness,
            length: config.resolvedFocusBracketLength)
        focusBrackets.show(around: frame, windowID: fid)
    }

    private func reassertFocusBorderAfterSuperRelease() {
        guard isRunning, config.enabled, floaterMarks != .none else { return }
        refreshFloatingBorders()
        guard Self.permitsSuperReleaseReassert(
            isRunning: isRunning,
            enabled: config.enabled,
            showFocusBorder: config.showFocusBorder) else { return }

        guard let tid = focusBorder.trackedWindowID,
              stateCache.floatingWindowIDs.contains(tid) else { return }

        func reassert() {
            guard Self.permitsSuperReleaseReassert(
                isRunning: isRunning,
                enabled: config.enabled,
                showFocusBorder: config.showFocusBorder) else { return }
            if let window = stateCache.cachedWindows[tid] {
                window.isFloating = true
                updateFocusBorder(for: window)
                refreshFloatingBorders()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            reassert()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            reassert()
        }
    }

    static func permitsSuperReleaseReassert(
        isRunning: Bool,
        enabled: Bool,
        showFocusBorder: Bool
    ) -> Bool {
        isRunning && enabled && showFocusBorder
    }

    private static func scrimFill(intensity: CGFloat) -> NSColor {
        let tintA: CGFloat = 0.04
        let m = NSColor.hyprMagenta.usingColorSpace(.sRGB) ?? .magenta
        let outA = tintA + intensity * (1 - tintA)
        let scale = tintA / outA
        return NSColor(srgbRed: m.redComponent * scale,
                       green: m.greenComponent * scale,
                       blue: m.blueComponent * scale,
                       alpha: outA)
    }

    private func refreshDimming(focusedID: CGWindowID? = nil,
                                tiledRectsOverride: [CGWindowID: CGRect]? = nil,
                                fullScreenCheckedFor: CGWindowID? = nil) {
        if screenshotPicker.isOpen {
            dimmingOverlay.hideImmediately()
            return
        }
        if scratchpad.isVisible {
            dimmingOverlay.enabled = true
            dimmingOverlay.panelLevel = .normal
            dimmingOverlay.fillOverride = Self.scrimFill(intensity: ScratchpadController.scrimIntensity)
            dimmingOverlay.setIntensity(ScratchpadController.scrimIntensity)
            dimmingOverlay.primaryScreenHeight = displayManager.primaryScreenHeight
            var screenCovers: [CGWindowID: CGRect] = [:]
            for (i, screen) in displayManager.screens.enumerated() {
                screenCovers[CGWindowID(UInt32.max - 1 - UInt32(i))] = displayManager.cgRect(for: screen)
            }
            dimmingOverlay.update(
                focusedID: CGWindowID(UInt32.max),
                tiledRects: screenCovers,
                floatingRects: [:],
                screens: displayManager.screens
            )
            return
        }
        dimmingOverlay.fillOverride = nil
        let fid = focusedID ?? focusBorder.trackedWindowID ?? focusController.lastFocusedID
        let focusedWindow = stateCache.cachedWindows[fid]
        if fullScreenCheckedFor != fid, isFullscreenSuppressed(focused: focusedWindow) {
            dimmingOverlay.hideAll()
            return
        }
        dimmingOverlay.enabled = config.dimInactiveWindows
        dimmingOverlay.panelLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        dimmingOverlay.setIntensity(CGFloat(config.dimIntensity))
        dimmingOverlay.primaryScreenHeight = displayManager.primaryScreenHeight
        let tiles = tiledRectsOverride ?? currentTiledRects()
        let floaters = floatingFrames(from: Array(stateCache.cachedWindows.values),
                                      listed: listedFrames(), expandedBy: 2)
        dimmingOverlay.update(
            focusedID: fid,
            tiledRects: tiles,
            floatingRects: floaters,
            floatingOccluders: floaterOccluders(floaters, tiles: tiles),
            screens: displayManager.screens
        )
    }

    private func floaterOccluders(_ floaters: [CGWindowID: CGRect],
                                  tiles: [CGWindowID: CGRect]) -> [CGWindowID: [CGRect]] {
        guard !floaters.isEmpty, config.dimInactiveWindows,
              let windows = mouseTracker.stackedWindows() else { return [:] }
        let standIns = floaterStandIn.shownIDs
        return WindowStacking.occluders(ofFloaters: floaters, covers: tiles, in: windows)
            .filter { !standIns.contains($0.key) }
    }

    private func wireFloaterStandIn() {
        floaterStandIn.primaryScreenHeight = { [weak self] in self?.displayManager.primaryScreenHeight ?? 0 }
        floaterStandIn.outlineWindowNumber = { [weak self] id in self?.focusBorder.floaterOutlineWindowNumber(id) }
        floaterStandIn.outlineColor = { [weak self] in
            self?.config.resolvedFloatingBorderColor.cgColor ?? NSColor.systemPurple.cgColor
        }
        floaterStandIn.readTitle = { [weak self] id in self?.stateCache.cachedWindows[id]?.title }
        floaterStandIn.focusFloater = { [weak self] id in self?.focusFloaterForStandIn(id) ?? false }
        floaterStandIn.coverState = { [weak self] id in self?.standInCoverState(id) ?? .gone }
        floaterStandIn.handOffFinished = { [weak self] in self?.scheduleRestackRefresh(after: 0.06) }
        floaterStandIn.isOn = { [weak self] in self?.config.keepFloatingWindowsInFront ?? false }
        floaterStandIn.holdEnded = { [weak self] in self?.scheduleRestackRefresh(after: 0) }
        floaterStandIn.panelsChanged = { [weak self] in self?.updatePressZones() }
        floaterStandIn.chromeChanged = { [weak self] in self?.refreshFloaterChromeNow() }
        standInPressTap.onPress = { [weak self] tile, ids, windowNumbers in
            guard let self else { return }
            if self.isRunning, let stack = self.mouseTracker.stackedWindows() {
                let frames = self.standInCandidates(windows: nil, stack: stack)
                self.floaterStandIn.showPredicted(ids, floaters: self.standInInfo(ids, frames: frames, windows: nil),
                                                  trigger: "mouseDown on tile \(tile)")
            }
            for number in self.floaterStandIn.panelsDown(among: windowNumbers) {
                StandInPressTap.setAlpha(number, 0)
            }
        }
        floatingController.repairsSuspended = { [weak self] in
            guard let self else { return false }
            return self.floaterStandIn.isEnabled && !FloaterStandInMode.debugKeepsRepairs()
        }
    }

    private func standInCandidates(windows: [HyprWindow]?, stack: [StackedWindow])
        -> [CGWindowID: CGRect] {
        floatingFrames(from: windows ?? Array(stateCache.cachedWindows.values), listed: Self.listedFrames(stack))
            .filter { standInBlock($0.key, in: stack) == nil }
    }

    private func standInBlock(_ id: CGWindowID, in stack: [StackedWindow]) -> StandInBlock? {
        let excluded = stateCache.popupWindowIDs.union(scratchpad.contains(id) ? [id] : [])
        return FloaterStandInPlan.standInBlock(id, floating: stateCache.floatingWindowIDs,
                                               hidden: stateCache.hiddenWindowIDs,
                                               excluded: excluded, in: stack)
    }

    private func dropStandInsNoLongerAllowed(_ reason: String, again: Bool = true) {
        guard isRunning, floaterStandIn.isEnabled, let stack = WindowStacking.onScreen() else { return }
        for id in floaterStandIn.keptFrames.keys {
            if let block = standInBlock(id, in: stack) {
                floaterStandIn.forget(id, reason: "\(reason): \(block.rawValue)")
            }
        }
        guard again else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.dropStandInsNoLongerAllowed(reason, again: false)
        }
    }

    private func standInInfo(_ ids: Set<CGWindowID>, frames: [CGWindowID: CGRect],
                             windows: [HyprWindow]?) -> [CGWindowID: FloaterStandIn.Floater] {
        var infos: [CGWindowID: FloaterStandIn.Floater] = [:]
        for id in ids {
            guard let frame = frames[id],
                  let w = stateCache.cachedWindows[id] ?? windows?.first(where: { $0.windowID == id }) else { continue }
            infos[id] = FloaterStandIn.Floater(id: id, frame: frame, pid: w.ownerPID, title: nil)
        }
        return infos
    }

    private func listedTiles(_ listed: [CGWindowID: CGRect]) -> [CGWindowID: CGRect] {
        var tiles: [CGWindowID: CGRect] = [:]
        for (id, cached) in stateCache.tiledPositions { tiles[id] = listed[id] ?? cached }
        return tiles
    }

    private var standInStack: (tiles: [CGWindowID: CGRect], frames: [CGWindowID: CGRect],
                               atRisk: Set<CGWindowID>)?

    private func refreshStandIns(windows: [HyprWindow]? = nil) {
        guard floaterStandIn.isEnabled else {
            if standInPressTap.isRunning { standInPressTap.stop() }
            return
        }
        guard isRunning, !scratchpad.isVisible, !displayTransitionPending else {
            floaterStandIn.hideAll(reason: scratchpad.isVisible ? "scratchpad" : "not running")
            return
        }
        if !standInPressTap.isRunning { standInPressTap.start() }
        guard let stack = mouseTracker.stackedWindows() else { return }
        let frames = standInCandidates(windows: windows, stack: stack)
        let tiles = currentTiledRects()
        let covered = FloaterStandInPlan.covered(floaters: frames, tiles: tiles, in: stack)
        let atRisk = FloaterStandInPlan.atRisk(floaters: frames, tiles: tiles, in: stack)
        standInStack = (tiles, frames, atRisk)
        for id in floaterStandIn.keptFrames.keys {
            if let block = standInBlock(id, in: stack) { floaterStandIn.forget(id, reason: "refresh: \(block.rawValue)") }
        }
        floaterStandIn.apply(covered: covered, atRisk: atRisk,
                             floaters: standInInfo(covered.union(atRisk), frames: frames, windows: windows),
                             known: stateCache.floatingWindowIDs)
        updatePressZones()
    }

    private func updatePressZones() {
        guard let seen = standInStack else { return }
        let warm = floaterStandIn.warmPanels()
        var zones: [StandInPressTap.Zone] = []
        for (tile, tileFrame) in seen.tiles {
            let ids = seen.atRisk.filter { id in
                warm[id] != nil && seen.frames[id].map { WindowStacking.overlaps($0, tileFrame) } == true
            }
            guard !ids.isEmpty else { continue }
            zones.append(.init(tileID: tile, tileFrame: tileFrame,
                               panels: Dictionary(uniqueKeysWithValues: ids.compactMap { id in warm[id].map { (id, $0) } })))
        }
        standInPressTap.update(zones: zones, floaterIDs: Set(seen.frames.keys))
    }

    private func showStandInsForPress(at point: CGPoint) {
        guard isRunning, floaterStandIn.isEnabled, !scratchpad.isVisible,
              let stack = mouseTracker.stackedWindows() else { return }
        let listed = Self.listedFrames(stack)
        let frames = standInCandidates(windows: nil, stack: stack)
        guard !frames.isEmpty else { return }
        guard let press = FloaterStandInPlan.coveredByPress(
            at: point, in: stack, floaters: frames, tiles: listedTiles(listed),
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            ownPID: getpid(), mouseTarget: mouseTracker.mouseTargetAt) else { return }
        floaterStandIn.showPredicted(press.floaters,
                                     floaters: standInInfo(press.floaters, frames: frames, windows: nil),
                                     trigger: "press monitor on tile \(press.tile)")
    }

    private func showStandInsBeforeFocus(_ target: HyprWindow, trigger: String) {
        guard isRunning, floaterStandIn.isEnabled, !scratchpad.isVisible else { return }
        if stateCache.floatingWindowIDs.contains(target.windowID) {
            floaterStandIn.reveal(target.windowID, trigger: "\(trigger) of the floater")
            markFloaterOrderUnsettled(target.windowID, reason: trigger)
            return
        }
        guard let stack = WindowStacking.onScreen() else { return }
        let listed = Self.listedFrames(stack)
        guard let tileFrame = listed[target.windowID] ?? target.cachedFrame else { return }
        let onScreen = Set(stack.filter(\.isVisible).map(\.windowID))
        let frames = standInCandidates(windows: nil, stack: stack)
        let ids = Set(frames.filter { onScreen.contains($0.key) && WindowStacking.overlaps($0.value, tileFrame) }.keys)
        guard !ids.isEmpty else { return }
        floaterStandIn.showPredicted(ids, floaters: standInInfo(ids, frames: frames, windows: nil),
                                     trigger: "\(trigger) of tile \(target.windowID)", requireWarm: true)
    }

    private func standInCoverState(_ id: CGWindowID) -> FloaterStandIn.CoverState {
        guard let stack = WindowStacking.onScreen(),
              let window = stack.first(where: { $0.windowID == id }), window.isVisible,
              let frame = window.bounds else { return .gone }
        let tiles = listedTiles(Self.listedFrames(stack))
        return FloaterStandInPlan.covered(floaters: [id: frame], tiles: tiles, in: stack).contains(id)
            ? .covered : .onTop
    }

    private func focusFloaterForStandIn(_ id: CGWindowID) -> Bool {
        guard isRunning, let w = stateCache.cachedWindows[id] else { return false }
        markFloaterOrderUnsettled(id, reason: "hand-off")
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        suppressions.suppress(.activationSwitch, for: SuppressionDelay.activationSwitch)
        w.focus()
        focusController.recordFocus(id, reason: "stand-in")
        updateFocusBorder(for: w)
        return true
    }

    private var tiledRectsMemo: (rects: [CGWindowID: CGRect], at: TimeInterval)?

    private func currentTiledRects() -> [CGWindowID: CGRect] {
        let now = ProcessInfo.processInfo.systemUptime
        if let memo = tiledRectsMemo, now - memo.at < 0.05 {
            return memo.rects
        }
        var rects: [CGWindowID: CGRect] = [:]
        for id in stateCache.tiledPositions.keys {
            if let w = stateCache.cachedWindows[id], let live = w.frame ?? w.cachedFrame {
                rects[id] = live
            } else if let fallback = stateCache.tiledPositions[id] {
                rects[id] = fallback
            }
        }
        tiledRectsMemo = (rects, now)
        return rects
    }

    func handleAction(_ action: Action) {
        discovery.endSessionInterruption(evidence: "action")
        if tutorialTouched != nil, Self.actionTouchesWindow(action) {
            noteTutorialTouch(focusController.lastFocusedID)
        }
        if action != .showWindowRules { windowRulesOverlay.noteOtherAction() }
        let decision = ActionPolicy.decide(action,
                                           displayTransitionPending: displayTransitionPending,
                                           scratchpadVisible: scratchpad.isVisible)
        if decision.cancelsRecovery {
            admissionRecovery.cancelAll(reason: "later press")
        }
        let glides = armFocusGlide(for: action)
        defer { if glides { disarmFocusGlide() } }
        switch decision.outcome {
        case .toggleOverview:
            let overview = statusPresenter.workspaceOverviewSnapshots()
            workspaceOverview.toggle(snapshots: overview.workspaces, scratchpad: overview.scratchpad,
                                     customScratchpads: overview.customScratchpads)
        case .dropMidDisplayTransition:
            hyprLog(.notice, .lifecycle, "workspace action dropped mid-display-transition")
            NSSound.beep()
        case .scratchpad(let route):
            switch route {
            case .ejectThenDispatch:
                if !scratchpad.ejectFocusedWindow() {
                    scratchpad.hide(reason: .workspaceAction)
                }
                actionDispatcher.dispatch(action)
            case .hideThenDispatch:
                scratchpad.hide(reason: .workspaceAction)
                actionDispatcher.dispatch(action)
            case .refuse:
                NSSound.beep()
            case .toggleMember:
                if !scratchpad.toggleTilingOfFocusedMember() {
                    scratchpad.sendFocusedWindow()
                }
            case .cycleSummoned:
                scratchpad.cycleSummoned()
            case .focusMemberElseDispatch(let bundleID):
                if !scratchpad.focusMember(ofBundleID: bundleID) {
                    actionDispatcher.dispatch(action)
                }
            }
        case .dispatch:
            actionDispatcher.dispatch(action)
        }
    }

    private func armFocusGlide(for action: Action) -> Bool {
        guard focusGlide.arm(for: action, enabled: config.animateFocusIndicator) else { return false }
        focusGlide.primaryScreenHeight = displayManager.primaryScreenHeight
        focusGlide.brackets = focusBrackets
        focusGlide.border = focusBorder
        tilingEngine.onTeleportWillWrite = { [weak self] in self?.focusGlide.willWrite($0) }
        return true
    }

    private func disarmFocusGlide() {
        tilingEngine.onTeleportWillWrite = nil
        focusGlide.disarm()
    }

    private func handleDisabledMonitorChange() {
        let allWindows = accessibility.getAllWindows()

        for screen in displayManager.screens where workspaceManager.isMonitorDisabled(screen) {
            for w in allWindows {
                guard let wScreen = displayManager.screen(for: w),
                      wScreen == screen else { continue }
                if let ws = workspaceManager.workspaceFor(w.windowID) {
                    tilingEngine.removeWindow(w, fromWorkspace: ws)
                    workspaceManager.removeWindow(w.windowID)
                }
                if !stateCache.floatingWindowIDs.contains(w.windowID) {
                    stateCache.setFloating(true, window: w)
                    hyprLog(.debug, .lifecycle, "disabled monitor change: floated '\(w.title ?? "?")'")
                }
            }
        }

        for screen in displayManager.screens where !workspaceManager.isMonitorDisabled(screen) {
            for w in allWindows {
                guard let wScreen = displayManager.screen(for: w),
                      wScreen == screen else { continue }
                if stateCache.floatingWindowIDs.contains(w.windowID) && workspaceManager.workspaceFor(w.windowID) == nil {
                    stateCache.setFloating(false, window: w)
                    hyprLog(.debug, .lifecycle, "re-enabled monitor: unfloated '\(w.title ?? "?")'")
                }
            }
        }

        reconcileAfterDisplayChange()
    }

    @discardableResult
    func snapshotAndTile() -> [HyprWindow] {
        let allWindows = accessibility.getAllWindows()
        placement.classifyAndAssign(allWindows)
        placement.distributeWindowsAcrossWorkspaces(allWindows)
        tilingEngine.dropMisassignedMembers(workspaceFor: workspaceManager.workspaceFor)
        tileAllVisibleSpaces()
        return allWindows
    }

    private func reconcileAfterDisplayChange(restoreSavedLayout: Bool = false) {
        admissionRecovery.cancelAll(reason: "display change")
        driftMonitor.reset()
        minimaRevalidation.cancelAll(reason: "display change")
        workspaceManager.initializeMonitors()
        tilingEngine.handleDisplayChange(
            currentScreens: displayManager.screens,
            homeScreenForWorkspace: { [weak self] ws in
                self?.workspaceManager.homeScreenForWorkspace(ws)
            }
        )
        admissionRecovery.noteDropped(tilingEngine.takeFitDrops())
        let allWindows = accessibility.getAllWindows()
        placement.classifyAndAssign(allWindows)
        placement.reparkHiddenWorkspaceWindows(allWindows)
        tileAllVisibleSpaces(windows: allWindows)
        if restoreSavedLayout {
            restoreLayoutSnapshot(manual: false, windows: allWindows)
        }
    }

    private func reconcileAfterResume() -> [HyprWindow] {
        tilingEngine.handleDisplayChange(
            currentScreens: displayManager.screens,
            homeScreenForWorkspace: { [weak self] ws in
                self?.workspaceManager.homeScreenForWorkspace(ws)
            },
            source: "resume"
        )
        admissionRecovery.noteDropped(tilingEngine.takeFitDrops())
        let allWindows = accessibility.getAllWindows()
        placement.prepareResume(allWindows)
        hyprLog(.notice, .lifecycle, "resume: \(allWindows.count) windows listed, workspaces kept"
                + " — the next poll admits, drops and holds, then retiles")
        return allWindows
    }

    @discardableResult
    private func saveLayoutSnapshot(manual: Bool, displayKey: String? = nil) -> Bool {
        let key = displayKey ?? LayoutSnapshotStore.displayKey(screens: displayManager.screens)
        let workspaces = layoutRestorer.capture()
        guard !workspaces.isEmpty else {
            hyprLog(.debug, .lifecycle, "layout save skipped — no tiled windows for '\(key)'")
            if manual { showLayoutHUD(title: "Nothing to save", detail: "No tiled windows", failed: true) }
            return false
        }
        do {
            let saved = try layoutStore.save(displayKey: key, workspaces: workspaces, manual: manual)
            if manual, saved {
                let count = workspaces.reduce(0) { $0 + $1.refs.count }
                showLayoutHUD(title: "Saved", detail: "\(count) window\(count == 1 ? "" : "s")", failed: false)
            } else if manual {
                let detail = LayoutSnapshotStore.hasUnnamedDisplay(key)
                    ? "A display has no name yet" : "No free snapshot slot"
                showLayoutHUD(title: "Couldn't save", detail: detail, failed: true)
            }
            return saved
        } catch {
            if manual { showLayoutHUD(title: "Couldn't save", detail: "The snapshot file couldn't be written", failed: true) }
            return false
        }
    }

    @discardableResult
    private func restoreLayoutSnapshot(manual: Bool, windows: [HyprWindow]? = nil) -> Bool {
        let key = LayoutSnapshotStore.displayKey(screens: displayManager.screens)
        if LayoutSnapshotStore.hasUnnamedDisplay(key) {
            hyprLog(.notice, .lifecycle,
                    "layout restore '\(key)' (\(manual ? "manual" : "auto")) skipped — a display has no name")
            if manual { showLayoutHUD(title: "Couldn't restore", detail: "A display has no name yet", failed: true) }
            return false
        }
        let snapshot = layoutStore.snapshot(for: key)
        let allWindows = snapshot == nil ? [] : (windows ?? accessibility.getAllWindows())
        let outcome = layoutRestorer.restore(snapshot, windows: allWindows)
        if !outcome.rebuilt.isEmpty { updatePositionCache(windows: allWindows) }

        hyprLog(outcome.hasSnapshot ? .notice : .debug, .lifecycle,
                "layout restore '\(key)' (\(manual ? "manual" : "auto")): \(outcome.logSummary)")
        if manual {
            let hud = outcome.hud
            showLayoutHUD(title: hud.title, detail: hud.detail, failed: hud.failed)
        }
        return outcome.hasSnapshot
    }

    private var layoutRestorer: LayoutRestorer {
        layoutRestorer(ref: { [weak self] in self?.windowRef(for: $0) })
    }

    private func layoutRestorer(ref: @escaping (HyprWindow) -> SavedWindowRef?) -> LayoutRestorer {
        LayoutRestorer(
            engine: tilingEngine, orchestrator: workspaceOrchestrator,
            workspaceManager: workspaceManager, stateCache: stateCache,
            recovery: admissionRecovery,
            isScratchpad: { [scratchpad = scratchpad!] in scratchpad.contains($0) },
            ref: ref)
    }

    func isFullscreenAppInFront() -> Bool {
        isFullscreenSuppressed(focused: nil)
    }

    func saveRelaunchHandoff() {
        guard isRunning else { return }
        let handoff = currentDesk()
        if LayoutSnapshotStore.hasUnnamedDisplay(handoff.displayKey) {
            hyprLog(.notice, .lifecycle, "relaunch handoff not saved — a display has no name in '\(handoff.displayKey)'")
            return
        }
        do {
            try relaunchHandoffStore.write(handoff)
            let tiled = handoff.workspaces.reduce(0) { $0 + $1.refs.count }
            hyprLog(.notice, .lifecycle, "relaunch handoff saved: \(tiled) tiled on \(handoff.workspaces.count) workspaces,"
                    + " \(handoff.floaters.count) floating, \(handoff.scratchpad.count) in the scratchpad,"
                    + " showing \(handoff.visibleWorkspaces)")
        } catch {
            hyprLog(.warning, .lifecycle, "relaunch handoff not written: \(error)")
        }
    }

    private var tutorialTouched: Set<CGWindowID>?

    private func noteTutorialTouch(_ id: CGWindowID?) {
        guard let id, tutorialTouched != nil else { return }
        tutorialTouched?.insert(id)
    }

    static func actionTouchesWindow(_ action: Action) -> Bool {
        !untouchingActions.contains(ActionDispatcher.discriminator(for: action))
    }

    static func restorableIDs(_ ids: [CGWindowID], touched: Set<CGWindowID>,
                              fullScreen: Set<CGWindowID>) -> [CGWindowID] {
        ids.filter { !touched.contains($0) && !fullScreen.contains($0) }
    }

    static func tutorialTouchTarget(draggedFloatingID: CGWindowID, pressedTileID: CGWindowID?,
                                    focusedID: CGWindowID) -> CGWindowID {
        if draggedFloatingID != 0 { return draggedFloatingID }
        return pressedTileID ?? focusedID
    }

    private static let untouchingActions: Set<String> = [
        "switchWorkspace", "cycleWorkspace", "focusDirection", "cycleWindowFocus", "focusFloating", "focusMenuBar",
        "showKeybinds", "showWorkspaceOverview", "showWindowRules", "toggleTiling", "retileAll",
        "saveLayout", "restoreLayout", "toggleScratchpad", "toggleCustomScratchpad", "launchApp", "runCommand",
    ]

    func closeOwnPanels() {
        keybindOverlay.close()
        windowRulesOverlay.close(restoringFocus: false)
        workspaceOverview.close()
    }

    func snapshotDeskForTutorial() {
        guard isRunning else { return }
        tutorialTouched = []
        pendingDeskRestore = nil
        let desk = currentDesk()
        do {
            try RelaunchHandoffStore.tutorialDesk.write(desk)
            hyprLog(.notice, .lifecycle, "tutorial desk saved: \(desk.workspaces.reduce(0) { $0 + $1.refs.count }) tiled,"
                    + " \(desk.floaters.count) floating, \(desk.scratchpad.count) in the scratchpad, showing \(desk.visibleWorkspaces)")
        } catch {
            hyprLog(.warning, .lifecycle, "tutorial desk not written: \(error)")
        }
    }

    func restoreDeskAfterTutorial() {
        let touched = tutorialTouched ?? []
        tutorialTouched = nil
        putDeskBack(touched: touched, attempts: 0)
    }

    private var pendingDeskRestore: (touched: Set<CGWindowID>, attempts: Int)?
    static let deskRestoreFullScreenRetries = 3

    enum DeskRestoreGate: Equatable {
        case wait(unknown: [CGWindowID])
        case proceed(fullScreen: Set<CGWindowID>)
    }

    static func deskRestoreGate(fullScreen states: [(CGWindowID, Bool?)], touched: Set<CGWindowID>,
                                attempts: Int, retries: Int) -> DeskRestoreGate {
        let unknown = states.filter { $0.1 == nil && !touched.contains($0.0) }.map(\.0)
        if !unknown.isEmpty, attempts < retries { return .wait(unknown: unknown) }
        return .proceed(fullScreen: Set(states.filter { $0.1 != false }.map(\.0)))
    }

    private func putDeskBack(touched: Set<CGWindowID>, attempts: Int) {
        pendingDeskRestore = nil
        let key = LayoutSnapshotStore.displayKey(screens: displayManager.screens)
        let all = accessibility.getAllWindows()
        let states = all.map { ($0.windowID, workspaceManager.isInNativeFullScreen($0)) }
        let fullScreen: Set<CGWindowID>
        switch Self.deskRestoreGate(fullScreen: states, touched: touched, attempts: attempts,
                                    retries: Self.deskRestoreFullScreenRetries) {
        case let .wait(unknown):
            guard isRunning else { return }
            hyprLog(.notice, .lifecycle, "tutorial desk: full screen unknown for \(unknown.sorted()), no write — retrying at the next poll")
            pendingDeskRestore = (touched, attempts + 1)
            pollingScheduler.schedule(after: 0.5, trigger: .reveal)
            return
        case let .proceed(ids):
            fullScreen = ids
        }
        guard let saved = RelaunchHandoffStore.tutorialDesk.take(displayKey: key, maxAge: nil) else { return }
        guard isRunning else { return }
        if Self.sameDesk(saved, currentDesk()) {
            hyprLog(.notice, .lifecycle, "tutorial desk unchanged, nothing to put back")
            return
        }
        hyprLog(.notice, .lifecycle, "tutorial desk: putting the user's windows back")
        let keep = Set(Self.restorableIDs(all.map(\.windowID), touched: touched, fullScreen: fullScreen))
        let windows = all.filter { keep.contains($0.windowID) }
        if !fullScreen.isEmpty { hyprLog(.notice, .lifecycle, "tutorial desk: leaving \(fullScreen.count) full-screen window(s) alone") }
        if !touched.isEmpty { hyprLog(.notice, .lifecycle, "tutorial desk: leaving \(touched.count) window(s) the user moved") }
        let savedFloaters = Set(saved.floaters.map(\.window.id))
        let savedTiles = Set(saved.workspaces.flatMap(\.refs).compactMap(RelaunchHandoff.windowID))
        for window in windows where savedTiles.contains(window.windowID)
            && !savedFloaters.contains(window.windowID) && stateCache.floatingWindowIDs.contains(window.windowID) {
            stateCache.setFloating(false, window: window)
            floatingController.noteManualChoice(window.windowID, floating: false)
        }
        restoreRelaunchHandoff(saved, windows: windows, exactOnly: true, keepFloatersInPlace: true)
    }

    func discardTutorialDesk() {
        RelaunchHandoffStore.tutorialDesk.discard()
    }

    static func sameDesk(_ a: RelaunchHandoff, _ b: RelaunchHandoff) -> Bool {
        var b = b
        b = RelaunchHandoff(savedAt: a.savedAt, displayKey: b.displayKey, visibleWorkspaces: b.visibleWorkspaces,
                            focused: b.focused, workspaces: b.workspaces, floaters: b.floaters, scratchpad: b.scratchpad,
                            customScratchpads: b.customScratchpads)
        return a == b
    }

    private func currentDesk() -> RelaunchHandoff {
        let ghosts = stateCache.hiddenWindowIDs
        let exact = layoutRestorer(ref: { RelaunchHandoff.ref(id: $0.windowID, pid: $0.ownerPID) })
        func key(_ id: CGWindowID) -> RelaunchHandoff.WindowKey? {
            stateCache.windowOwners[id].map { RelaunchHandoff.WindowKey(id: id, pid: $0) }
        }
        let floaters = stateCache.floatingWindowIDs.sorted().compactMap { id -> RelaunchHandoff.Floater? in
            guard !ghosts.contains(id), !scratchpad.contains(id), let key = key(id),
                  let workspace = workspaceManager.workspaceFor(id) else { return nil }
            let frame = workspaceManager.isWorkspaceVisible(workspace)
                ? stateCache.cachedWindows[id]?.frame
                : workspaceManager.savedFloatingFrame(for: id)
            return RelaunchHandoff.Floater(window: key, workspace: workspace, frame: frame)
        }
        let handoff = RelaunchHandoff(
            savedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
            displayKey: LayoutSnapshotStore.displayKey(screens: displayManager.screens),
            visibleWorkspaces: workspaceManager.enabledScreensLeftToRight()
                .map(workspaceManager.workspaceForScreen),
            focused: key(focusController.lastFocusedID),
            workspaces: exact.capture(),
            floaters: floaters,
            scratchpad: scratchpad.members(of: .main).subtracting(ghosts).sorted().compactMap(key),
            customScratchpads: RelaunchHandoff.customScratchpads(
                scratchpad.allMembers.subtracting(ghosts), scratchpadOf: scratchpad.scratchpad(of:), key: key))
        return handoff
    }

    private func restoreRelaunchHandoff(_ handoff: RelaunchHandoff, windows allWindows: [HyprWindow],
                                        exactOnly: Bool = false, keepFloatersInPlace: Bool = false) {
        let live = Dictionary(allWindows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        func window(_ key: RelaunchHandoff.WindowKey) -> HyprWindow? {
            live[key.id].flatMap { $0.ownerPID == key.pid ? $0 : nil }
        }

        for workspace in handoff.visibleWorkspaces where !workspaceManager.isWorkspaceVisible(workspace) {
            workspaceOrchestrator.switchWorkspace(workspace)
        }

        var stashed = 0
        for key in handoff.scratchpad {
            guard let w = window(key) else { continue }
            if !scratchpad.contains(w.windowID) {
                scratchpad.adoptPinned(w, into: .main, summon: false, reason: "update relaunch")
            }
            if scratchpad.contains(w.windowID) { stashed += 1 }
        }
        var stashedCustom = 0
        for group in handoff.customScratchpads ?? [] {
            guard let target = ScratchpadID(workspace: group.id), target.ownsWholeApps else { continue }
            for key in group.windows {
                guard let w = window(key), scratchpad.homeScratchpad(w.windowID) == target else { continue }
                scratchpad.adoptPinned(w, into: target, summon: false, reason: "update relaunch")
                if scratchpad.scratchpad(of: w.windowID) == target { stashedCustom += 1 }
            }
        }

        var floated: [(floater: RelaunchHandoff.Floater, window: HyprWindow)] = []
        var inPlace = Set<CGWindowID>()
        for floater in handoff.floaters {
            guard let w = window(floater.window), !scratchpad.contains(w.windowID) else { continue }
            if keepFloatersInPlace, stateCache.floatingWindowIDs.contains(w.windowID),
               workspaceManager.workspaceFor(w.windowID) == floater.workspace {
                inPlace.insert(w.windowID)
            }
            if !stateCache.floatingWindowIDs.contains(w.windowID) {
                if let workspace = workspaceManager.workspaceFor(w.windowID) {
                    tilingEngine.removeWindow(w, fromWorkspace: workspace)
                }
                stateCache.setFloating(true, window: w)
            }
            floated.append((floater, w))
        }
        workspaceOrchestrator.moveWindows(floated.map { ($0.window, $0.floater.workspace) })
        for (floater, w) in floated {
            guard workspaceManager.workspaceFor(w.windowID) == floater.workspace,
                  !inPlace.contains(w.windowID), let frame = floater.frame else { continue }
            if workspaceManager.isWorkspaceVisible(floater.workspace) {
                w.placeFloating(frame, reason: "update relaunch, saved frame", displayManager: displayManager)
            } else {
                workspaceManager.setSavedFloatingFrame(frame, for: w.windowID)
            }
        }

        let exact = layoutRestorer(ref: { RelaunchHandoff.ref(id: $0.windowID, pid: $0.ownerPID) })
        let outcome = exact.restore(handoff.layoutSnapshot, windows: allWindows, exactOnly: exactOnly)
        tileAllVisibleSpaces()
        updatePositionCache()

        if let focused = handoff.focused.flatMap(window),
           workspaceManager.isWindowVisible(focused.windowID) {
            tiledFocusRouter.focus(focused, reason: "update relaunch", fallback: .activate)
            focusController.recordFocus(focused.windowID, reason: "update relaunch")
        }
        hyprLog(.notice, .lifecycle, "relaunch handoff restored: \(outcome.logSummary);"
                + " \(floated.count) of \(handoff.floaters.count) floating,"
                + " \(stashed) of \(handoff.scratchpad.count) in the scratchpad,"
                + " \(stashedCustom) of \((handoff.customScratchpads ?? []).map(\.windows.count).reduce(0, +)) in custom ones,"
                + " showing \(handoff.visibleWorkspaces)")
    }

    private func scratchpadAppState(_ bundleID: String) -> ScratchpadAppState {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard let app = apps.first else { return .notRunning }
        let pids = Set(apps.map(\.processIdentifier))
        let isHidden = apps.contains(where: \.isHidden)
        let tracked = !isHidden && stateCache.windowOwners.contains { owner in
            let id = owner.key
            return pids.contains(owner.value) && stateCache.knownWindowIDs.contains(id)
                && !stateCache.hiddenWindowIDs.contains(id) && !stateCache.popupWindowIDs.contains(id)
        }
        let minimized = isHidden || tracked ? 0 : AppLauncherManager.minimizedWindowCount(pid: app.processIdentifier)
        return ScratchpadAppState.classify(isRunning: true, isHidden: isHidden, hasTrackedWindow: tracked,
                                           minimizedWindowCount: minimized)
    }

    private func windowRef(for window: HyprWindow) -> SavedWindowRef? {
        guard let bundleID = NSRunningApplication(processIdentifier: window.ownerPID)?.bundleIdentifier,
              !bundleID.isEmpty else { return nil }
        return SavedWindowRef(bundleID: bundleID, title: SavedWindowRef.normalizedTitle(window.title ?? ""))
    }

    private func showLayoutHUD(title: String, detail: String?, failed: Bool) {
        let mouse = NSEvent.mouseLocation
        let screens = displayManager.screens.filter { !workspaceManager.isMonitorDisabled($0) }
        guard let screen = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? screens.first else { return }
        workspaceOverview.showStatusHUD(caption: "LAYOUT", title: title, detail: detail,
                                        failed: failed, screen: screen)
    }

    @discardableResult
    func tileAllVisibleSpaces(windows: [HyprWindow]? = nil) -> [TilingEngine.AdmissionResult] {
        if displayTransitionPending {
            hyprLog(.notice, .lifecycle, "retile deferred mid-display-transition")
            return []
        }
        let allWindows = freshWalk(windows)

        var results: [TilingEngine.AdmissionResult] = []
        for screen in displayManager.screens {
            if workspaceManager.isMonitorDisabled(screen) { continue }
            let workspace = workspaceManager.workspaceForScreen(screen)
            let widsOnWorkspace = workspaceManager.windowIDs(onWorkspace: workspace)

            var workspaceWindows: [HyprWindow] = []
            for window in allWindows {
                if widsOnWorkspace.contains(window.windowID) {
                    workspaceWindows.append(window)
                }
            }

            hyprLog(.debug, .lifecycle, "retile: workspace=\(workspace) screen=\(workspaceManager.screenID(for: screen)), \(workspaceWindows.count) windows")
            results.append(admissionPass.run(workspaceWindows, onWorkspace: workspace, screen: screen))
        }

        updatePositionCache(windows: allWindows)
        offerRecoveryEvidence()
        return results
    }

    func setTutorialBottomInset(_ inset: CGFloat?, workspace: Int) {
        guard tilingEngine.workspaceBottomInsets[workspace] != inset else { return }
        tilingEngine.workspaceBottomInsets[workspace] = inset
        if isRunning { retile() }
    }

    private func knownWindowsForPress() -> [HyprWindow]? {
        guard let stack = WindowStacking.onScreen() else { return nil }
        return Self.knownWindows(Array(stateCache.cachedWindows.values),
                                 onScreen: Set(stack.map(\.windowID)), held: heldWindowIDs)
    }

    static func knownWindows(_ cached: [HyprWindow], onScreen: Set<CGWindowID>,
                             held: Set<CGWindowID>) -> [HyprWindow] {
        cached.filter { onScreen.contains($0.windowID) && !held.contains($0.windowID) }
            .sorted { $0.windowID < $1.windowID }
    }

    @discardableResult
    private func retile(
        windows: [HyprWindow]? = nil,
        prepare: (() -> Void)? = nil,
        completion: (() -> Void)? = nil
    ) -> [TilingEngine.AdmissionResult] {
        prepare?()
        let results = tileAllVisibleSpaces(windows: windows)
        completion?()
        return results
    }

    private func notePressedFloater() {
        mouseDownFloatingWindowID = 0
        mouseDownFloatingFrame = nil
        mouseDownFloatingCursorCG = nil
        let cursor = displayManager.flippedY(NSEvent.mouseLocation)
        guard let windows = mouseTracker.stackedWindows(maxAge: 0),
              let pressed = WindowStacking.pressedFloater(
                at: cursor, in: windows,
                floaterIDs: stateCache.floatingWindowIDs.filter(workspaceManager.isWindowVisible),
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                ownPID: getpid(), mouseTarget: mouseTracker.mouseTargetAt) else { return }
        mouseDownFloatingWindowID = pressed.id
        mouseDownFloatingFrame = pressed.frame
        mouseDownFloatingCursorCG = cursor
        markFloaterOrderUnsettled(pressed.id, reason: "press")
    }

    private func noteFloaterDrag(_ id: CGWindowID, from start: CGRect?, settled: Bool = false) {
        guard let window = stateCache.cachedWindows[id], let frame = window.onScreenFrame() else { return }
        let destination = displayManager.screen(containingMostOf: frame)
        let fits = destination.map { frame.clamped(into: displayManager.cgRect(for: $0)) == frame } ?? false
        let resized = start.map { abs($0.width - frame.width) > 1 || abs($0.height - frame.height) > 1 }
        let startText = start.map {
            FloatingFramePlacement.describe($0) + " on "
                + FloatingFramePlacement.describe(displayManager.screen(containingMostOf: $0))
        } ?? "unread"
        hyprLog(.notice, .floating, "floater drag\(settled ? " +1s" : ""): wid=\(id)"
                + " from=\(startText)"
                + " to=\(FloatingFramePlacement.describe(frame))"
                + " on \(FloatingFramePlacement.describe(destination))"
                + " resized=\(resized.map(String.init) ?? "unknown") fitsUsable=\(fits)")
        guard !settled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, let later = self.stateCache.cachedWindows[id]?.onScreenFrame(),
                  later != frame else { return }
            self.noteFloaterDrag(id, from: start, settled: true)
        }
    }

    private func armFloaterDrag() {
        dimDrag.disarm()
        floaterDragFollow = .resolve(dimInactive: config.dimInactiveWindows,
                                     scratchpadVisible: scratchpad.isVisible, marks: floaterMarks)
        guard floaterDragFollow.arms, mouseDownFloatingWindowID != 0,
              let frame = mouseDownFloatingFrame, let cursor = mouseDownFloatingCursorCG else { return }
        let id = mouseDownFloatingWindowID
        dimDrag.arm(id: id,
                    readFrame: { WindowStacking.bounds(of: id) },
                    startFrame: frame, downPointCG: cursor)
    }

    private func syncFocusTrackerToCursor(at mouseNS: NSPoint, hit: WindowStacking.Hit) {
        let cgPoint = displayManager.flippedY(mouseNS)

        let overlayIDs = stateCache.floatingWindowIDs.union(admissionRecovery.pendingWindowIDs)
        let overlayFrames = overlayIDs.sorted().compactMap { wid -> (id: CGWindowID, frame: CGRect)? in
            guard workspaceManager.isWindowVisible(wid),
                  let frame = stateCache.cachedWindows[wid]?.frame else { return nil }
            return (wid, frame)
        }
        var stackHit: CGWindowID?
        if case .window(let wid) = hit { stackHit = wid }
        guard let target = Self.clickFocusTarget(at: cgPoint, overlayFrames: overlayFrames,
                                                 tiledPositions: stateCache.tiledPositions,
                                                 recoveryIDs: admissionRecovery.pendingWindowIDs,
                                                 stackHit: stackHit) else { return }
        let changed = focusController.lastFocusedID != target.id
        focusController.recordFocus(target.id, reason: target.reason)
        if changed, !scratchpad.isVisible || scratchpad.isSummoned(target.id),
           let window = stateCache.cachedWindows[target.id] {
            updateFocusBorder(for: window)
        }
    }

    private func applyForgottenIDExternalCleanup(_ id: CGWindowID) {
        admissionRecovery.forget(id)
        minimaRevalidation.forget(id)
        driftMonitor.forget(id)
        floatingController.forgetMaximized(id)
        floatingController.forgetManualChoice(id)
        tilingEngine.forgetMinimumSize(windowID: id)
        workspaceManager.removeWindow(id)
        scratchpad.forget(id)
        floaterStandIn.forget(id, reason: "closed")
        if focusController.lastFocusedID == id {
            focusController.recordFocus(0, reason: "forgetWindow")
        }
        if focusBorder.trackedWindowID == id {
            focusBorder.hide()
            if !scratchpad.isVisible { dimmingOverlay.hideAll() }
        }
        focusBorder.hideFloatingBorder(for: id)
    }

    private func forgetApp(_ pid: pid_t) {
        let ids = discovery.forgetApp(pid)
        guard !ids.isEmpty else { return }
        for id in ids {
            tilingEngine.removeWindowID(id)
            applyForgottenIDExternalCleanup(id)
        }
        hyprLog(.debug, .lifecycle, "forgetApp pid=\(pid) cleaned \(ids.count) window(s)")
        retile()
    }

    private func floatingFrames(from source: [HyprWindow], listed: [CGWindowID: CGRect],
                                expandedBy padding: CGFloat = 0) -> [CGWindowID: CGRect] {
        Self.floatingFrames(from: source, floatingIDs: stateCache.floatingWindowIDs,
                            isVisible: workspaceManager.isWindowVisible,
                            listed: listed, expandedBy: padding)
    }

    static func floatingFrames(from source: [HyprWindow], floatingIDs: Set<CGWindowID>,
                               isVisible: (CGWindowID) -> Bool, listed: [CGWindowID: CGRect],
                               expandedBy padding: CGFloat = 0) -> [CGWindowID: CGRect] {
        var frames: [CGWindowID: CGRect] = [:]
        for w in source {
            guard floatingIDs.contains(w.windowID), isVisible(w.windowID),
                  let frame = w.onScreenFrame(listed: listed) ?? w.cachedFrame else { continue }
            frames[w.windowID] = padding == 0 ? frame : frame.insetBy(dx: -padding, dy: -padding)
        }
        return frames
    }

    private func listedFrames() -> [CGWindowID: CGRect] {
        guard let windows = mouseTracker.stackedWindows() else { return [:] }
        return Self.listedFrames(windows)
    }

    static func listedFrames(_ windows: [StackedWindow]) -> [CGWindowID: CGRect] {
        var frames: [CGWindowID: CGRect] = [:]
        for w in windows where frames[w.windowID] == nil {
            if let bounds = w.bounds { frames[w.windowID] = bounds }
        }
        return frames
    }

    private func updatePositionCache(windows: [HyprWindow]? = nil) {
        tiledRectsMemo = nil
        mouseTracker.invalidateWindowListCache()
        let listed = listedFrames()
        let allWindows = windows ?? accessibility.getAllWindows()
        tilingEngine.primeMinimumSizes(allWindows)
        stateCache.tiledPositions.removeAll()
        stateCache.cachedWindows.removeAll()
        let treeObjects = tilingEngine.treeWindowObjects()
        for w in allWindows {
            guard workspaceManager.isWindowVisible(w.windowID) else { continue }
            w.adoptNewerCachedFrame(from: treeObjects[w.windowID])
            stateCache.cachedWindows[w.windowID] = w
            guard let frame = w.cachedFrame ?? w.frame else { continue }
            if stateCache.floatingWindowIDs.contains(w.windowID)
                || tilingEngine.isCoveredByMaximized(w.windowID) {
                continue
            } else {
                stateCache.tiledPositions[w.windowID] = frame
            }
        }
        refreshFloatingBorders(windows: allWindows, listed: listed)
        statusPresenter.updateMenuBarState()
        refreshWorkspaceOverview(windows: allWindows)

        if let tid = focusBorder.trackedWindowID, let w = stateCache.cachedWindows[tid],
           let frame = w.onScreenFrame(listed: listed) {
            focusBorder.updatePosition(frame)
            refreshFloatingBorders(windows: allWindows, listed: listed)
        }
        if focusBrackets.isVisible, let bid = focusBrackets.trackedWindowID,
           let w = stateCache.cachedWindows[bid], let frame = w.onScreenFrame(listed: listed) {
            focusBrackets.updatePosition(frame)
            focusBrackets.recolor(focusMarkColor(for: bid))
        }
        refreshDimming()
    }

    private var floaterMarks: FloaterMarkStyle {
        .resolve(showFocusBorder: config.showFocusBorder, bracketStyle: config.focusBracketStyle)
    }

    private func focusMarkColor(for windowID: CGWindowID) -> CGColor {
        FocusMarkColor.resolve(
            focusedIsFloating: stateCache.floatingWindowIDs.contains(windowID),
            markColor: config.resolvedFocusBracketColor.cgColor,
            floatingColor: config.resolvedFloatingBorderColor.cgColor)
    }

    private func refreshFloatingBorders(windows: [HyprWindow]? = nil,
                                        listed: [CGWindowID: CGRect]? = nil) {
        refreshStandIns(windows: windows)
        if floaterMarks != .none {
            let source = windows ?? Array(stateCache.cachedWindows.values)
            var frames = floatingFrames(from: source, listed: listed ?? listedFrames())
            if scratchpad.isVisible {
                frames = frames.filter { scratchpad.isSummoned($0.key) }
            }
            focusBorder.updateFloatingBorders(
                frames,
                color: config.resolvedFloatingBorderColor.cgColor
            )
            refreshFloaterChrome(outlineFrames: frames)
        } else {
            focusBorder.hideFloatingBorders()
            refreshFloaterChrome(outlineFrames: [:])
        }
    }

    private func markRevealedFloaters(_ windows: [HyprWindow]) {
        guard isRunning else { return }
        for w in windows { stateCache.cachedWindows[w.windowID] = w }
        let fid = focusBorder.trackedWindowID ?? focusController.lastFocusedID
        guard !isFullscreenSuppressed(focused: stateCache.cachedWindows[fid]) else { return }
        refreshFloatingBorders()
        refreshDimming(fullScreenCheckedFor: fid)
    }

    private func refreshBorderOcclusion(stack: [StackedWindow], floaterFrames: [CGWindowID: CGRect],
                                        floaterCuts: [CGWindowID: [ChromeCut]]) {
        guard floaterMarks != .none else { return }
        var zIndex: [CGWindowID: Int] = [:]
        for (i, window) in stack.enumerated() where zIndex[window.windowID] == nil { zIndex[window.windowID] = i }
        for id in floaterStandIn.shownIDs where zIndex[id] != nil { zIndex[id] = -1 }

        var trackedRects: [CGWindowID: CGRect] = [:]
        for (id, rect) in currentTiledRects() { trackedRects[id] = rect }
        for (id, rect) in floaterFrames { trackedRects[id] = rect }

        let focusedID = focusBorder.trackedWindowID ?? 0
        var focusedOccluders: [CGRect] = []
        if focusedID != 0,
           let focusedRect = trackedRects[focusedID],
           let focusedZ = zIndex[focusedID] {
            for (id, rect) in trackedRects where id != focusedID {
                guard let z = zIndex[id], z < focusedZ else { continue }
                if rect.intersects(focusedRect) { focusedOccluders.append(rect) }
            }
        }
        focusBorder.applyOcclusion(focusedOccluders: focusedOccluders, floaterCuts: floaterCuts)
    }

    private var floaterOrderUnsettled: [CGWindowID: Int] = [:]
    private var floaterOrderGeneration = 0

    private func refreshFloaterChrome(outlineFrames: [CGWindowID: CGRect]) {
        guard isRunning, let stack = WindowStacking.onScreen() else { return }
        let listed = Self.listedFrames(stack)
        var floaters = outlineFrames
        for (id, frame) in standInCandidates(windows: nil, stack: stack) where floaters[id] == nil {
            floaters[id] = frame
        }
        let cuts = FloaterStandInPlan.chromeCuts(
            floaters: floaters, tiles: currentTiledRects(), standIns: floaterStandIn.shownIDs,
            unsettled: Set(floaterOrderUnsettled.keys), reach: FocusBorder.floaterPanelExpansion, in: stack)
        refreshBorderOcclusion(stack: stack, floaterFrames: outlineFrames, floaterCuts: cuts)
        floaterStandIn.applyCuts(cuts)
        for id in FloaterStandInPlan.floaterOrder(Set(floaters.keys), in: stack).reversed() {
            focusBorder.orderFloaterOutlineFront(id)
            floaterStandIn.orderPanel(id, below: focusBorder.floaterOutlineWindowNumber(id))
        }
        CATransaction.flush()
    }

    private func refreshFloaterChromeNow() {
        guard isRunning else { return }
        let listed = WindowStacking.onScreen().map(Self.listedFrames) ?? [:]
        var frames = floaterMarks != .none ? floatingFrames(from: Array(stateCache.cachedWindows.values), listed: listed) : [:]
        if scratchpad.isVisible { frames = frames.filter { scratchpad.isSummoned($0.key) } }
        refreshFloaterChrome(outlineFrames: frames)
    }

    private func markFloaterOrderUnsettled(_ id: CGWindowID, reason: String) {
        guard isRunning, stateCache.floatingWindowIDs.contains(id),
              let stack = WindowStacking.onScreen() else { return }
        let frames = Self.listedFrames(stack).filter { stateCache.floatingWindowIDs.contains($0.key) }
        guard let frame = frames[id],
              frames.contains(where: { $0.key != id && WindowStacking.overlaps($0.value, frame) }),
              !FloaterStandInPlan.isAboveOverlappingFloaters(id, floaters: frames, in: stack) else { return }
        floaterOrderGeneration += 1
        let generation = floaterOrderGeneration
        floaterOrderUnsettled[id] = generation
        hyprLog(.notice, .floating, "floater order unsettled wid=\(id) reason=\(reason)")
        refreshFloaterChromeNow()
        let started = CFAbsoluteTimeGetCurrent()
        func watch() {
            guard floaterOrderUnsettled[id] == generation else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            var settled = false
            if let stack = WindowStacking.onScreen() {
                let frames = Self.listedFrames(stack).filter { stateCache.floatingWindowIDs.contains($0.key) }
                settled = FloaterStandInPlan.isAboveOverlappingFloaters(id, floaters: frames, in: stack)
            }
            guard settled || elapsed >= 0.4 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + FloaterStandIn.poll) { watch() }
                return
            }
            floaterOrderUnsettled[id] = nil
            hyprLog(.notice, .floating, "floater order \(settled ? "settled" : "gave up") wid=\(id) after "
                    + "\(Int(elapsed * 1000)) ms")
            refreshFloaterChromeNow()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + FloaterStandIn.poll) { watch() }
    }

    private func refreshWorkspaceOverview(windows: [HyprWindow]? = nil) {
        statusExporter.noteChange()
        notch.noteChange()
        workspaceOverview.refreshIfOpen { statusPresenter.workspaceOverviewSnapshots(windows: windows) }
    }

    private func endMaximizeIfFocusLeft() {
        let id = focusController.lastFocusedID
        guard id != 0, !tilingEngine.isMaximized(id),
              tilingEngine.maximizeLocation(involving: id) != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusController.lastFocusedID == id,
                  !self.tilingEngine.isMaximized(id),
                  let location = self.tilingEngine.maximizeLocation(involving: id) else { return }
            self.tilingEngine.endMaximize(onWorkspace: location.workspace, screen: location.screen)
            self.updatePositionCache()
        }
    }

    private func endMaximizeIfMoved() {
        let moved = tilingEngine.maximizedOffTarget(liveFrame: { WindowStacking.bounds(of: $0) })
            .filter { workspaceManager.isWorkspaceVisible($0.workspace) }
        for location in moved {
            tilingEngine.endMaximize(onWorkspace: location.workspace, screen: location.screen)
        }
        let movedFloaters = floatingController.forgetMaximizedIfMoved(liveFrame: { id in
            self.workspaceManager.isWindowVisible(id) ? WindowStacking.bounds(of: id) : nil
        })
        if let id = movedFloaters.first, let frame = WindowStacking.bounds(of: id),
           let screen = displayManager.screen(containingMostOf: frame) {
            workspaceOverview.showFullscreenHUD(isOn: false, screen: screen)
        }
        guard !moved.isEmpty || !movedFloaters.isEmpty else { return }
        updatePositionCache()
    }

    private func updateTrackpadSwipeTap(on: Bool? = nil) {
        if isRunning && (on ?? config.swipeBetweenWorkspaces) {
            trackpadSwipeTap.start()
        } else {
            trackpadSwipeTap.stop()
        }
    }

    private func openSwipeOverview() -> Bool {
        guard isRunning, config.enabled else { return false }
        guard !displayTransitionPending else {
            hyprLog(.debug, .mouse, "trackpad swipe ignored: display transition")
            return false
        }
        guard let screen = statusPresenter.focusedScreen() else { return false }
        return workspaceOverview.beginSwipe(statusPresenter.workspaceOverviewSnapshots(), on: screen,
                                            current: workspaceManager.workspaceForScreen(screen))
    }

    func checkSwipeConflicts() {
        guard !holdsNotices() else { return }
        let settings = TrackpadGestureSettings.current()
        guard let conflict = swipeConflictPolicy.conflictToShow(swipeOn: config.swipeBetweenWorkspaces,
                                                                settings: settings) else { return }
        swipeConflictPolicy.markShown(conflict)
        hyprLog(.notice, .mouse, "swipe conflict notice: \(conflict.rawValue)")
        swipeConflictNotice.show(settings)
    }

    private func flickSwipe(_ steps: Int) {
        guard isRunning, config.enabled else { return }
        guard !displayTransitionPending else {
            hyprLog(.debug, .mouse, "trackpad flick ignored: display transition")
            return
        }
        guard let screen = statusPresenter.focusedScreen() else { return }
        let current = workspaceManager.workspaceForScreen(screen)
        let target = SwipeRing.target(ring: statusPresenter.workspaceOverviewRing(), current: current, steps: steps)
        guard target != current else { return }
        if workspaceOverview.isOpen { workspaceOverview.close() }
        performUserAction(.switchWorkspace(target))
    }

    private func liftSwipe(_ steps: Int) {
        guard let workspace = workspaceOverview.endSwipe(steps: steps) else { return }
        performUserAction(.switchWorkspace(workspace))
    }

    private func performUserAction(_ action: Action) {
        if action == .toggleTiling {
            config.enabled.toggle()
            return
        }
        guard Self.runsWhilePaused(action) || config.enabled else { return }
        suppressions.suppress(.mouseFocus, for: SuppressionDelay.mouseFocus)
        handleAction(action)
        tiledDrag.refreshPreview()
    }

    static func runsWhilePaused(_ action: Action) -> Bool {
        action == .toggleTiling || action == .showKeybinds || action == .showWorkspaceOverview
    }

    func handleExternalURL(_ command: ExternalCommand) {
        guard ExternalCommand.isAllowed(command, externalControl: config.externalControlEnabled,
                                        statusExport: config.statusExportEnabled) else {
            hyprLog(.debug, .lifecycle, "osxland:// link ignored: not turned on")
            return
        }
        switch command {
        case .workspace(let workspace):
            guard isRunning else { return }
            handleAction(.switchWorkspace(workspace))
        case .focus(let workspace):
            guard isRunning else { return }
            if !displayTransitionPending,
               let next = ExternalCommand.nextFocusTarget(on: workspace, in: statusPresenter.statusSnapshot()) {
                scratchpad.hide(reason: .workspaceAction)
                workspaceOrchestrator.switchWorkspace(workspace, preferredWindowID: next)
            } else {
                handleAction(.switchWorkspace(workspace))
            }
        case .action(let action):
            hyprLog(.debug, .lifecycle, "osxland:// action \(ActionDispatcher.discriminator(for: action))")
            performUserAction(action)
        }
    }

    private func pollWindowChanges() {
        guard !mouseButtonDown else { return }

        let fire = pollingScheduler.currentFire
        let allWindows = accessibility.getAllWindows()
        let now = Date()
        let gap = lastPollAt.map { "\(Int(now.timeIntervalSince($0) * 1000))ms since last" } ?? "first poll"
        lastPollAt = now
        hyprLog(.debug, .discovery, "poll: \(allWindows.count) windows, \(gap), trigger \(fire?.summary ?? "direct")")
        axNotifications.ensureWindowSubscriptions(for: allWindows)
        tilingEngine.primeMinimumSizes(allWindows)
        let runningPIDs = Set(NSWorkspace.shared.runningApplications.map { $0.processIdentifier })
        let ownersBefore = stateCache.windowOwners

        let changes = discovery.computeChanges(
            snapshot: allWindows,
            runningPIDs: runningPIDs,
            excludedBundleIDs: Set(config.excludedBundleIDs),
            floatingRules: config.floatingRules,
            focusedWindowID: focusController.lastFocusedID,
            unreadableWindowIDs: accessibility.unreadableWindowIDs
        )
        if changes.heldForInterruption { return }
        windowRulesOverlay.noteWindowsGone(changes.goneIDs.union(changes.fullyForgottenIDs))
        adoptRecreatedElements(allWindows)
        if let wait = discovery.secondsUntilAHoldEnds {
            pollingScheduler.schedule(after: wait + 0.05, trigger: .hold)
        }
        if let wait = discovery.secondsUntilARetryIsDue { pollingScheduler.schedule(after: wait, trigger: .axRetry) }
        let returnTarget = userHiddenReturnTarget(changes)
        let retileResults = actionDispatcher.applyChanges(changes, allWindows: allWindows,
                                                          cursorPlacement: cursorPlacementGate(fire))
        if let returnTarget { followUserHiddenReturn(returnTarget) }
        var retiled = changes.needsRetile
        let released = tilingEngine.releaseHeldWindows(readable: Set(allWindows.map(\.windowID)))
        if !released.isEmpty, !retiled {
            hyprLog(.notice, .discovery, "held windows readable again: \(released.sorted()) — retiling")
            retile(windows: allWindows)
            retiled = true
        }
        if retileAfterNextPoll {
            retileAfterNextPoll = false
            if !retiled {
                retile(windows: allWindows)
                retiled = true
            }
        }
        offerRecoveryEvidence()
        if !retiled { applyTiledDrift(allWindows) }
        if returnTarget == nil { placement.repairParkedWindows(allWindows) }
        if let pending = pendingDeskRestore {
            pendingDeskRestore = nil
            DispatchQueue.main.async { [weak self] in self?.putDeskBack(touched: pending.touched, attempts: pending.attempts) }
        }
        tiledDragFeedback.reconcile(with: retileResults, allWindows: allWindows)
        refreshWorkspaceOverview(windows: allWindows)
        if changes.requestsRecheck {
            pollingScheduler.schedule(after: 0.5, trigger: .recheck)
        } else if destroyRecheck.resolve(goneIDs: changes.goneIDs, ownersBefore: ownersBefore,
                                         runningPIDs: runningPIDs) {
            hyprLog(.debug, .discovery, "destroy recheck: closed window not yet gone from the snapshot — re-polling")
            pollingScheduler.schedule(after: DestroyRecheck.delay, trigger: .recheck)
        }
        settleDiscoveryFollowUps(changes, allWindows: allWindows, fire: fire)
    }

    private func cursorPlacementGate(_ fire: PollingScheduler.Fire?) -> ActionDispatcher.CursorPlacementGate {
        if displayTransitionPending { return .displayTransition }
        if fire?.isReconcileOnly == true { return .reconcilePoll }
        return .open
    }

    private func admitNewWindowsDuringHold() {
        guard !mouseButtonDown else { return }
        let fire = pollingScheduler.currentFire
        let allWindows = accessibility.getAllWindows()
        var members: Set<CGWindowID> = []
        for screen in displayManager.screens where !workspaceManager.isMonitorDisabled(screen) {
            members.formUnion(workspaceManager.windowIDs(onWorkspace: workspaceManager.workspaceForScreen(screen)))
        }
        members.subtract(stateCache.floatingWindowIDs)
        members.subtract(stateCache.hiddenWindowIDs)
        let missing = SwitchHoldAdmission.missingTiledMembers(
            members, listed: Set(allWindows.map(\.windowID)), held: tilingEngine.heldWindowIDsSource())
        guard missing.isEmpty else {
            hyprLog(.notice, .discovery, "admit-only pass skipped: tiled \(missing.sorted()) missing from the walk"
                    + " — left to the poll after the workspace transition")
            return
        }
        let changes = discovery.computeAdmissions(
            snapshot: allWindows,
            excludedBundleIDs: Set(config.excludedBundleIDs),
            floatingRules: config.floatingRules,
            unreadableWindowIDs: accessibility.unreadableWindowIDs)
        if !changes.newWindows.isEmpty {
            let left = suppressions.remaining(.workspaceTransition).map { Int(($0 * 1000).rounded()) } ?? 0
            axNotifications.ensureWindowSubscriptions(for: changes.newWindows)
            tilingEngine.primeMinimumSizes(changes.newWindows)
            hyprLog(.notice, .discovery, "admitted \(changes.newWindows.map(\.windowID).sorted()) during workspace"
                    + " transition (\(left)ms left on the hold), \(fire?.summary ?? "direct")")
            actionDispatcher.applyAdmissions(changes, allWindows: allWindows,
                                             cursorPlacement: cursorPlacementGate(fire))
        }
        settleDiscoveryFollowUps(changes, allWindows: allWindows, fire: fire)
    }

    private func settleDiscoveryFollowUps(_ changes: WindowChanges, allWindows: [HyprWindow],
                                          fire: PollingScheduler.Fire?) {
        let now = CFAbsoluteTimeGetCurrent()
        let stack = WindowStacking.onScreen() ?? []
        let unknown = unknownOnScreen(stack)
        var admitted: [pid_t: [CGWindowID]] = [:]
        for w in changes.newWindows + changes.returned { admitted[w.ownerPID, default: []].append(w.windowID) }
        let trigger = "(" + (fire?.summary ?? "direct") + ")"

        if fire?.triggers.contains(.axRetry) == true {
            for (pid, ids) in admitted.sorted(by: { $0.key < $1.key }) where discoveryFollowUp.watches[pid] == nil {
                hyprLog(.notice, .discovery, "ax retry pid=\(pid): admitted \(ids.sorted()), poll \(trigger)")
            }
        }

        if fire?.isReconcileOnly == true {
            var found: [pid_t: [CGWindowID]] = [:]
            for w in changes.newWindows { found[w.ownerPID, default: []].append(w.windowID) }
            for (pid, ids) in found.sorted(by: { $0.key < $1.key }) {
                let seen = ids.compactMap { discoveryFollowUp.onScreenMS($0, now: now) }.max()
                let event = discoveryFollowUp.lastEvent[pid].map {
                    "last ax event from it: \($0.kind) \(Int(((now - $0.at) * 1000).rounded()))ms ago"
                } ?? "no ax event from it since launch"
                let create = discoveryFollowUp.lastCreate[pid].map {
                    "last windowCreated \(Int(((now - $0) * 1000).rounded()))ms ago"
                } ?? "no windowCreated"
                hyprLog(.notice, .discovery, "reconcile poll found new window(s) \(ids.sorted()) of pid=\(pid): "
                        + (seen.map { "on screen at least \($0)ms" } ?? "no earlier poll or focus check saw it on screen")
                        + "; \(event); \(create)")
            }
        }

        askStalledAppsSoon(unknown, via: "poll", pollAfter: 0.05)

        func walk(_ pid: pid_t) -> String {
            let cg = stack.filter { $0.ownerPID == pid && $0.layer == 0 }
            let unreadable = cg.filter { accessibility.unreadableWindowIDs.contains($0.windowID) }.count
            return "AX \(allWindows.filter { $0.ownerPID == pid }.count), CG \(cg.count), "
                + "unknown on screen \((unknown[pid] ?? []).sorted()), unreadable \(unreadable)"
        }
        for outcome in discoveryFollowUp.afterPoll(admitted: admitted, unknown: unknown,
                                                   lookedAt: accessibility.lookedAtWindowIDs, now: now) {
            switch outcome {
            case let .admitted(pid, ids, afterMS, retries, reason):
                hyprLog(.notice, .discovery, "new-window watch pid=\(pid) (\(reason)): admitted \(ids) "
                        + "\(afterMS)ms after the event, retries \(retries), poll \(trigger)")
            case let .retry(pid, delay, attempt, _, reason):
                hyprLog(.notice, .discovery, "new-window watch pid=\(pid) (\(reason)): poll \(trigger) admitted nothing — "
                        + "\(walk(pid)); retry \(attempt)/\(DiscoveryFollowUp.backoff.count) in \(Int(delay * 1000))ms")
                pollingScheduler.schedule(after: delay, trigger: .followUp)
            case let .gaveUp(pid, retries, left, afterMS, reason):
                let looking = left.filter(discovery.windowsAwaitingALook.contains)
                hyprLog(.notice, .discovery, "new-window watch pid=\(pid) (\(reason)): nothing admitted after "
                        + "\(retries) retries, \(afterMS)ms — \(walk(pid)); "
                        + (looking.isEmpty ? "left to the reconcile" : "ax retry still due for \(looking)"))
            case let .settled(pid, retries, reason):
                hyprLog(.debug, .discovery, "new-window watch pid=\(pid) (\(reason)): nothing unknown on screen "
                        + "after \(retries) retries — done")
            }
        }
    }

    private func scheduleFocusPoll(pid: pid_t, via: String, after delay: TimeInterval) {
        let focused = accessibility.focusedWindowID(ofPID: pid)
        let needed = FocusPollGate.needsPoll(
            focusedID: focused,
            scratchpadUp: scratchpad.isVisible,
            known: stateCache.knownWindowIDs,
            hidden: stateCache.hiddenWindowIDs,
            onVisibleWorkspace: { workspaceManager.workspaceFor($0).map(workspaceManager.isWorkspaceVisible) ?? false })
        if needed {
            pollingScheduler.schedule(after: delay, trigger: .focus)
        } else if !pollIfUnseenWindow(pid: pid, via: via, after: delay) {
            hyprLog(.debug, .discovery, "focus poll skipped: wid=\(focused ?? 0) via=\(via)")
        }
    }

    @discardableResult
    private func pollIfUnseenWindow(pid: pid_t, via: String, after delay: TimeInterval) -> Bool {
        guard let stack = WindowStacking.onScreen() else { return false }
        return pollForUnseen(unknownOnScreen(stack.filter { $0.ownerPID == pid }), via: "ax \(via)", after: delay)
    }

    private func pollIfUnseen(underPointer window: StackedWindow) {
        guard isRunning,
              unseenWindowWatch.hoverShouldLook(window.windowID, now: CFAbsoluteTimeGetCurrent()) else { return }
        pollForUnseen(unknownOnScreen([window]), via: "hover", after: 0.05)
    }

    private func noteWindowCreated(pid: pid_t, created: CreatedWindow) {
        guard isRunning else { return }
        let (entry, isNew) = createdWalkGate.note(pid: pid, created: created, now: CFAbsoluteTimeGetCurrent())
        hyprLog(.debug, .discovery, "ax windowCreated pid=\(pid) wid=\(created.windowID.map(String.init) ?? "unread"): "
                + (isNew ? "look due in \(Int(CreatedWalkGate.firstLook * 1000))ms" : "rides the pending look"))
        if isNew { armCreatedLook(entry, after: CreatedWalkGate.firstLook) }
    }

    private func armCreatedLook(_ entry: Int, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runCreatedLook(entry)
        }
    }

    static func elementLive(roleRead: AXError) -> Bool {
        AXFault.classify(roleRead, .read) == .none
    }

    private func runCreatedLook(_ id: Int) {
        guard isRunning, let entry = createdWalkGate.entries[id] else { return }
        let known = stateCache.knownWindowIDs
        let filtered = accessibility.filteredWindowIDs
        let fresh = (WindowStacking.onScreenIDs() ?? []).filter { $0 != 0 && !known.contains($0) && !filtered.contains($0) }
        let unknown = CreatedWalkGate.unknownOnScreen(fresh.isEmpty ? [] : WindowStacking.describe(fresh),
                                                      pid: entry.pid, known: known, filtered: filtered)
        let reason = CreatedWalkGate.walkReason(
            created: entry.created, unknownOnScreen: unknown,
            isKnown: { known.contains($0) },
            elementLive: { [stateCache] window in
                guard let id = window.windowID, let cached = stateCache.cachedWindows[id] else { return false }
                if let element = window.element, CFEqual(cached.element, element) { return true }
                var role: AnyObject?
                return WindowManager.elementLive(
                    roleRead: AXUIElementCopyAttributeValue(cached.element, kAXRoleAttribute as CFString, &role))
            })
        let afterMS = Int(((CFAbsoluteTimeGetCurrent() - entry.since) * 1000).rounded())
        switch createdWalkGate.decide(entry: id, reason: reason) {
        case let .walk(pid, since, blindRetry, reason)?:
            discoveryFollowUp.watch(pid: pid, reason: "windowCreated", blindRetry: blindRetry, now: since)
            let outcome = pollingScheduler.schedule(after: 0, trigger: .create, trailing: true)
            hyprLog(.notice, .discovery, "ax windowCreated pid=\(pid): \(reason) at +\(afterMS)ms — \(outcome.description)"
                    + (pollHoldReason.map { ", polls held: \($0)" } ?? ""))
        case let .lookAgain(delay)?:
            armCreatedLook(id, after: delay)
        case let .letGo(pid, ids)?:
            hyprLog(.debug, .discovery, "ax windowCreated pid=\(pid) \(ids): nothing new on screen by +\(afterMS)ms"
                    + " — no walk")
        case nil:
            break
        }
    }

    private func checkWindowListForUnseen() {
        guard isRunning, let listed = WindowStacking.onScreenIDs() else { return }
        let skip = DiscoveryFollowUp.heldIDs(stateCache, filtered: accessibility.filteredWindowIDs)
        let found = unseenWindowWatch.listTick(
            listed: listed, skip: skip, describe: WindowStacking.describe,
            isRegular: { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular },
            ownPID: getpid())
        if !found.isEmpty { pollForUnseen(found, via: "window list", after: 0.05) }
        let left = unseenWindowWatch.departures(listed: listed, known: stateCache.knownWindowIDs)
        if !left.isEmpty {
            let outcome = pollingScheduler.schedule(after: 0.05, trigger: .destroy)
            hyprLog(.notice, .discovery, "window list: known window(s) \(left.sorted()) left the screen — "
                    + outcome.description + (pollHoldReason.map { ", polls held: \($0)" } ?? ""))
        }
    }

    private func unknownOnScreen(_ windows: [StackedWindow]) -> [pid_t: [CGWindowID]] {
        DiscoveryFollowUp.unknownOnScreen(windows, cache: stateCache,
                                          filtered: accessibility.filteredWindowIDs, ownPID: getpid())
    }

    @discardableResult
    private func pollForUnseen(_ unknown: [pid_t: [CGWindowID]], via: String,
                               after delay: TimeInterval) -> Bool {
        let stalled = askStalledAppsSoon(unknown, via: via, pollAfter: nil)
        let asked = discoveryFollowUp.ask(unknown, reason: via, now: CFAbsoluteTimeGetCurrent())
        if stalled && asked.isEmpty { pollingScheduler.schedule(after: delay, trigger: .axRetry) }
        for (pid, ids) in asked {
            let outcome = pollingScheduler.schedule(after: delay, trigger: .newWindow, trailing: true)
            hyprLog(.notice, .discovery, "\(via) pid=\(pid): window(s) \(ids) on screen that no poll has seen — "
                    + outcome.description + (pollHoldReason.map { ", polls held: \($0)" } ?? ""))
        }
        return !asked.isEmpty
    }

    @discardableResult
    private func askStalledAppsSoon(_ unknown: [pid_t: [CGWindowID]], via: String,
                                    pollAfter delay: TimeInterval?) -> Bool {
        var noted: [(pid: pid_t, ids: [CGWindowID])] = []
        for (pid, ids) in unknown.sorted(by: { $0.key < $1.key }) {
            let fresh = accessibility.noteUnknownWindows(ids, of: pid)
            if !fresh.isEmpty { noted.append((pid, fresh)) }
        }
        guard !noted.isEmpty else { return false }
        let outcome = delay.map { pollingScheduler.schedule(after: $0, trigger: .axRetry).description }
        for (pid, ids) in noted {
            hyprLog(.notice, .discovery, "stalled pid=\(pid) shows new window(s) \(ids) (\(via)) — asked on the next walk"
                    + (outcome.map { ", \($0)" } ?? ""))
        }
        return true
    }

    private var pollHoldReason: String? {
        guard mouseButtonDown || tiledDrag.isFinishingDrag
                || suppressions.isSuppressed(.workspaceTransition) else { return nil }
        return pollingScheduler.suppressionReason()
    }

    private func applyTiledDrift(_ allWindows: [HyprWindow]) {
        let intended = tilingEngine.intendedTileRects()
        guard !intended.isEmpty else { return }
        var readings: [TiledDriftReading] = []
        for window in allWindows {
            guard let workspace = workspaceManager.workspaceFor(window.windowID),
                  !ScratchpadID.isScratchpad(workspace),
                  workspaceManager.isWorkspaceVisible(workspace),
                  !isFloating(window.windowID),
                  !tilingEngine.isMaximized(window.windowID),
                  let rect = intended[window.windowID],
                  let screen = workspaceManager.homeScreenForWorkspace(workspace),
                  let actual = window.cachedFrame ?? window.frame
            else { continue }
            readings.append(TiledDriftReading(windowID: window.windowID, workspace: workspace,
                                              screen: screen, actual: actual, intended: rect,
                                              isFullScreen: { window.isFullscreen }))
        }

        for decision in driftMonitor.note(readings) {
            switch decision {
            case let .reapply(workspace, screen, _):
                reapplyLayout(onWorkspace: workspace, screen: screen)
            case let .abandon(workspace, screen, windowID):
                tilingEngine.markUnverifiedGeometry(
                    forWorkspace: workspace, screen: screen,
                    reason: "\(windowID) drifted again after its one re-apply")
            }
        }
    }

    private func isFloating(_ id: CGWindowID) -> Bool {
        stateCache.floatingWindowIDs.contains(id)
            || (stateCache.cachedWindows[id]?.isFloating ?? false)
    }

    private func freshWalk(_ windows: [HyprWindow]? = nil) -> [HyprWindow] {
        let allWindows = windows ?? accessibility.getAllWindows()
        tilingEngine.primeMinimumSizes(allWindows)
        stateCache.stampFloating(allWindows)
        adoptRecreatedElements(allWindows)
        return allWindows
    }

    private func adoptRecreatedElements(_ walk: [HyprWindow]) {
        let inTrees = tilingEngine.adoptRecreatedWindows(from: walk)
        let inCache = stateCache.adoptRecreatedWindows(from: walk)
        for id in inTrees.union(inCache).sorted() {
            let bundle = walk.first { $0.windowID == id }?.bundleID ?? "none"
            hyprLog(.notice, .discovery, "AX element re-created: wid=\(id) bundle=\(bundle)"
                    + " — window object replaced (tree=\(inTrees.contains(id)) cache=\(inCache.contains(id)))")
        }
    }

    @discardableResult
    private func reapplyLayout(onWorkspace workspace: Int, screen: NSScreen) -> TilingEngine.AdmissionResult {
        let allWindows = freshWalk()
        let assigned = workspaceManager.windowIDs(onWorkspace: workspace)
        let windows = allWindows.filter { assigned.contains($0.windowID) }
        let result = admissionPass.run(windows, onWorkspace: workspace, screen: screen)
        updatePositionCache(windows: allWindows)
        return result
    }

    @objc private func appDidActivate(_ notification: Notification) {
        noteUniversalControl(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            workspaceOrchestrator.noteAppActivated(pid: app.processIdentifier)
        }

        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            let isDock = (app.bundleIdentifier == "com.apple.dock")
            mouseTracker.dockIsActive = isDock
            if isDock {
                let token = dockActivationToken &+ 1
                dockActivationToken = token
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                    guard let self = self, self.dockActivationToken == token,
                          self.mouseTracker.dockIsActive else { return }
                    hyprLog(.notice, .mouse, "dockIsActive watchdog — clearing after 5s with no other activation")
                    self.mouseTracker.dockIsActive = false
                }
            }
        }

        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            scratchpad.noteAppActivation(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
        }

        var causedByOsXLand = false
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            causedByOsXLand = suppressions.consumeExpectedActivation(of: app.processIdentifier)
        }

        if !causedByOsXLand && !suppressions.isSuppressed(.activationSwitch) {
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                let pid = app.processIdentifier
                let visibleWorkspaces = Set(workspaceManager.monitorWorkspace.values)

                let appWindows = trackedWindows(ofApp: pid)
                let keyID = appWindows.isEmpty ? nil : accessibility.focusedWindowID(ofPID: pid)
                let appWindowWorkspaces = appWindows.keys.reduce(into: [CGWindowID: Int]()) { result, wid in
                    if let ws = workspaceManager.workspaceFor(wid) { result[wid] = ws }
                }

                let appWorkspaces = Array(appWindowWorkspaces.values)
                switch DockAffordance.decide(appWorkspaces: appWorkspaces,
                                             keyWorkspace: keyID.flatMap { appWindowWorkspaces[$0] },
                                             visibleWorkspaces: visibleWorkspaces,
                                             visibleScratchpad: scratchpad.activeID) {
                case .none:
                    adoptUserActivation(app, keyID: keyID, appWindowIDs: Set(appWindows.keys))
                case .showScratchpad(let target):
                    let member = keyID.flatMap { scratchpad.scratchpad(of: $0) == target ? $0 : nil }
                        ?? appWindows.keys.first { scratchpad.scratchpad(of: $0) == target }
                    hyprLog(.notice, .lifecycle, "dock-affordance: \(app.bundleIdentifier ?? "?") lives in scratchpad — auto-showing layer")
                    scratchpad.show(target, focusing: member)
                    return
                case .switchWorkspace(let targetWS):
                    let bid = app.bundleIdentifier ?? "?"
                    let wsSorted = appWorkspaces.sorted()
                    let widList = appWindows.map { "\($0.key)→ws\(workspaceManager.workspaceFor($0.key) ?? -1)" }.joined(separator: ",")
                    let pick = UserActivationFocus.switchPick(workspace: targetWS, keyWindowID: keyID,
                                                              appWindows: appWindowWorkspaces)
                    hyprLog(.notice, .lifecycle, "dock-affordance: \(bid) pid=\(pid) appWorkspaces=\(wsSorted) visible=\(visibleWorkspaces.sorted()) wids=[\(widList)] key=\(keyID.map(String.init) ?? "nil") → switchWorkspace(\(targetWS)) focusing \(pick.map(String.init) ?? "the usual pick")")
                    workspaceOrchestrator.switchWorkspace(targetWS, preferredWindowID: pick, activatedPID: pid)
                    return
                }
            }
        }

        if causedByOsXLand, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            scheduleFocusPoll(pid: app.processIdentifier, via: "activation", after: 0.2)
        } else {
            pollingScheduler.schedule(trigger: .activation)
        }
        scheduleRestackRefresh(after: 0.1)

        if !stateCache.floatingWindowIDs.isEmpty, !realClickInProgress, !mouseButtonDown {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.isRunning, !self.mouseButtonDown else { return }
                self.floatingController.raiseBehind()
            }
        }
    }

    private func adoptUserActivation(_ app: NSRunningApplication, keyID: CGWindowID?,
                                     appWindowIDs: Set<CGWindowID>, retry: Bool = true) {
        let pid = app.processIdentifier
        let onScreen = { (id: CGWindowID) -> Bool in
            if self.scratchpad.isVisible { return self.scratchpad.isSummoned(id) }
            return self.workspaceManager.workspaceFor(id).map(self.workspaceManager.isWorkspaceVisible) ?? false
        }
        guard let target = UserActivationFocus.adopt(
            keyWindowID: keyID, appWindowIDs: appWindowIDs,
            focusedID: focusController.lastFocusedID, borderID: focusBorder.trackedWindowID,
            isOnScreen: onScreen),
            let window = stateCache.cachedWindows[target] else {
            if retry, !appWindowIDs.isEmpty, keyID.map({ !appWindowIDs.contains($0) }) ?? true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, self.isRunning,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    self.adoptUserActivation(app, keyID: self.accessibility.focusedWindowID(ofPID: pid),
                                             appWindowIDs: Set(self.trackedWindows(ofApp: pid).keys),
                                             retry: false)
                }
            }
            return
        }
        hyprLog(.notice, .focus, "user activation: \(app.bundleIdentifier ?? "?") pid=\(pid) key window \(target) — focus \(focusController.lastFocusedID) → \(target)")
        focusController.recordUserActivation(target, reason: "user-activation")
        updateFocusBorder(for: window)
    }

    private func trackedWindows(ofApp pid: pid_t) -> [CGWindowID: pid_t] {
        stateCache.windowOwners.filter {
            $0.value == pid && stateCache.knownWindowIDs.contains($0.key)
                && !stateCache.hiddenWindowIDs.contains($0.key)
        }
    }

    private func userHiddenReturnTarget(_ changes: WindowChanges) -> (windowID: CGWindowID, workspace: Int)? {
        guard !changes.returnedFromUserHide.isEmpty, !displayTransitionPending,
              let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let returned = changes.returnedFromUserHide.filter { stateCache.windowOwners[$0] == front }
        guard !returned.isEmpty else { return nil }
        let wsOf = { (id: CGWindowID) in self.workspaceManager.workspaceFor(id) }
        guard let target = DockAffordance.returnTarget(
            returnedWorkspaces: returned.compactMap(wsOf),
            appWorkspaces: trackedWindows(ofApp: front).keys.compactMap(wsOf),
            visibleWorkspaces: Set(workspaceManager.monitorWorkspace.values),
            visibleScratchpad: scratchpad.activeID
        ), let id = returned.filter({ wsOf($0) == target }).min() else { return nil }
        return (id, target)
    }

    private func followUserHiddenReturn(_ target: (windowID: CGWindowID, workspace: Int)) {
        hyprLog(.notice, .lifecycle, "minimized return: \(target.windowID) came back on hidden ws\(target.workspace) with its app in front — switching there")
        scratchpad.hide(reason: .workspaceAction)
        workspaceOrchestrator.switchWorkspace(target.workspace, preferredWindowID: target.windowID)
    }

    private func watchUniversalControlInput(_ name: String?) {
        if universalControlToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(universalControlToken)
            universalControlToken = NOTIFY_TOKEN_INVALID
        }
        guard let name else { return }
        var token: Int32 = NOTIFY_TOKEN_INVALID
        let rc = notify_register_dispatch(name, &token, .main) { [weak self] token in
            self?.readUniversalControlInput(token)
        }
        guard rc == NOTIFY_STATUS_OK else {
            hyprLog(.notice, .focus, "Universal Control: can't watch \(name) (notify \(rc)); the front app stands in")
            return
        }
        universalControlToken = token
        readUniversalControlInput(token)
    }

    private func readUniversalControlInput(_ token: Int32) {
        guard token == universalControlToken else { return }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK, state != universalControl.inputState else { return }
        hyprLog(.debug, .focus, "Universal Control input state \(universalControl.inputState) -> \(state)")
        applyUniversalControl(universalControl.inputStateChanged(state, at: ProcessInfo.processInfo.systemUptime),
                              to: NSWorkspace.shared.frontmostApplication)
    }

    private func universalControlHoldsKeyboard() -> Bool {
        if universalControlToken != NOTIFY_TOKEN_INVALID { readUniversalControlInput(universalControlToken) }
        return universalControl.holdsKeyboard
    }

    private func noteUniversalControl(_ app: NSRunningApplication?) {
        applyUniversalControl(universalControl.activated(bundleID: app?.bundleIdentifier,
                                                         at: ProcessInfo.processInfo.systemUptime), to: app)
    }

    private func applyUniversalControl(_ change: UniversalControlHold.Change, to app: NSRunningApplication?) {
        switch change {
        case .none:
            return
        case .tookKeyboard:
            hyprLog(.notice, .focus, "Universal Control has the keyboard (a click on the other device); "
                    + "hover keeps the dim on the window under the pointer and leaves the front app")
        case .handedBack(let back, let byClick, let deferred):
            let after = back.map { String(format: "%.2fs after the pointer came back", $0) } ?? "pointer never came back first"
            let handedAt = ProcessInfo.processInfo.systemUptime
            hyprLog(.notice, .focus, "Universal Control handed the keyboard back, \(after); front "
                    + "\(app?.bundleIdentifier ?? "?") pid=\(app?.processIdentifier ?? 0)"
                    + (byClick ? ", by a click here" : ""))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.isRunning, !self.universalControlHoldsKeyboard() else { return }
                let next = UniversalControlHold.followUp(
                    byClick: byClick, pressedSince: self.universalControl.pressed(since: handedAt - 0.5),
                    buttonDown: self.mouseButtonDown, deferred: deferred,
                    keyboardActionJustRan: self.suppressions.isSuppressed(.mouseFocus),
                    hoverFrontedSince: self.lastHoverFrontAt >= handedAt)
                switch next {
                case .leaveToClick:
                    hyprLog(.notice, .focus, "Universal Control: a click here took the keyboard; it lands as usual")
                case .refocus:
                    self.mouseTracker.refocusUnderCursor()
                case .frontDeferred:
                    hyprLog(.notice, .focus, "Universal Control: no click; fronting the window under the pointer "
                            + "(hover picked \(deferred ?? 0))")
                    self.mouseTracker.refocusUnderCursor(evenIfRecorded: true)
                case .keepKeyboardPick, .hoverTookOver:
                    break
                }
            }
        }
    }

    private func noteUniversalControlPointer() {
        guard universalControl.holdsKeyboard,
              universalControl.pointerMoved(at: ProcessInfo.processInfo.systemUptime) else { return }
        hyprLog(.notice, .focus, "Universal Control: pointer back on this Mac; the keyboard stays on the "
                + "other device until a click here")
    }

    @objc private func appDidDeactivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.apple.dock" else { return }
        if mouseTracker.dockIsActive {
            mouseTracker.dockIsActive = false
        }
    }

    @objc private func activeSpaceDidChange(_ notification: Notification) {
        if isFullscreenSuppressed(focused: focusResolver.currentFocusedWindow()) {
            focusBorder.hide()
            focusBorder.hideFloatingBorders()
            floaterStandIn.hideAll(reason: "full screen")
            dimmingOverlay.hideAll()
        } else if let w = focusResolver.currentFocusedWindow() {
            updateFocusBorder(for: w)
        }
    }

    static let remapRecheckNotifications: Set<String> = [
        NSWorkspace.didWakeNotification.rawValue,
        NSWorkspace.screensDidWakeNotification.rawValue,
        NSWorkspace.sessionDidBecomeActiveNotification.rawValue,
        "com.apple.screenIsUnlocked",
    ]

    @objc private func systemInterruption(_ notification: Notification) {
        hyprLog(.notice, .hotkey, "system interruption (\(notification.name.rawValue)) — resetting hotkey state")
        lastSystemInterruptionAt = Date()
        hotkeyManager.resetTrackingAfterTapInterruption()
        if Self.remapRecheckNotifications.contains(notification.name.rawValue) {
            KeyRemapper.reassertSuperKey(UserConfig.shared.superKey, enabled: UserConfig.shared.enabled)
        }
        mouseTracker.dockIsActive = false
        if mouseTracker.menuTracking {
            mouseTracker.menuTrackingEnded()
        }
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.systemInterruption)
        hyprLog(.notice, .lifecycle, "discovery suppressed 4s around system interruption")
        discovery.noteSystemInterruption(notification.name.rawValue)
        if DisplaySettle.resettlesAfterInterruption(transitionPending: displayTransitionPending,
                                                    sessionInterrupted: discovery.isSessionInterrupted) {
            displayChangeGeneration += 1
            suppressions.suppress(.workspaceTransition, for: DisplaySettle.wakeSettleWindow + 1)
            hyprLog(.notice, .lifecycle, "display reconcile settles \(Int(DisplaySettle.wakeSettleWindow))s from the end of the interruption")
            scheduleDisplayReconcile(stabilityWindow: DisplaySettle.wakeSettleWindow)
        }
        scratchpad.hide(reason: .displayChange)
    }

    @objc private func appDidLaunch(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            axNotifications.attach(pid: app.processIdentifier)
        }
        pollingScheduler.schedule(after: 0.5, trigger: .launch)
    }

    @objc private func appDidTerminate(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            axNotifications.detach(pid: app.processIdentifier)
            forgetApp(app.processIdentifier)
            discoveryFollowUp.forget(pid: app.processIdentifier)
        }
        pollingScheduler.schedule(trigger: .terminate)
    }

    @objc private func appVisibilityChanged(_ notification: Notification) {
        dropStandInsNoLongerAllowed("app hidden")
        pollingScheduler.schedule(after: 0.3, trigger: .visibility)
    }

    @objc private func screenParametersChanged() {
        if DisplaySettle.isSpuriousNotification(transitionPending: displayTransitionPending,
                                                fingerprint: displayFingerprint(),
                                                lastSettledFingerprint: lastDisplayFingerprint) {
            hyprLog(.debug, .lifecycle, "screenParametersChanged: fingerprint unchanged — ignoring spurious fire")
            return
        }
        let names = displayManager.screens.map { $0.localizedName }.joined(separator: ", ")
        hyprLog(.notice, .lifecycle, "screenParametersChanged fired (current screens: [\(names)])")
        if DisplaySettle.savesDepartingLayout(transitionPending: displayTransitionPending,
                                              settledKey: settledDisplayKey) {
            saveLayoutSnapshot(manual: false, displayKey: settledDisplayKey)
        }
        scratchpad.hide(reason: .displayChange)
        floaterStandIn.reset(reason: "displays changed")
        workspaceOverview.cancelSwipe()
        suppressions.suppress(.workspaceTransition, for: SuppressionDelay.displaySettle)
        displayTransitionPending = true
        displayChangeGeneration += 1
        let recentWake = DisplaySettle.isRecentWake(
            sinceInterruption: Date().timeIntervalSince(lastSystemInterruptionAt))
        if recentWake {
            suppressions.suppress(.workspaceTransition, for: DisplaySettle.wakeSettleWindow + 1)
        }
        scheduleDisplayReconcile(stabilityWindow: DisplaySettle.stabilityWindow(recentWake: recentWake))
    }

    private func scheduleDisplayReconcile(stabilityWindow: TimeInterval = DisplaySettle.normalStabilityWindow) {
        let gen = displayChangeGeneration
        let fingerprintAtSchedule = displayFingerprint()
        DispatchQueue.main.asyncAfter(deadline: .now() + stabilityWindow) { [weak self] in
            guard let self else { return }
            let decision = DisplaySettle.timerDecision(
                generationAtSchedule: gen,
                currentGeneration: self.displayChangeGeneration,
                sessionInterrupted: self.discovery.isSessionInterrupted,
                fingerprintAtSchedule: fingerprintAtSchedule,
                lastSettledFingerprint: self.lastDisplayFingerprint,
                currentFingerprint: { self.displayFingerprint() })
            let fingerprint: String
            switch decision {
            case .superseded:
                return
            case .deferredByInterruption:
                hyprLog(.notice, .lifecycle, "display reconcile deferred: session interrupted")
                self.suppressions.suppress(.workspaceTransition, for: stabilityWindow + 1)
                self.scheduleDisplayReconcile(stabilityWindow: stabilityWindow)
                return
            case .stillChanging:
                self.suppressions.suppress(.workspaceTransition, for: stabilityWindow + 1)
                self.scheduleDisplayReconcile(stabilityWindow: stabilityWindow)
                return
            case .backAsItWas:
                hyprLog(.notice, .lifecycle, "screen layout back as it was after a transition — retiling")
                self.displayTransitionPending = false
                self.suppressions.suppress(.workspaceTransition, for: SuppressionDelay.displaySettle)
                self.tileAllVisibleSpaces()
                self.floatingRulesChanged()
                return
            case .reconcile(let settled):
                fingerprint = settled
            }
            self.lastDisplayFingerprint = fingerprint
            let departedKey = self.settledDisplayKey
            self.settledDisplayKey = LayoutSnapshotStore.displayKey(screens: self.displayManager.screens)
            self.focusBorder.primaryScreenHeight = self.displayManager.primaryScreenHeight
            self.focusBrackets.primaryScreenHeight = self.displayManager.primaryScreenHeight
            self.suppressions.suppress(.workspaceTransition, for: SuppressionDelay.displaySettle)
            self.displayTransitionPending = false
            self.reconcileAfterDisplayChange(
                restoreSavedLayout: DisplaySettle.restoresAfterSettle(from: departedKey, to: self.settledDisplayKey))
            self.floatingRulesChanged()
        }
    }

    private func displayFingerprint() -> String {
        displayManager.refreshedFingerprint()
    }

    @objc private func tiledDropPreviewWorkspacesChanged() {
        tiledDrag.refreshPreview()
    }

    private func floatingRulesChanged() {
        guard isRunning else {
            floatingController.markRulesApplied()
            return
        }
        let windows = FloatingRuleSync.windowsToReapply(
            cached: Array(stateCache.cachedWindows.values), walked: accessibility.getAllWindows(),
            known: stateCache.knownWindowIDs)
        guard floatingController.rulesChanged(windows: windows) != nil else { return }
        statusPresenter.updateMenuBarState()
    }

    private func offerFailedTilePrompt(_ id: CGWindowID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.isRunning, self.stateCache.knownWindowIDs.contains(id),
                  let window = self.stateCache.cachedWindows[id],
                  self.workspaceManager.workspaceFor(id).map(self.workspaceManager.isWorkspaceVisible) == true
            else { return }
            let bundleID = window.bundleID ?? NSRunningApplication(processIdentifier: window.ownerPID)?.bundleIdentifier
            guard self.failedTilePolicy.shouldPrompt(
                bundleID: bundleID,
                isFloating: self.stateCache.floatingWindowIDs.contains(id),
                coveredByRule: window.floatingVerdict(self.config.floatingRuleBook) != nil,
                hasManualChoice: self.floatingController.manualChoice(for: id) != nil),
                  let bundleID else { return }
            self.failedTilePolicy.markAsked(bundleID)
            let appName = NSRunningApplication(processIdentifier: window.ownerPID)?.localizedName ?? bundleID
            self.failedTilePrompt.show(windowID: id, appName: appName, frame: window.frame)
        }
    }

    func showWindowRules(for id: CGWindowID) {
        guard isRunning, let info = floatingRuleCommands.info(for: id) else { return }
        let window = stateCache.cachedWindows[id]
        let icon = window.flatMap { NSRunningApplication(processIdentifier: $0.ownerPID)?.icon }
        windowRulesOverlay.show(info, ownerPID: window?.ownerPID, over: window?.frame, icon: icon)
    }

    @objc private func retileAllRequested() {
        hyprLog(.debug, .lifecycle, "retile all spaces requested")
        scratchpad.hide(reason: .workspaceAction)
        snapshotAndTile()
    }
}

private extension WindowManager {
    private func makeTiledDragFeedback() -> TiledDragFeedbackCoordinator {
        TiledDragFeedbackCoordinator(
            currentGeneration: { [tilingEngine = tilingEngine!] in tilingEngine.currentLayoutGeneration },
            displayID: { TiledDragController.tiledDragDisplayID($0) },
            screens: { [displayManager] in displayManager.screens },
            windowIDsOnWorkspace: { [workspaceManager = workspaceManager!] in workspaceManager.windowIDs(onWorkspace: $0) },
            workspaceFor: { [workspaceManager = workspaceManager!] in workspaceManager.workspaceFor($0) },
            isFloating: { [weak self] in self?.isFloating($0) ?? false },
            allWindows: { [accessibility] in accessibility.getAllWindows() },
            isAwaitingRetry: { [admissionRecovery] in admissionRecovery.phase(of: $0) == .awaitingRetry },
            hasActiveRetry: { [admissionRecovery] in admissionRecovery.hasActiveRetry(workspace: $0, screen: $1) },
            beep: { NSSound.beep() },
            showFailure: { [focusBorder] completion in
                let frame = completion.snapshot.originalFrames[completion.snapshot.draggedID]
                    ?? completion.snapshot.context.usableFrame
                return focusBorder.flashError(around: frame, windowID: completion.snapshot.draggedID,
                                              message: "Could not restore the tiled layout")
            },
            cancelFailure: { [focusBorder] in focusBorder.cancelErrorFeedback(token: $0) })
    }
}

private extension WindowManager {
    var heldWindowIDs: Set<CGWindowID> {
        accessibility.unreadableWindowIDs
            .union(discovery.heldWindowIDs.subtracting(accessibility.readWindowIDs))
    }

    private func wireAdmissionRecovery() {
        tilingEngine.heldWindowIDsSource = { [weak self] in
            guard let self else { return [] }
            return self.heldWindowIDs
                .subtracting(self.stateCache.floatingWindowIDs)
                .subtracting(self.stateCache.hiddenWindowIDs)
        }
        tilingEngine.isInNativeFullScreen = { $0.fullScreenState }
        tilingEngine.windowServerFrame = { WindowStacking.bounds(of: $0) }
        workspaceManager.isInNativeFullScreen = { $0.fullScreenState }
        tilingEngine.newcomerOriginSource = { [weak self] id in
            self?.actionDispatcher.cursorMoveOrigin(id)
        }
        tilingEngine.splitTargetSource = { [weak self] in
            guard let self else { return nil }
            let id = self.focusBorder.trackedWindowID ?? self.focusController.lastFocusedID
            return id == 0 ? nil : id
        }
        tilingEngine.pendingRecoverySource = { [weak self] in
            self?.admissionRecovery.pendingWindowIDs ?? []
        }
        minimaRevalidation.workspaceFor = { [weak self] id in self?.workspaceManager.workspaceFor(id) }
        minimaRevalidation.isFloating = { [weak self] id in self?.isFloating(id) ?? true }
        admissionRecovery.workspaceFor = { [weak self] id in self?.workspaceManager.workspaceFor(id) }
        admissionRecovery.homeScreenForWorkspace = { [weak self] ws in
            self?.workspaceManager.homeScreenForWorkspace(ws)
        }
        admissionRecovery.isWorkspaceVisible = { [weak self] ws in
            self?.workspaceManager.isWorkspaceVisible(ws) ?? false
        }
        admissionRecovery.isFloating = { [weak self] id in self?.isFloating(id) ?? true }
        admissionRecovery.isDisplayTransitionPending = { [weak self] in
            self?.displayTransitionPending ?? true
        }
        admissionRecovery.isSessionInterrupted = { [weak self] in
            self?.discovery.isSessionInterrupted ?? false
        }
        admissionRecovery.liveWindow = { [weak self] id in
            guard let self,
                  self.stateCache.knownWindowIDs.contains(id),
                  !self.stateCache.hiddenWindowIDs.contains(id),
                  let window = self.stateCache.cachedWindows[id],
                  let pid = self.stateCache.windowOwners[id],
                  NSRunningApplication(processIdentifier: pid) != nil
            else { return nil }
            return window
        }
        admissionRecovery.attempt = { [weak self] workspace, screen, bypass, keepOnTimeout in
            guard let self else { return AdmissionRecovery.AttemptResult() }
            let allWindows = self.freshWalk()
            let assigned = self.workspaceManager.windowIDs(onWorkspace: workspace)
            let windows = allWindows.filter { assigned.contains($0.windowID) }
            let result = self.tilingEngine.retryAdmission(
                windows, onWorkspace: workspace, screen: screen,
                bypassingMinimaBefore: bypass,
                refusingImpossibleArrangements: true,
                keepingUnverifiedOnTimeout: keepOnTimeout)
            self.updatePositionCache(windows: allWindows)
            return AdmissionRecovery.AttemptResult(
                placed: result.publishedIDs.intersection(bypass.keys),
                failure: result.failure,
                admission: result)
        }
        admissionRecovery.sharingOneBudget = { [weak self] body in
            guard let self else { return body() }
            self.tilingEngine.sharingOnePassBudget(body)
        }
        admissionRecovery.budgetLeft = { [weak self] in self?.tilingEngine.passBudgetLeft ?? false }
        admissionRecovery.floatInPlace = { [weak self] window, reason in
            self?.floatingController.floatInPlace(window, reason: reason)
            guard reason != AdmissionRecovery.fixedSizeCause,
                  reason != AdmissionRecovery.fitDropCause else { return }
            self?.offerFailedTilePrompt(window.windowID)
        }
        admissionRecovery.usableFrame = { [weak self] screen in
            self?.displayManager.cgRect(for: screen)
        }
        admissionRecovery.placeOnScreen = { [weak self] window, frame, screen in
            guard let self else { return }
            window.placeFloating(frame, reason: "recovery float, off screen", on: screen,
                                 displayManager: self.displayManager)
        }
        admissionRecovery.isResizable = { $0.isResizable }
        admissionRecovery.isTiled = { [weak self] id in
            guard let self, let workspace = self.workspaceManager.workspaceFor(id),
                  let screen = self.workspaceManager.homeScreenForWorkspace(workspace) else { return false }
            return self.tilingEngine.windowIDs(inTreeForWorkspace: workspace, screen: screen).contains(id)
        }
        admissionRecovery.clearUnverified = { [weak self] workspace, screen in
            self?.tilingEngine.clearUnverifiedGeometry(forWorkspace: workspace, screen: screen)
        }
        tilingEngine.fitDropsQueued = { [weak self] in
            guard let self else { return }
            self.admissionRecovery.noteDropped(self.tilingEngine.takeFitDrops())
        }
        admissionRecovery.retileVacated = { [weak self] workspace, screen in
            self?.reapplyLayout(onWorkspace: workspace, screen: screen)
        }
        admissionRecovery.isLayoutSuspended = { [weak self] in
            self?.driftMonitor.isSuspended() ?? true
        }
        admissionRecovery.retileAfterFallback = { [weak self] workspace, screen in
            guard let self else { return [] }
            let allWindows = self.freshWalk()
            let assigned = self.workspaceManager.windowIDs(onWorkspace: workspace)
            let windows = allWindows.filter { assigned.contains($0.windowID) }
            let result = self.tilingEngine.tileWindows(windows, onWorkspace: workspace,
                                                       screen: screen)
            self.updatePositionCache(windows: allWindows)
            if !result.droppedIDs.isEmpty {
                self.admissionRecovery.noteDropped([.init(workspace: workspace, screen: screen,
                                                          generation: result.generation,
                                                          ids: result.droppedIDs)])
            }
            return Set(windows.filter { !$0.isFloating
                                        && !result.droppedIDs.contains($0.windowID)
                                        && !result.publishedIDs.contains($0.windowID) }
                              .map(\.windowID))
        }
    }

    private func offerRecoveryEvidence() {
        for id in admissionRecovery.pendingWindowIDs.sorted() {
            admissionRecovery.noteEvidence(for: id)
        }
    }
}

extension WindowManager {
    static func clickFocusTarget(at point: CGPoint,
                                 overlayFrames: [(id: CGWindowID, frame: CGRect)],
                                 tiledPositions: [CGWindowID: CGRect],
                                 recoveryIDs: Set<CGWindowID> = [],
                                 stackHit: CGWindowID? = nil) -> (id: CGWindowID, reason: String)? {
        func overlayReason(_ id: CGWindowID) -> String {
            recoveryIDs.contains(id) ? "syncTracker-recovery" : "syncTracker-floating"
        }
        if let hit = stackHit {
            if overlayFrames.contains(where: { $0.id == hit }) { return (hit, overlayReason(hit)) }
            if tiledPositions[hit] != nil { return (hit, "syncTracker-tiled") }
        }
        for entry in overlayFrames where entry.frame.contains(point) {
            return (entry.id, overlayReason(entry.id))
        }
        for (wid, rect) in tiledPositions where rect.contains(point) {
            return (wid, "syncTracker-tiled")
        }
        return nil
    }
}
