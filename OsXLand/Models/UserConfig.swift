import Foundation
import Cocoa
import Combine

class UserConfig: ObservableObject {
    static let shared: UserConfig = {
        #if DEBUG
        if OverlayPreview.isRequested { return UserConfig(repairsOnLaunch: false) }
        #endif
        return UserConfig()
    }()
    let didApplyRuntimeChange = PassthroughSubject<Void, Never>()

    @Published var keybinds: [Keybind] {
        didSet { persistRuntimeChange() }
    }
    @Published var gapSize: CGFloat {
        didSet { persistRuntimeChange() }
    }
    @Published var outerPadding: CGFloat {
        didSet { persistRuntimeChange() }
    }
    @Published var enabled: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var focusFollowsMouse: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var keepCursorOnWorkspaceSwitch: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var swipeBetweenWorkspaces: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var swipeDirection: SwipeDirection {
        didSet { persistRuntimeChange() }
    }
    @Published var keepFloatingWindowsInFront: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var doubleTapSuperTogglesCapsLock: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var animateFocusIndicator: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var mouseHoverPollHz: Int {
        didSet { persistRuntimeChange() }
    }
    @Published var superKey: SuperKey {
        didSet { persistRuntimeChange() }
    }
    @Published var excludedBundleIDs: Set<String> {
        didSet {
            guard !isReloading else { return }
            persistRuntimeChange()
            floatingRulesEdited.send()
        }
    }
    @Published var showMenuBarIndicator: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var overlayAppearance: OverlayAppearance {
        didSet { persistRuntimeChange() }
    }
    @Published var maxSplitsPerMonitor: [String: Int] {
        didSet { persistRuntimeChange() }
    }
    @Published var disabledMonitors: Set<String> {
        didSet { persistRuntimeChange() }
    }
    @Published var outerPaddingPerMonitor: [String: EdgePadding] {
        didSet { persistRuntimeChange() }
    }
    @Published var workspaceMonitors: [String: [Int]] {
        didSet { persistRuntimeChange() }
    }
    @Published var workspaceMonitorsPerDisplaySet: [DisplaySetWorkspaces] {
        didSet { persistRuntimeChange() }
    }
    @Published var showFocusBorder: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var focusBorderFlash: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var showNotch: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var notchOpensOnHover: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var notchShowsScreenshots: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var focusBorderColorHex: String? {
        didSet { persistRuntimeChange() }
    }
    @Published var floatingBorderColorHex: String? {
        didSet { persistRuntimeChange() }
    }
    @Published var focusBracketStyle: FocusBracketStyle {
        didSet { persistRuntimeChange() }
    }
    @Published var focusBracketColorHex: String? {
        didSet { persistRuntimeChange() }
    }
    @Published var focusBracketRadiusOverride: CGFloat? {
        didSet { persistRuntimeChange() }
    }
    var resolvedFocusBracketRadius: CGFloat {
        focusBracketRadiusOverride ?? UserConfigDefaults.focusBracketRadius
    }
    @Published var focusBracketThicknessOverride: CGFloat? {
        didSet { persistRuntimeChange() }
    }
    var resolvedFocusBracketThickness: CGFloat {
        focusBracketThicknessOverride ?? UserConfigDefaults.focusBracketThickness
    }
    @Published var focusBracketLengthOverride: CGFloat? {
        didSet { persistRuntimeChange() }
    }
    var resolvedFocusBracketLength: CGFloat {
        focusBracketLengthOverride ?? UserConfigDefaults.focusBracketLength
    }
    @Published var dimInactiveWindows: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var dimIntensity: Double {
        didSet { persistRuntimeChange() }
    }
    @Published var chromeFadeDurationSec: Double {
        didSet { persistRuntimeChange() }
    }
    @Published var windowCornerRadiusOverride: CGFloat? {
        didSet { persistRuntimeChange() }
    }
    var windowCornerRadius: CGFloat {
        UserConfigDefaults.resolvedWindowCornerRadius(
            override: windowCornerRadiusOverride,
            forOSMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }
    @Published var scratchpadTileByDefault: Bool {
        didSet { persistRuntimeChange() }
    }
    @Published var scratchpadRegionInset: CGFloat {
        didSet { persistRuntimeChange() }
    }

    @Published var restoreLayoutOnLaunch: Bool {
        didSet { guard !isReloading else { return }; save() }
    }

    @Published var windowRules: [WindowRule] {
        didSet { persistRuntimeChange() }
    }

    @Published var scratchpads: [ScratchpadDefinition] {
        didSet { persistRuntimeChange() }
    }

    @Published var floatingRules: [FloatingRule] {
        didSet {
            guard !isReloading else { return }
            save()
            floatingRulesEdited.send()
        }
    }

    let floatingRulesEdited = PassthroughSubject<Void, Never>()
    let floatingRulesReloaded = PassthroughSubject<Void, Never>()

    @Published var overlayAccentHex: String? {
        didSet { persistRuntimeChange() }
    }
    @Published var workspaceNames: [String: String] {
        didSet { guard !isReloading else { return }; save() }
    }

    @Published var statusExportEnabled: Bool {
        didSet { guard !isReloading else { return }; save() }
    }
    @Published var statusHookCommand: String? {
        didSet { guard !isReloading else { return }; save() }
    }
    @Published var externalControlEnabled: Bool {
        didSet { guard !isReloading else { return }; save() }
    }

    @Published var iCloudSyncEnabled: Bool {
        didSet {
            if iCloudSyncEnabled, store.isLinkedByAnotherTool {
                iCloudSyncEnabled = false
            }
            if iCloudSyncEnabled {
                if store.enableICloudSync(snapshot: { [weak self] in self?.makeSavedConfig() ?? .empty },
                                          cloudWins: !joinUsesThisMac) {
                    reloadFromDisk()
                }
                if !store.isLinkedToICloud { iCloudSyncEnabled = false }
            } else {
                store.disableICloudSync(snapshot: { [weak self] in self?.makeSavedConfig() ?? .empty })
            }
            UserDefaults.standard.set(iCloudSyncEnabled, forKey: "iCloudSyncEnabled")
        }
    }

    private var joinUsesThisMac = false

    private func matchSyncSwitchToDisk() {
        guard iCloudSyncEnabled, isICloudSyncLocked, !store.isLinkedToICloud else { return }
        iCloudSyncEnabled = false
    }

    func turnOnICloudSync(usingThisMac: Bool) {
        joinUsesThisMac = usingThisMac
        iCloudSyncEnabled = true
        joinUsesThisMac = false
    }

    var iCloudCopyDiffersFromLocal: Bool { store.iCloudCopyDiffersFromLocal }

    static let showDockIconKey = "showDockIcon"
    static let showMenuBarIconKey = "showMenuBarIcon"
    static let menuBarStyleKey = "menuBarStyle"
    static let retiredMenuBarGlyphStyleKey = "menuBarGlyphStyle"

    @Published var showDockIcon: Bool {
        didSet {
            UserDefaults.standard.set(showDockIcon, forKey: Self.showDockIconKey)
            NotificationCenter.default.post(name: .osXLandDockIconChanged, object: nil)
        }
    }

    private var isReloading = false
    private(set) var xenithSettings: XenithSettings?

    private let store: ConfigStore
    private(set) var hadConfigFileAtLoad: Bool

    var configURL: URL { store.localConfigURL }

    var isICloudDriveAvailable: Bool { store.isICloudDriveAvailable }

    var isConfigReadOnly: Bool { store.isConfigReadOnly || store.isMonitorConfigReadOnly }

    var isICloudSyncLocked: Bool { store.isConfigReadOnly || store.isLinkedByAnotherTool }

    init(store: ConfigStore = ConfigStore(),
         iCloudSyncEnabled: Bool = RuntimeVariant.inheritedBool(forKey: "iCloudSyncEnabled"),
         showDockIcon: Bool = RuntimeVariant.inheritedBool(forKey: UserConfig.showDockIconKey),
         repairsOnLaunch: Bool = true,
         freshInstall: Bool = RuntimeVariant.looksLikeFreshInstall()) {
        self.store = store
        self.iCloudSyncEnabled = iCloudSyncEnabled && !store.isLinkedByAnotherTool
        self.showDockIcon = showDockIcon

        let monitorConfig = store.loadSavedMonitorConfig()
        let savedRead = store.readSavedConfig()
        let savedConfig = savedRead.value
        if case .missing = savedRead { self.hadConfigFileAtLoad = false } else { self.hadConfigFileAtLoad = true }
        self.statusExportEnabled = monitorConfig?.statusExportEnabled ?? false
        self.statusHookCommand = monitorConfig?.statusHookCommand
        self.externalControlEnabled = monitorConfig?.externalControlEnabled ?? false

        if let saved = savedConfig {
            let keybinds = Self.mergeDefaults(saved: saved.keybinds,
                                              offered: saved.offeredDefaultKeys.map(Set.init),
                                              fromVersion: ConfigMigration.schemaVersion(of: saved))
            self.keybinds = keybinds
            self.gapSize = saved.gapSize
            self.outerPadding = saved.outerPadding
            self.enabled = saved.enabled
            self.focusFollowsMouse = saved.focusFollowsMouse ?? UserConfigDefaults.focusFollowsMouse
            self.keepCursorOnWorkspaceSwitch = saved.keepCursorOnWorkspaceSwitch ?? UserConfigDefaults.keepCursorOnWorkspaceSwitch
            self.swipeBetweenWorkspaces = saved.swipeBetweenWorkspaces ?? UserConfigDefaults.swipeBetweenWorkspaces
            self.swipeDirection = saved.swipeDirection ?? UserConfigDefaults.swipeDirection
            self.keepFloatingWindowsInFront = saved.keepFloatingWindowsInFront ?? UserConfigDefaults.keepFloatingWindowsInFront
            self.doubleTapSuperTogglesCapsLock = saved.doubleTapSuperTogglesCapsLock ?? UserConfigDefaults.doubleTapSuperTogglesCapsLock
            self.animateFocusIndicator = saved.animateFocusIndicator ?? UserConfigDefaults.animateFocusIndicator
            self.mouseHoverPollHz = saved.mouseHoverPollHz ?? UserConfigDefaults.mouseHoverPollHz
            self.superKey = saved.superKey ?? UserConfigDefaults.superKey
            self.excludedBundleIDs = Set(saved.excludedBundleIDs ?? Self.defaultExcludedBundleIDs)
            self.showMenuBarIndicator = saved.showMenuBarIndicator ?? UserConfigDefaults.showMenuBarIndicator
            self.overlayAppearance = saved.overlayAppearance ?? UserConfigDefaults.overlayAppearance
            self.showFocusBorder = saved.showFocusBorder ?? UserConfigDefaults.showFocusBorder
            self.focusBorderFlash = saved.focusBorderFlash ?? UserConfigDefaults.focusBorderFlash
            self.showNotch = saved.showNotch ?? UserConfigDefaults.showNotch
            self.notchOpensOnHover = saved.notchOpensOnHover ?? UserConfigDefaults.notchOpensOnHover
            self.notchShowsScreenshots = saved.notchShowsScreenshots ?? UserConfigDefaults.notchShowsScreenshots
            self.focusBorderColorHex = saved.focusBorderColorHex
            self.floatingBorderColorHex = saved.floatingBorderColorHex
            self.focusBracketStyle = saved.focusBracketStyle ?? UserConfigDefaults.focusBracketStyle
            self.focusBracketColorHex = ConfigMigration.resolveFocusBracketColor(saved: saved)
            self.focusBracketRadiusOverride = saved.focusBracketRadius
            self.focusBracketThicknessOverride = saved.focusBracketThickness
            self.focusBracketLengthOverride = Self.resolveSavedFocusBracketLength(saved)
            self.dimInactiveWindows = saved.dimInactiveWindows ?? UserConfigDefaults.dimInactiveWindows
            self.dimIntensity = saved.dimIntensity ?? UserConfigDefaults.dimIntensity
            self.chromeFadeDurationSec = saved.chromeFadeDurationSec ?? UserConfigDefaults.chromeFadeDurationSec
            self.windowCornerRadiusOverride = saved.windowCornerRadius
            self.scratchpadTileByDefault = saved.scratchpadTileByDefault ?? UserConfigDefaults.scratchpadTileByDefault
            self.scratchpadRegionInset = saved.scratchpadRegionInset ?? UserConfigDefaults.scratchpadRegionInset
            self.restoreLayoutOnLaunch = saved.restoreLayoutOnLaunch ?? UserConfigDefaults.restoreLayoutOnLaunch
            self.windowRules = saved.windowRules ?? []
            self.scratchpads = ScratchpadConfig.reconcile(definitions: saved.scratchpads ?? [],
                                                          rules: saved.windowRules ?? [], keybinds: keybinds)
            self.floatingRules = saved.floatingRules ?? []
            self.overlayAccentHex = saved.overlayAccentHex
            self.workspaceNames = saved.workspaceNames ?? [:]
        } else {
            self.keybinds = Keybind.defaults
            self.gapSize = UserConfigDefaults.gapSize
            self.outerPadding = UserConfigDefaults.outerPadding
            self.enabled = UserConfigDefaults.enabled
            self.focusFollowsMouse = UserConfigDefaults.focusFollowsMouse
            self.keepCursorOnWorkspaceSwitch = UserConfigDefaults.keepCursorOnWorkspaceSwitch
            self.swipeBetweenWorkspaces = UserConfigDefaults.swipeBetweenWorkspaces
            self.swipeDirection = UserConfigDefaults.swipeDirection
            self.keepFloatingWindowsInFront = UserConfigDefaults.keepFloatingWindowsInFront
            self.doubleTapSuperTogglesCapsLock = freshInstall
                ? UserConfigDefaults.freshInstallDoubleTapSuperTogglesCapsLock
                : UserConfigDefaults.doubleTapSuperTogglesCapsLock
            self.animateFocusIndicator = UserConfigDefaults.animateFocusIndicator
            self.mouseHoverPollHz = UserConfigDefaults.mouseHoverPollHz
            self.superKey = UserConfigDefaults.superKey
            self.excludedBundleIDs = Set(Self.defaultExcludedBundleIDs)
            self.showMenuBarIndicator = UserConfigDefaults.showMenuBarIndicator
            self.overlayAppearance = UserConfigDefaults.overlayAppearance
            self.showFocusBorder = UserConfigDefaults.showFocusBorder
            self.focusBorderFlash = UserConfigDefaults.focusBorderFlash
            self.showNotch = UserConfigDefaults.showNotch
            self.notchOpensOnHover = UserConfigDefaults.notchOpensOnHover
            self.notchShowsScreenshots = UserConfigDefaults.notchShowsScreenshots
            self.focusBorderColorHex = nil
            self.floatingBorderColorHex = nil
            self.focusBracketStyle = UserConfigDefaults.focusBracketStyle
            self.focusBracketColorHex = nil
            self.focusBracketRadiusOverride = nil
            self.focusBracketThicknessOverride = nil
            self.focusBracketLengthOverride = nil
            self.dimInactiveWindows = UserConfigDefaults.dimInactiveWindows
            self.dimIntensity = UserConfigDefaults.dimIntensity
            self.chromeFadeDurationSec = UserConfigDefaults.chromeFadeDurationSec
            self.windowCornerRadiusOverride = nil
            self.scratchpadTileByDefault = UserConfigDefaults.scratchpadTileByDefault
            self.scratchpadRegionInset = UserConfigDefaults.scratchpadRegionInset
            self.restoreLayoutOnLaunch = UserConfigDefaults.restoreLayoutOnLaunch
            self.windowRules = []
            self.scratchpads = []
            self.floatingRules = []
            self.overlayAccentHex = nil
            self.workspaceNames = [:]
        }

        let resolved = ConfigMigration.resolveMonitorConfig(local: monitorConfig, embedded: savedConfig)
        self.maxSplitsPerMonitor = resolved.maxSplits
        self.disabledMonitors = resolved.disabled
        self.outerPaddingPerMonitor = monitorConfig?.outerPaddingPerMonitor ?? [:]
        self.workspaceMonitors = monitorConfig?.workspaceMonitors ?? [:]
        self.workspaceMonitorsPerDisplaySet = monitorConfig?.workspaceMonitorsPerDisplaySet ?? []

        var relinked = false
        if iCloudSyncEnabled, repairsOnLaunch {
            relinked = store.ensureICloudSymlinkIntegrity(snapshot: { [weak self] in self?.makeSavedConfig() ?? .empty })
        }
        store.holdWritesIfLinkUnusable()

        if resolved.needsLocalWrite, repairsOnLaunch {
            store.writeSavedMonitorConfig(makeSavedMonitorConfig())
        }

        if relinked {
            hadConfigFileAtLoad = true
            reloadFromDisk()
        }

        store.onFileChanged = { [weak self] in
            self?.matchSyncSwitchToDisk()
            self?.reloadFromDisk()
        }
        store.startFileWatcher()
    }

    static func mergeNewDefaults(saved: [Keybind],
                                 fromVersion version: Int = ConfigMigration.currentVersion) -> [Keybind] {
        mergeDefaults(saved: saved, offered: nil, fromVersion: version)
    }

    static func mergeDefaults(saved: [Keybind], offered: Set<String>?,
                              fromVersion version: Int = ConfigMigration.currentVersion) -> [Keybind] {
        let offered = saved.isEmpty ? nil : offered
        let toggleMigrated = ConfigMigration.migrateToggleFloating(saved: saved)
        let floatingMigrated = ConfigMigration.migrateFocusFloating(saved: toggleMigrated)
        let saved = ConfigMigration.migrateSuperFToMaximize(saved: floatingMigrated, fromVersion: version)
        let savedActions = Set(saved.map { "\($0.action)" })
        let takenChords = Set(saved.map { "\($0.modifiers.rawValue)-\($0.keyCode)" })
        var merged = saved
        for bind in Keybind.defaults {
            if let offered, offered.contains(Keybind.defaultName(of: bind)) { continue }
            guard !Keybind.isPrimaryDefault(bind) || !savedActions.contains("\(bind.action)") else { continue }
            guard !takenChords.contains("\(bind.modifiers.rawValue)-\(bind.keyCode)") else {
                hyprLog(.notice, .config, "default keybind for \(bind.action) not injected — chord already bound by user")
                continue
            }
            merged.append(bind)
        }
        return merged
    }

    static func restoreDefaultKeysPlan(for binds: [Keybind]) -> DefaultKeysRestore {
        let actions = Set(binds.map { "\($0.action)" })
        var added: [Keybind] = []
        var blocked: [DefaultKeysRestore.Blocked] = []
        for bind in Keybind.defaults where !actions.contains("\(bind.action)") {
            if let holder = binds.conflict(with: bind, editing: nil) {
                blocked.append(.init(bind: bind, holder: holder))
            } else {
                added.append(bind)
            }
        }
        return DefaultKeysRestore(added: added, blocked: blocked)
    }

    @discardableResult
    func restoreDefaultKeys() -> DefaultKeysRestore {
        let plan = Self.restoreDefaultKeysPlan(for: keybinds)
        hyprLog(.notice, .config,
                "restore default keys: \(plan.added.count) added, \(plan.blocked.count) left out (chord in use)")
        if !plan.added.isEmpty { keybinds += plan.added }
        return plan
    }

    static let defaultExcludedBundleIDs: [String] = [
        "com.apple.FaceTime",
        "com.apple.systempreferences",
    ]

    private static func resolveSavedFocusBracketLength(_ saved: SavedConfig) -> CGFloat {
        if let length = saved.focusBracketLength { return max(4, min(40, length)) }
        let savedThickness = saved.focusBracketThickness ?? 3
        let thickness = max(1, min(6, savedThickness))
        let legacyLength: CGFloat = 14 * (thickness / 3)
        return max(4, min(40, legacyLength))
    }

    func save() {
        store.writeSavedConfig(makeSavedConfig())
        store.writeSavedMonitorConfig(makeSavedMonitorConfig())
    }

    private func makeSavedMonitorConfig() -> SavedMonitorConfig {
        let savedPadding = outerPaddingPerMonitor.filter { !$0.value.isEmpty }
        let savedWorkspaces = workspaceMonitors.filter { !$0.value.isEmpty }
        let savedSets = workspaceMonitorsPerDisplaySet.map {
            DisplaySetWorkspaces(displays: $0.displays, workspaceMonitors: $0.workspaceMonitors.filter { !$0.value.isEmpty })
        }
        return SavedMonitorConfig(
            maxSplitsPerMonitor: maxSplitsPerMonitor,
            disabledMonitors: Array(disabledMonitors),
            outerPaddingPerMonitor: savedPadding.isEmpty ? nil : savedPadding,
            workspaceMonitors: savedWorkspaces.isEmpty ? nil : savedWorkspaces,
            workspaceMonitorsPerDisplaySet: savedSets.isEmpty ? nil : savedSets,
            statusExportEnabled: statusExportEnabled ? true : nil,
            statusHookCommand: statusHookCommand?.isEmpty == false ? statusHookCommand : nil,
            externalControlEnabled: externalControlEnabled ? true : nil)
    }

    private func persistRuntimeChange() {
        guard !isReloading else { return }
        save()
        didApplyRuntimeChange.send()
    }

    private func makeSavedConfig() -> SavedConfig {
        SavedConfig(
            version: ConfigMigration.currentVersion,
            keybinds: keybinds, gapSize: gapSize,
            outerPadding: outerPadding, enabled: enabled,
            focusFollowsMouse: focusFollowsMouse,
            superKey: superKey,
            excludedBundleIDs: Array(excludedBundleIDs),
            showMenuBarIndicator: showMenuBarIndicator,
            overlayAppearance: overlayAppearance,
            maxSplitsPerMonitor: nil,
            disabledMonitors: nil,
            showFocusBorder: showFocusBorder,
            focusBorderColorHex: focusBorderColorHex,
            floatingBorderColorHex: floatingBorderColorHex,
            focusBracketStyle: focusBracketStyle,
            focusBracketColorHex: focusBracketColorHex,
            focusBracketRadius: focusBracketRadiusOverride,
            focusBracketThickness: focusBracketThicknessOverride,
            focusBracketLength: resolvedFocusBracketLength,
            dimInactiveWindows: dimInactiveWindows,
            dimIntensity: dimIntensity,
            mouseHoverPollHz: mouseHoverPollHz,
            chromeFadeDurationSec: chromeFadeDurationSec,
            windowCornerRadius: windowCornerRadiusOverride,
            scratchpadTileByDefault: scratchpadTileByDefault,
            scratchpadRegionInset: scratchpadRegionInset,
            restoreLayoutOnLaunch: restoreLayoutOnLaunch,
            windowRules: windowRules.isEmpty ? nil : windowRules,
            floatingRules: floatingRules.isEmpty ? nil : floatingRules,
            workspaceNames: workspaceNames.isEmpty ? nil : workspaceNames,
            overlayAccentHex: overlayAccentHex,
            keepCursorOnWorkspaceSwitch: keepCursorOnWorkspaceSwitch,
            keepFloatingWindowsInFront: keepFloatingWindowsInFront,
            animateFocusIndicator: animateFocusIndicator,
            focusBorderFlash: focusBorderFlash,
            showNotch: showNotch,
            notchOpensOnHover: notchOpensOnHover,
            notchShowsScreenshots: notchShowsScreenshots,
            doubleTapSuperTogglesCapsLock: doubleTapSuperTogglesCapsLock,
            scratchpads: scratchpads.isEmpty ? nil : scratchpads,
            offeredDefaultKeys: Keybind.defaultKeyNames.sorted(),
            swipeBetweenWorkspaces: swipeBetweenWorkspaces,
            swipeDirection: swipeDirection)
    }

    func resetToDefaults() {
        guard store.keepCopiesBeforeReset() else { return }
        isReloading = true
        keybinds = Keybind.defaults
        gapSize = UserConfigDefaults.gapSize
        outerPadding = UserConfigDefaults.outerPadding
        enabled = UserConfigDefaults.enabled
        focusFollowsMouse = UserConfigDefaults.focusFollowsMouse
        keepCursorOnWorkspaceSwitch = UserConfigDefaults.keepCursorOnWorkspaceSwitch
        swipeBetweenWorkspaces = UserConfigDefaults.swipeBetweenWorkspaces
        swipeDirection = UserConfigDefaults.swipeDirection
        keepFloatingWindowsInFront = UserConfigDefaults.keepFloatingWindowsInFront
        doubleTapSuperTogglesCapsLock = UserConfigDefaults.freshInstallDoubleTapSuperTogglesCapsLock
        animateFocusIndicator = UserConfigDefaults.animateFocusIndicator
        mouseHoverPollHz = UserConfigDefaults.mouseHoverPollHz
        superKey = UserConfigDefaults.superKey
        excludedBundleIDs = Set(Self.defaultExcludedBundleIDs)
        showMenuBarIndicator = UserConfigDefaults.showMenuBarIndicator
        overlayAppearance = UserConfigDefaults.overlayAppearance
        maxSplitsPerMonitor = [:]
        disabledMonitors = []
        outerPaddingPerMonitor = [:]
        workspaceMonitors = [:]
        workspaceMonitorsPerDisplaySet = []
        showFocusBorder = UserConfigDefaults.showFocusBorder
        focusBorderFlash = UserConfigDefaults.focusBorderFlash
        showNotch = UserConfigDefaults.showNotch
        notchOpensOnHover = UserConfigDefaults.notchOpensOnHover
        notchShowsScreenshots = UserConfigDefaults.notchShowsScreenshots
        focusBorderColorHex = nil
        floatingBorderColorHex = nil
        overlayAccentHex = nil
        focusBracketStyle = UserConfigDefaults.focusBracketStyle
        focusBracketColorHex = nil
        focusBracketRadiusOverride = nil
        focusBracketThicknessOverride = nil
        focusBracketLengthOverride = nil
        dimInactiveWindows = UserConfigDefaults.dimInactiveWindows
        dimIntensity = UserConfigDefaults.dimIntensity
        chromeFadeDurationSec = UserConfigDefaults.chromeFadeDurationSec
        windowCornerRadiusOverride = nil
        scratchpadTileByDefault = UserConfigDefaults.scratchpadTileByDefault
        scratchpadRegionInset = UserConfigDefaults.scratchpadRegionInset
        restoreLayoutOnLaunch = UserConfigDefaults.restoreLayoutOnLaunch
        windowRules = []
        scratchpads = []
        floatingRules = []
        workspaceNames = [:]
        statusExportEnabled = false
        statusHookCommand = nil
        externalControlEnabled = false
        isReloading = false
        save()
        didApplyRuntimeChange.send()
        floatingRulesReloaded.send()
    }

    func resetKeybindsToDefaults() {
        let doubleTap = UserConfigDefaults.freshInstallDoubleTapSuperTogglesCapsLock
        let next = Self.keybindsAfterReset(keybinds)
        guard keybinds != next || doubleTapSuperTogglesCapsLock != doubleTap,
              store.keepCopiesBeforeReset(includingMonitorConfig: false) else { return }
        keybinds = next
        doubleTapSuperTogglesCapsLock = doubleTap
    }

    static func keybindsAfterReset(_ binds: [Keybind]) -> [Keybind] {
        let defaultChords = Set(Keybind.defaults.map(\.id))
        var kept = Keybind.defaults
        for bind in binds where ScratchpadConfig.isScratchpadKey(bind) && !defaultChords.contains(bind.id) {
            guard kept.conflict(with: bind, editing: nil) == nil else { continue }
            kept.append(bind)
        }
        return kept
    }

    func resetAppearanceToDefaults() {
        guard store.keepCopiesBeforeReset() else { return }
        isReloading = true
        overlayAppearance = UserConfigDefaults.overlayAppearance
        animateFocusIndicator = UserConfigDefaults.animateFocusIndicator
        dimInactiveWindows = UserConfigDefaults.dimInactiveWindows
        dimIntensity = UserConfigDefaults.dimIntensity
        focusBracketStyle = UserConfigDefaults.focusBracketStyle
        focusBracketColorHex = nil
        focusBracketRadiusOverride = nil
        focusBracketThicknessOverride = nil
        focusBracketLengthOverride = nil
        windowCornerRadiusOverride = nil
        showFocusBorder = UserConfigDefaults.showFocusBorder
        focusBorderFlash = UserConfigDefaults.focusBorderFlash
        showNotch = UserConfigDefaults.showNotch
        notchOpensOnHover = UserConfigDefaults.notchOpensOnHover
        notchShowsScreenshots = UserConfigDefaults.notchShowsScreenshots
        focusBorderColorHex = nil
        floatingBorderColorHex = nil
        overlayAccentHex = nil
        chromeFadeDurationSec = UserConfigDefaults.chromeFadeDurationSec
        isReloading = false
        save()
        didApplyRuntimeChange.send()
    }

    enum ResetScope: CaseIterable {
        case general, tiling, workspaces, monitors, mouse
    }

    func resetToDefaults(_ scope: ResetScope) {
        guard store.keepCopiesBeforeReset() else { return }
        isReloading = true
        switch scope {
        case .general:
            enabled = UserConfigDefaults.enabled
            restoreLayoutOnLaunch = UserConfigDefaults.restoreLayoutOnLaunch
        case .tiling:
            gapSize = UserConfigDefaults.gapSize
            outerPadding = UserConfigDefaults.outerPadding
            excludedBundleIDs = Set(Self.defaultExcludedBundleIDs)
            floatingRules = []
            keepFloatingWindowsInFront = UserConfigDefaults.keepFloatingWindowsInFront
        case .workspaces:
            workspaceNames = [:]
            windowRules = []
            scratchpads = []
            keybinds.removeAll(where: ScratchpadConfig.isScratchpadKey)
            scratchpadTileByDefault = UserConfigDefaults.scratchpadTileByDefault
            scratchpadRegionInset = UserConfigDefaults.scratchpadRegionInset
        case .monitors:
            maxSplitsPerMonitor = [:]
            disabledMonitors = []
            outerPaddingPerMonitor = [:]
            workspaceMonitors = [:]
            workspaceMonitorsPerDisplaySet = []
        case .mouse:
            focusFollowsMouse = UserConfigDefaults.focusFollowsMouse
            mouseHoverPollHz = UserConfigDefaults.mouseHoverPollHz
            keepCursorOnWorkspaceSwitch = UserConfigDefaults.keepCursorOnWorkspaceSwitch
            swipeBetweenWorkspaces = UserConfigDefaults.swipeBetweenWorkspaces
            swipeDirection = UserConfigDefaults.swipeDirection
        }
        isReloading = false
        save()
        didApplyRuntimeChange.send()
        if scope == .tiling { floatingRulesReloaded.send() }
    }

    func setFocusIndicators(showCorners: Bool, showBorders: Bool) {
        isReloading = true
        focusBracketStyle = showCorners
            ? (focusBracketStyle == .off ? UserConfigDefaults.focusBracketStyle : focusBracketStyle)
            : .off
        showFocusBorder = showBorders
        isReloading = false
        save()
        didApplyRuntimeChange.send()
    }

    var resolvedDropPreviewColor: NSColor {
        Self.dropPreviewColorHex(bracketStyle: focusBracketStyle, bracketHex: focusBracketColorHex,
                                 showBorder: showFocusBorder, borderHex: focusBorderColorHex)
            .flatMap(NSColor.fromHex) ?? NSColor.hyprCyan
    }

    static func dropPreviewColorHex(bracketStyle: FocusBracketStyle, bracketHex: String?,
                                    showBorder: Bool, borderHex: String?) -> String? {
        if bracketStyle != .off, let bracketHex, NSColor.fromHex(bracketHex) != nil { return bracketHex }
        if showBorder, let borderHex, NSColor.fromHex(borderHex) != nil { return borderHex }
        return nil
    }

    var resolvedFocusBorderColor: NSColor {
        if let hex = focusBorderColorHex, let c = NSColor.fromHex(hex) { return c }
        return NSColor.hyprCyan
    }

    var resolvedFloatingBorderColor: NSColor {
        if let hex = floatingBorderColorHex, let c = NSColor.fromHex(hex) { return c }
        return NSColor.hyprMagenta
    }

    var resolvedFocusBracketColor: NSColor {
        if let hex = focusBracketColorHex, let color = NSColor.fromHex(hex) { return color }
        return UserConfigDefaults.focusBracketColor
    }

    func reloadFromDisk() {
        guard let saved = store.loadSavedConfig() else {
            guard let mc = store.loadSavedMonitorConfig() else { return }
            isReloading = true
            applyMonitorConfig(mc)
            isReloading = false
            didApplyRuntimeChange.send()
            return
        }

        isReloading = true
        keybinds = Self.mergeDefaults(saved: saved.keybinds,
                                      offered: saved.offeredDefaultKeys.map(Set.init),
                                      fromVersion: ConfigMigration.schemaVersion(of: saved))
        gapSize = saved.gapSize
        outerPadding = saved.outerPadding
        enabled = saved.enabled
        focusFollowsMouse = saved.focusFollowsMouse ?? UserConfigDefaults.focusFollowsMouse
        keepCursorOnWorkspaceSwitch = saved.keepCursorOnWorkspaceSwitch ?? UserConfigDefaults.keepCursorOnWorkspaceSwitch
        swipeBetweenWorkspaces = saved.swipeBetweenWorkspaces ?? UserConfigDefaults.swipeBetweenWorkspaces
        swipeDirection = saved.swipeDirection ?? UserConfigDefaults.swipeDirection
        keepFloatingWindowsInFront = saved.keepFloatingWindowsInFront ?? UserConfigDefaults.keepFloatingWindowsInFront
        doubleTapSuperTogglesCapsLock = saved.doubleTapSuperTogglesCapsLock ?? UserConfigDefaults.doubleTapSuperTogglesCapsLock
        animateFocusIndicator = saved.animateFocusIndicator ?? UserConfigDefaults.animateFocusIndicator
        mouseHoverPollHz = saved.mouseHoverPollHz ?? UserConfigDefaults.mouseHoverPollHz
        superKey = saved.superKey ?? UserConfigDefaults.superKey
        excludedBundleIDs = Set(saved.excludedBundleIDs ?? Self.defaultExcludedBundleIDs)
        showMenuBarIndicator = saved.showMenuBarIndicator ?? UserConfigDefaults.showMenuBarIndicator
        overlayAppearance = saved.overlayAppearance ?? UserConfigDefaults.overlayAppearance
        showFocusBorder = saved.showFocusBorder ?? UserConfigDefaults.showFocusBorder
        focusBorderFlash = saved.focusBorderFlash ?? UserConfigDefaults.focusBorderFlash
        showNotch = saved.showNotch ?? UserConfigDefaults.showNotch
        notchOpensOnHover = saved.notchOpensOnHover ?? UserConfigDefaults.notchOpensOnHover
        notchShowsScreenshots = saved.notchShowsScreenshots ?? UserConfigDefaults.notchShowsScreenshots
        focusBorderColorHex = saved.focusBorderColorHex
        floatingBorderColorHex = saved.floatingBorderColorHex
        focusBracketStyle = saved.focusBracketStyle ?? UserConfigDefaults.focusBracketStyle
        focusBracketColorHex = ConfigMigration.resolveFocusBracketColor(saved: saved)
        focusBracketRadiusOverride = saved.focusBracketRadius
        focusBracketThicknessOverride = saved.focusBracketThickness
        focusBracketLengthOverride = Self.resolveSavedFocusBracketLength(saved)
        dimInactiveWindows = saved.dimInactiveWindows ?? UserConfigDefaults.dimInactiveWindows
        dimIntensity = saved.dimIntensity ?? UserConfigDefaults.dimIntensity
        chromeFadeDurationSec = saved.chromeFadeDurationSec ?? UserConfigDefaults.chromeFadeDurationSec
        windowCornerRadiusOverride = saved.windowCornerRadius
        scratchpadTileByDefault = saved.scratchpadTileByDefault ?? UserConfigDefaults.scratchpadTileByDefault
        scratchpadRegionInset = saved.scratchpadRegionInset ?? UserConfigDefaults.scratchpadRegionInset
        restoreLayoutOnLaunch = saved.restoreLayoutOnLaunch ?? UserConfigDefaults.restoreLayoutOnLaunch
        windowRules = saved.windowRules ?? []
        scratchpads = ScratchpadConfig.reconcile(definitions: saved.scratchpads ?? [],
                                                 rules: windowRules, keybinds: keybinds)
        floatingRules = saved.floatingRules ?? []
        overlayAccentHex = saved.overlayAccentHex
        workspaceNames = saved.workspaceNames ?? [:]

        if let mc = store.loadSavedMonitorConfig() {
            applyMonitorConfig(mc)
        }

        if let xenithSettings { assignXenith(xenithSettings) }

        isReloading = false
        didApplyRuntimeChange.send()
        floatingRulesReloaded.send()
    }

    func applyXenith(_ settings: XenithSettings?) {
        xenithSettings = settings
        if let settings {
            isReloading = true
            assignXenith(settings)
            isReloading = false
            didApplyRuntimeChange.send()
            floatingRulesReloaded.send()
        } else {
            reloadFromDisk()
        }
    }

    private func assignXenith(_ s: XenithSettings) {
        keybinds = s.keybinds
        superKey = s.superKey
        doubleTapSuperTogglesCapsLock = s.doubleTapSuperTogglesCapsLock
        focusFollowsMouse = s.focusFollowsMouse
        mouseHoverPollHz = s.mouseHoverPollHz
        swipeBetweenWorkspaces = s.swipeBetweenWorkspaces
        swipeDirection = s.swipeDirection
        gapSize = s.gapSize
        outerPadding = s.outerPadding
        keepCursorOnWorkspaceSwitch = s.keepCursorOnWorkspaceSwitch
        keepFloatingWindowsInFront = s.keepFloatingWindowsInFront
        restoreLayoutOnLaunch = s.restoreLayoutOnLaunch
        focusBracketStyle = s.focusBracketStyle
        focusBracketColorHex = s.focusBracketColorHex
        floatingBorderColorHex = s.floatingBorderColorHex
        windowCornerRadiusOverride = s.windowCornerRadius
        showFocusBorder = s.showFocusBorder
        focusBorderColorHex = s.focusBorderColorHex
        focusBorderFlash = s.focusBorderFlash
        animateFocusIndicator = s.animateFocusIndicator
        dimInactiveWindows = s.dimInactiveWindows
        dimIntensity = s.dimIntensity
        chromeFadeDurationSec = s.chromeFadeDurationSec
        showNotch = s.showNotch
        notchOpensOnHover = s.notchOpensOnHover
        notchShowsScreenshots = s.notchShowsScreenshots
        windowRules = s.windowRules
        floatingRules = s.floatingRules
        excludedBundleIDs = s.excludedBundleIDs
        workspaceNames = s.workspaceNames
        externalControlEnabled = s.externalControlEnabled
        focusBracketRadiusOverride = s.focusBracketRadius
        focusBracketThicknessOverride = s.focusBracketThickness
        focusBracketLengthOverride = s.focusBracketLength
        scratchpadTileByDefault = s.scratchpadTileByDefault
        scratchpadRegionInset = s.scratchpadRegionInset
        scratchpads = s.scratchpads
        overlayAppearance = s.overlayAppearance
        overlayAccentHex = s.overlayAccentHex
        statusExportEnabled = s.statusExportEnabled
        statusHookCommand = s.statusHookCommand
        if let m = s.monitors {
            workspaceMonitors = m.workspaces
            workspaceMonitorsPerDisplaySet = []
            outerPaddingPerMonitor = m.outerPadding
            maxSplitsPerMonitor = m.maxSplits
            disabledMonitors = m.disabled
        }
    }

    private func applyMonitorConfig(_ mc: SavedMonitorConfig) {
        maxSplitsPerMonitor = mc.maxSplitsPerMonitor ?? [:]
        disabledMonitors = Set(mc.disabledMonitors ?? [])
        outerPaddingPerMonitor = mc.outerPaddingPerMonitor ?? [:]
        workspaceMonitors = mc.workspaceMonitors ?? [:]
        workspaceMonitorsPerDisplaySet = mc.workspaceMonitorsPerDisplaySet ?? []
        statusExportEnabled = mc.statusExportEnabled ?? false
        statusHookCommand = mc.statusHookCommand
        externalControlEnabled = mc.externalControlEnabled ?? false
    }
}

extension SavedConfig {
    static var empty: SavedConfig {
        SavedConfig(
            version: nil,
            keybinds: [],
            gapSize: UserConfigDefaults.gapSize,
            outerPadding: UserConfigDefaults.outerPadding,
            enabled: UserConfigDefaults.enabled,
            focusFollowsMouse: UserConfigDefaults.focusFollowsMouse,
            superKey: UserConfigDefaults.superKey,
            excludedBundleIDs: nil,
            showMenuBarIndicator: UserConfigDefaults.showMenuBarIndicator,
            overlayAppearance: UserConfigDefaults.overlayAppearance,
            maxSplitsPerMonitor: nil, disabledMonitors: nil,
            showFocusBorder: UserConfigDefaults.showFocusBorder,
            focusBorderColorHex: nil, floatingBorderColorHex: nil,
            focusBracketStyle: UserConfigDefaults.focusBracketStyle,
            focusBracketColorHex: nil,
            focusBracketRadius: nil,
            focusBracketThickness: nil,
            focusBracketLength: UserConfigDefaults.focusBracketLength,
            dimInactiveWindows: UserConfigDefaults.dimInactiveWindows,
            dimIntensity: UserConfigDefaults.dimIntensity,
            mouseHoverPollHz: UserConfigDefaults.mouseHoverPollHz,
            chromeFadeDurationSec: UserConfigDefaults.chromeFadeDurationSec,
            windowCornerRadius: nil,
            scratchpadTileByDefault: UserConfigDefaults.scratchpadTileByDefault,
            scratchpadRegionInset: UserConfigDefaults.scratchpadRegionInset,
            restoreLayoutOnLaunch: UserConfigDefaults.restoreLayoutOnLaunch)
    }
}

extension UserConfig {
    static func workspaceDisplayName(_ workspace: Int, names: [String: String],
                                     fallback: String? = nil) -> String {
        let name = names[String(workspace)]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? fallback ?? "Workspace \(workspace)" : name
    }
}

extension NSColor {
    static func fromHex(_ hex: String) -> NSColor? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let val = UInt64(h, radix: 16) else {
            hyprLog(.warning, .config,
                    "malformed hex color '\(hex)'; falling back to system default")
            return nil
        }
        return NSColor(red: CGFloat((val >> 16) & 0xFF) / 255,
                       green: CGFloat((val >> 8) & 0xFF) / 255,
                       blue: CGFloat(val & 0xFF) / 255, alpha: 1.0)
    }

    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "007AFF" }
        return String(format: "%02X%02X%02X",
                      Int(c.redComponent * 255),
                      Int(c.greenComponent * 255),
                      Int(c.blueComponent * 255))
    }
}

