// What one screen's notch shows, built from the status snapshot OsXLand
// already makes for status bars. Pure, so tests can feed it any snapshot.

import CoreGraphics

struct NotchContent: Equatable {
    struct App: Equatable {
        let name: String
        let bundleID: String?
    }

    /// One workspace in the strip and the switcher.
    struct Slot: Equatable, Identifiable {
        let id: Int
        let name: String?
        let windowCount: Int
        /// shown on this screen right now
        let isHere: Bool
        /// shown on another screen right now
        let isElsewhere: Bool
        /// its home is this screen
        let isHomeHere: Bool

        var isOccupied: Bool { windowCount > 0 }
        /// The label on its button: the keybind digit, 10 as "0" like the key.
        var keyLabel: String { id == 10 ? "0" : String(id) }
    }

    /// the workspace shown on this screen
    let workspace: Int
    let workspaceName: String?
    let windowCount: Int
    /// the focused window's app, when the focused window is on this screen
    let focusedApp: App?
    /// this screen holds focus
    let isFocusedScreen: Bool
    /// every workspace 1–10, in order
    let slots: [Slot]
    /// the main scratchpad or a custom one is up
    let scratchpadUp: Bool

    /// The slots the compact strip shows: occupied or on a screen, plus this
    /// screen's own workspace even when empty.
    var stripSlots: [Slot] {
        slots.filter { $0.isOccupied || $0.isHere || $0.isElsewhere }
    }

    /// The content for the screen at `screenIndex` in the snapshot's
    /// monitors (enabled screens, left to right). nil when there is no such
    /// screen.
    static func build(from snapshot: StatusSnapshot, screenIndex: Int) -> NotchContent? {
        guard snapshot.monitors.indices.contains(screenIndex) else { return nil }
        let monitor = snapshot.monitors[screenIndex]
        let here = monitor.visibleWorkspace
        let elsewhere = Set(snapshot.monitors.enumerated()
            .filter { $0.offset != screenIndex }.map(\.element.visibleWorkspace))
        let byID = Dictionary(snapshot.workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let slots = Constants.workspaceRange.map { id -> Slot in
            let workspace = byID[id]
            return Slot(id: id, name: workspace?.name,
                        windowCount: workspace?.windows.count ?? 0,
                        isHere: id == here,
                        isElsewhere: id != here && elsewhere.contains(id),
                        isHomeHere: workspace?.monitor == monitor.name)
        }
        let current = byID[here]
        let focused = current?.windows.first { $0.focused == true }
        let customUp = snapshot.scratchpads?.contains { $0.visible } ?? false

        return NotchContent(
            workspace: here,
            workspaceName: current?.name,
            windowCount: current?.windows.count ?? 0,
            focusedApp: focused.map { App(name: $0.app, bundleID: $0.bundleID) },
            isFocusedScreen: monitor.focused,
            slots: slots,
            scratchpadUp: snapshot.scratchpadVisible || customUp)
    }
}
