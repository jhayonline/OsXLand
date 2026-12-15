import AppKit

final class NotchAirDrop: NSObject, NSSharingServiceDelegate {
    static let shared = NotchAirDrop()

    private var service: NSSharingService?
    private var returnTo: NSRunningApplication?

    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }

    @discardableResult
    func send(_ urls: [URL]) -> Bool {
        mainThreadOnly()
        guard !urls.isEmpty else { return false }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            hyprLog(.notice, .notch, "AirDrop unavailable for \(urls.count) file(s) — is Wi-Fi or Bluetooth off?")
            NSSound.beep()
            return false
        }
        let front = NSWorkspace.shared.frontmostApplication
        returnTo = front?.processIdentifier == getpid() ? nil : front
        service.delegate = self
        self.service = service
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
        hyprLog(.notice, .notch, "AirDrop opened for \(urls.count) file(s)")
        return true
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        hyprLog(.notice, .notch, "AirDrop sent \(items.count) file(s)")
        finish()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        hyprLog(.notice, .notch, "AirDrop ended without sending: \(error.localizedDescription)")
        finish()
    }

    private func finish() {
        service = nil
        if let app = returnTo, !app.isTerminated {
            app.activate(options: [])
        }
        returnTo = nil
    }
}