extension UserConfig {
    func workspaces(on name: String, connectedNames: [String]) -> Set<Int> {
        Set(WorkspaceHomeResolver.mapping(forDisplays: connectedNames,
                                          perSet: workspaceMonitorsPerDisplaySet,
                                          fallback: workspaceMonitors)[name] ?? [])
    }

    func setWorkspaces(_ workspaces: Set<Int>, on name: String, connectedNames: [String]) {
        guard let next = WorkspaceHomeResolver.editing(workspaces, for: name, connectedNames: connectedNames,
                                                       perSet: workspaceMonitorsPerDisplaySet,
                                                       fallback: workspaceMonitors) else { return }
        workspaceMonitorsPerDisplaySet = next
    }
}

extension UserConfig {
    func scratchpadName(_ id: ScratchpadID) -> String {
        if id.isMain { return "scratchpad" }
        return scratchpads.first { $0.id == id.workspace }?.name ?? ScratchpadDefinition.defaultName(for: id.workspace)
    }

    func scratchpadKey(_ id: Int) -> Keybind? {
        keybinds.first { $0.action == .toggleCustomScratchpad(id) }
    }

    @discardableResult
    func addScratchpad(named name: String? = nil) -> ScratchpadDefinition {
        let id = ScratchpadConfig.nextID(definitions: scratchpads, rules: windowRules, keybinds: keybinds)
        let definition = ScratchpadDefinition(
            id: id, name: name.map(ScratchpadDefinition.savedName) ?? ScratchpadDefinition.defaultName(for: id))
        scratchpads.append(definition)
        return definition
    }

