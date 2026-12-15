import AppKit

final class SuperMissResponder {
    let notice = SecureInputNoticeController()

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

        if tapEnabled == false {
            hotkeys.reenableTapAfterMiss()
        }
        if remap != .present || !keyboardsWithout.isEmpty {
            KeyRemapper.reassertSuperKey(superKey, enabled: enabled)
        }

        if secure.enabled, hotkeys.claimSecureInputNotice() {
            hyprLog(.notice, .hotkey, "secure input notice: \(secure.holderDescription) "
                    + "pid=\(secure.pid.map(String.init) ?? "?") holds secure input")
            notice.show(holder: secure.holderDescription)
        }
    }
}
