import Cocoa

class AppLauncherManager {
    func launchOrFocus(bundleID: String) {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            if app.isHidden {
                app.unhide()
            }

            let windows = Self.axWindows(of: app.processIdentifier).filter(Self.isWindow)
            for window in windows where Self.isMinimized(window) {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, false as CFTypeRef)
            }

            if windows.isEmpty {
                open(bundleID: bundleID)
            } else {
                app.activate(options: [.activateAllWindows])
            }
            return
        }

        open(bundleID: bundleID)
    }

    func revive(bundleID: String, state: ScratchpadAppState) {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        switch state {
        case .onScreen:
            return
        case .notRunning, .windowless:
            open(bundleID: bundleID)
        case .appHidden:
            app?.unhide()
        case .minimized:
            guard let app else { return }
            if let window = Self.axWindows(of: app.processIdentifier).first(where: Self.isMinimized) {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, false as CFTypeRef)
            }
        }
        hyprLog(.notice, .lifecycle, "scratchpad key: revive \(bundleID) (\(state))")
    }

    static func minimizedWindowCount(pid: pid_t) -> Int {
        axWindows(of: pid).filter(isMinimized).count
    }

    private func open(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            hyprLog(.debug, .lifecycle, "app not found: \(bundleID)")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error = error {
                hyprLog(.debug, .lifecycle, "failed to launch \(bundleID): \(error)")
            }
        }
    }

    private static func axWindows(of pid: pid_t) -> [AXUIElement] {
        let appRef = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return [] }
        return windows
    }

    private static func isWindow(_ element: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success
            && (role as? String) == kAXWindowRole
    }

    private static func isMinimized(_ window: AXUIElement) -> Bool {
        var minimized: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success
            && (minimized as? Bool) == true
    }
}
