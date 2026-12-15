import SwiftUI

enum WhatsNewTint {
    case cyan
    case magenta
}

struct WhatsNewFeature {
    let icon: String
    let title: String
    let description: String
    var tint: WhatsNewTint = .cyan
    var credit: String? = nil
    var action: WhatsNewAction? = nil
}

struct WhatsNewAction {
    let title: String
    let doneTitle: String
    let isDone: () -> Bool
    let perform: () -> Void
    var doneDetail: (() -> AnyView)? = nil
}

enum WhatsNewFeatures {
    static let current: [WhatsNewFeature] = [
        WhatsNewFeature(
            icon: "display.2",
            title: "Focus Returns Across Monitors",
            description: "Switch to the workspace on your other monitor and back, and focus returns to the window you left instead of the first tile."
        ),
        WhatsNewFeature(
            icon: "tray.2",
            title: "Custom Scratchpads",
            description: "Give an app its own scratchpad and key. The key opens the app and shows or hides its windows. Key recorders now say what holds a taken key.",
            tint: .magenta,
            action: setUpScratchpad()
        ),
        WhatsNewFeature(
            icon: "hand.draw",
            title: "Trackpad Swipe",
            description: "Swipe three fingers sideways on the trackpad. A quick flick switches workspaces, and a slower swipe opens the overview to pick one. Settings → Mouse turns it off, flips the direction, and flags macOS gestures that clash.",
            credit: "gtkatakura"
        ),
        WhatsNewFeature(
            icon: "rectangle.2.swap",
            title: "Better Switching",
            description: "Coming back to a workspace focuses the window you left there. At a screen's edge, SUPER+Shift+arrow swaps with the nearest window on the next monitor.",
            credit: "nasrullo-m and gtkatakura"
        ),
        WhatsNewFeature(
            icon: "arrow.clockwise",
            title: "Focus Next and Previous",
            description: "SUPER+] and SUPER+[ move focus clockwise or back through the tiles on a workspace. A default key you delete now stays deleted, and Restore Default Keys in Settings → Keys brings it back."
        ),
        WhatsNewFeature(
            icon: "menubar.rectangle",
            title: "Menu Bar Numbers",
            description: "The Full style shows plain numbers, and an S in a square marks the scratchpad. Floating windows have no marks. Window rules moved to SUPER+I.",
            credit: "nasrullo-m"
        ),
        WhatsNewFeature(
            icon: "wrench.and.screwdriver",
            title: "Fixes",
            description: "The color swatches open the color picker again, broken since 0.28.0. The SUPER corner brackets leave the old window at once. A launching app no longer freezes OsXLand. Open and Save panels float where the app puts them, so the tiles stay put. Dialogs, alerts, palettes and About This Mac float in front of the tiles too.",
            credit: "Amin-El-Sayed"
        ),
    ]
}

extension WhatsNewFeatures {
    static func keepFloatersInFront(config: UserConfig = .shared,
                                    access: ScreenRecordingAccess = .shared) -> WhatsNewAction {
        WhatsNewAction(
            title: "Turn On",
            doneTitle: "On",
            isDone: { config.keepFloatingWindowsInFront },
            perform: {
                hyprLog(.notice, .lifecycle, "what's new: keep floating windows in front turned on")
                config.keepFloatingWindowsInFront = true
            },
            doneDetail: { AnyView(WhatsNewScreenRecordingStatus(access: access)) })
    }
}

extension WhatsNewFeatures {
    static func setUpScratchpad(config: UserConfig = .shared,
                                open: @escaping () -> Void = {
                                    SettingsWindow.show(.workspaces, at: .scratchpads)
                                }) -> WhatsNewAction {
        WhatsNewAction(
            title: "Set One Up",
            doneTitle: "Set Up",
            isDone: { !config.scratchpads.isEmpty },
            perform: {
                hyprLog(.notice, .lifecycle, "what's new: opened settings at scratchpads")
                open()
            })
    }
}

extension WhatsNewFeatures {
    static func getBetaUpdates(channel: UpdateChannel = .shared) -> WhatsNewAction {
        WhatsNewAction(
            title: "Turn On",
            doneTitle: "On",
            isDone: { channel.getsBetaUpdates },
            perform: {
                hyprLog(.notice, .lifecycle, "what's new: beta updates turned on")
                channel.getsBetaUpdates = true
            },
            doneDetail: {
                AnyView(Text("Turn them off in Settings → General → Updates.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.hyprTextPrimary.opacity(0.5)))
            })
    }
}

enum WelcomeContent {
    static let productURL = URL(string: "https://github.com/jhayonline/OsXLand")!

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}
