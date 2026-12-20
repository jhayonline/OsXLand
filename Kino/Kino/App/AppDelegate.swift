import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controllers: [PlayerWindowController] = []

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        kino_quiet()
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = makeMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if controllers.isEmpty, NSClassFromString("XCTestCase") == nil { newWindow(nil) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        let target = current ?? makeWindow()
        target.open(PlayQueue.sorted(files))
        target.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if controllers.isEmpty { newWindow(nil) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { controllers.forEach { $0.player.save() } }

    private var current: PlayerWindowController? {
        controllers.first { $0.window === NSApp.mainWindow || $0.window === NSApp.keyWindow } ?? controllers.last
    }

    private func makeWindow() -> PlayerWindowController {
        let controller = PlayerWindowController()
        controller.onClose = { [weak self] closed in self?.controllers.removeAll { $0 === closed } }
        controllers.append(controller)
        return controller
    }

    @objc func newWindow(_ sender: Any?) {
        makeWindow().window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func openFiles(_ sender: Any?) {
        if controllers.isEmpty { newWindow(nil) }
        current?.openFiles()
    }

    @objc func openInNewWindow(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        let controller = makeWindow()
        controller.window?.makeKeyAndOrderFront(nil)
        controller.open(PlayQueue.sorted(panel.urls))
    }

    @objc func revealFile(_ sender: Any?) {
        if let url = current?.player.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        add(to: bar, "Kino", [
            item("About Kino", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide Kino", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Kino", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add(to: bar, "File", [
            item("New Window", #selector(newWindow(_:)), "n"),
            item("Open…", #selector(openFiles(_:)), "o"),
            item("Open in New Window…", #selector(openInNewWindow(_:)), "o", [.command, .shift]),
            .separator(),
            item("Show in Finder", #selector(revealFile(_:)), "r"),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        let window = add(to: bar, "Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        NSApp.windowsMenu = window
        return bar
    }

    @discardableResult
    private func add(to bar: NSMenu, _ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.items = items
        let holder = NSMenuItem()
        holder.submenu = menu
        bar.addItem(holder)
        return menu
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
