import SwiftUI

@main
struct OsXLandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        LegacyDataMigration.runAtLaunch()
        ScreenRecordingAccess.answerFreshCheckIfAsked()
        SingleInstance.claimOrExit()
        #if !OSXLAND_DEBUG_VARIANT
        _ = UpdateController.shared
        #endif
    }

    var body: some Scene {
        Settings { EmptyView() }
    }
}
