import SwiftUI

@main
struct OsXLandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #if !OSXLAND_DEBUG_VARIANT
    private let updates: UpdateController
    #endif
    @AppStorage private var menuBarStyle: MenuBarStyle

    private static func migrateMenuBarStyle() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: UserConfig.menuBarStyleKey) == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let showIcon = defaults.object(forKey: UserConfig.showMenuBarIconKey) as? Bool ?? true
        let showIndicator = showIcon ? UserConfig.shared.showMenuBarIndicator : true
        let style = MenuBarStyle.migrated(showIcon: showIcon, showIndicator: showIndicator)
        defaults.set(style.rawValue, forKey: UserConfig.menuBarStyleKey)
    }

    private static func dropRetiredGlyphStyle() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        UserDefaults.standard.removeObject(forKey: UserConfig.retiredMenuBarGlyphStyleKey)
    }

    private var menuBarInserted: Binding<Bool> {
        Binding(get: { menuBarStyle != .hidden }, set: { inserted in
            if !inserted {
                menuBarStyle = .hidden
            } else if menuBarStyle == .hidden {
                menuBarStyle = .full
            }
        })
    }

    init() {
        LegacyDataMigration.runAtLaunch()
        ScreenRecordingAccess.answerFreshCheckIfAsked()
        SingleInstance.claimOrExit()
        Self.migrateMenuBarStyle()
        Self.dropRetiredGlyphStyle()
        _menuBarStyle = AppStorage(wrappedValue: .full, UserConfig.menuBarStyleKey)
        #if !OSXLAND_DEBUG_VARIANT
        updates = UpdateController.shared
        #endif
    }

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarInserted) {
            #if OSXLAND_DEBUG_VARIANT
            MenuBarView(appDelegate: appDelegate)
            #else
            MenuBarView(appDelegate: appDelegate, updates: updates)
            #endif
        } label: {
            WorkspaceIndicatorLabel()
        }
        .menuBarExtraStyle(.window)

        Window("OsXLand Settings", id: "settings") {
            #if OSXLAND_DEBUG_VARIANT
            SettingsView(showTutorial: { appDelegate.showTutorial() })
            #else
            SettingsView(showTutorial: { appDelegate.showTutorial() })
                .environment(\.updateController, updates)
            #endif
        }
        .defaultSize(width: 760, height: 600)
    }
}