    func renameScratchpad(_ id: Int, to name: String) {
        guard let index = scratchpads.firstIndex(where: { $0.id == id }) else { return }
        let saved = ScratchpadDefinition.savedName(name)
        guard scratchpads[index].name != saved else { return }
        scratchpads[index].name = saved
    }

    func deleteScratchpad(_ id: Int) {
        guard scratchpads.contains(where: { $0.id == id }) else { return }
        isReloading = true
        scratchpads.removeAll { $0.id == id }
        windowRules.removeAll { $0.workspace == id }
        keybinds.removeAll { $0.action == .toggleCustomScratchpad(id) }
        isReloading = false
        save()
        didApplyRuntimeChange.send()
    }

    func scratchpadKeyConflict(_ id: Int, keyCode: UInt16, modifiers: ModifierFlags,
                               system: [SystemShortcut]?) -> KeyConflict? {
        KeyConflict.check(keyCode: keyCode, modifiers: modifiers, editing: scratchpadKey(id),
                          binds: keybinds, system: system, superKey: superKey)
    }

    @discardableResult
    func setScratchpadKey(_ id: Int, keyCode: UInt16, modifiers: ModifierFlags,
                          system: [SystemShortcut]?) -> Bool {
        guard scratchpads.contains(where: { $0.id == id }) else { return false }
        let bind = Keybind(keyCode: keyCode, modifiers: modifiers, action: .toggleCustomScratchpad(id))
        let current = scratchpadKey(id)
        guard scratchpadKeyConflict(id, keyCode: keyCode, modifiers: modifiers, system: system) == nil else {
            return false
        }
        if let current {
            guard current != bind else { return true }
            keybinds = keybinds.replacingBind(current, with: bind)
        } else {
            keybinds.append(bind)
        }
        return true
    }

