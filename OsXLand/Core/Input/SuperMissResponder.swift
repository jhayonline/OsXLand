// What OsXLand does when a physical Caps Lock press never became SUPER:
// one rate-limited log line that names the likely cause, a fix for the two
// causes OsXLand owns (its tap turned off, its remap gone), and a notice
// when the cause is secure input, which only the app holding it can end.

import AppKit

final class SuperMissResponder {
    let notice = SecureInputNoticeController()

    /// Main thread.
    func handle(_ miss: SuperMissWatch.Miss, hotkeys: HotkeyManager, superKey: SuperKey, enabled: Bool,
                osXLandButtonDown: Bool, menuTracking: Bool) {
        mainThreadOnly()
        let secure = SecureInputState.read()
        let tapEnabled = hotkeys.isTapEnabled
        let remap = SuperRemapState.read(KeyRemapper.readUserKeyMapping())
        let keyboardsWithout = SuperRemapState.keyboardsWithout(KeyRemapper.readKeyboardMappings())

        if miss.log {
            let now = ProcessInfo.processInfo.systemUptime
            let click = HyprWindow.lastSyntheticClick
            let front = NSWorkspace.shared.frontmostApplication
            let report = SuperMissReport(
                miss: miss,
                secureInput: secure,
                tapEnabled: tapEnabled,
                lastKeyEventAgo: hotkeys.secondsSinceLastKeyEvent,
                hidButtonDown: CGEventSource.buttonState(.hidSystemState, button: .left),
                sessionButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .left),
                osXLandButtonDown: osXLandButtonDown,
                menuTracking: menuTracking,
                lastSyntheticClickAgo: click.map { now - $0.at },
                lastSyntheticClickTarget: click.map { "wid=\($0.windowID) pid=\($0.pid)" },
                remap: remap,
                keyboardsWithoutRemap: keyboardsWithout,
                otherKeyTaps: KeyTapInfo.readOthers(),
                frontmost: front.map { "\($0.localizedName ?? "?")(\($0.processIdentifier))" })
            hyprLog(.notice, .hotkey, report.line)
        }

        // the two causes that are OsXLand's own
        if tapEnabled == false {
            hotkeys.reenableTapAfterMiss()
        }
        if remap != .present || !keyboardsWithout.isEmpty {
            KeyRemapper.reassertSuperKey(superKey, enabled: enabled)
        }

        // macOS gives no tap any key while secure input is on. say so once
        // per run of misses; it ends when the holder turns it off
        if secure.enabled, hotkeys.claimSecureInputNotice() {
            hyprLog(.notice, .hotkey, "secure input notice: \(secure.holderDescription) "
                    + "pid=\(secure.pid.map(String.init) ?? "?") holds secure input")
            notice.show(holder: secure.holderDescription)
        }
    }
}