    func removeScratchpadKey(_ id: Int) {
        guard scratchpadKey(id) != nil else { return }
        keybinds.removeAll { $0.action == .toggleCustomScratchpad(id) }
    }

    @discardableResult
    func setHome(_ home: AppHome?, forBundleID bundleID: String) -> Bool {
        setHomes([bundleID], to: home)
    }

    @discardableResult
    func setHomes(_ bundleIDs: [String], to home: AppHome?) -> Bool {
        let workspace: Int?
        switch home {
        case .workspace(let number)?:
            guard Constants.workspaceRange.contains(number) else { return false }
            workspace = number
        case .scratchpad(let scratchpad)?:
            guard scratchpad.isMain || scratchpads.contains(where: { $0.id == scratchpad.workspace }) else {
                return false
            }
            workspace = scratchpad.workspace
        case nil:
            workspace = nil
        }
        var rules = windowRules
        for bundleID in bundleIDs {
            if let workspace {
                if let index = rules.firstIndex(where: { $0.bundleID == bundleID }) {
                    rules[index].workspace = workspace
                } else {
                    rules.append(WindowRule(bundleID: bundleID, workspace: workspace))
                }
            }
            var seen = false
            rules.removeAll { rule in
                guard rule.bundleID == bundleID else { return false }
                defer { seen = true }
                return workspace == nil || seen
            }
        }
        if rules != windowRules { windowRules = rules }
        return true
    }
}

struct DefaultKeysRestore: Equatable {
    struct Blocked: Equatable {
        let bind: Keybind
        let holder: Keybind
    }
    let added: [Keybind]
    let blocked: [Blocked]

    var changesAnything: Bool { !added.isEmpty }

    var addedList: String {
        let names = added.map { "\($0.actionDescription) (\($0.chordText))" }
        guard names.count > 5 else { return names.joined(separator: ", ") }
        return names.prefix(4).joined(separator: ", ") + " and \(names.count - 4) more"
    }

    var blockedText: String {
        blocked.map {
            "\($0.bind.actionDescription) wasn't added: \($0.bind.chordText) is used by \($0.holder.actionDescription)."
        }.joined(separator: " ")
    }

    var resultText: String {
        let head: String
        switch added.count {
        case 0: head = blocked.isEmpty ? "Every default key is already here." : "No default keys were added."
        case 1: head = "Added 1 default key."
        default: head = "Added \(added.count) default keys."
        }
        return blockedText.isEmpty ? head : head + " " + blockedText
    }
}
