import CoreGraphics

struct NotchContent: Equatable {
    struct App: Equatable {
        let name: String
        let bundleID: String?
    }

    struct Slot: Equatable, Identifiable {
        let id: Int
        let name: String?
        let windowCount: Int
        let isHere: Bool
        let isElsewhere: Bool
        let isHomeHere: Bool

        var isOccupied: Bool { windowCount > 0 }
        var keyLabel: String { id == 10 ? "0" : String(id) }
    }

    let workspace: Int
    let workspaceName: String?
    let windowCount: Int
    let focusedApp: App?
    let isFocusedScreen: Bool
    let slots: [Slot]
    let scratchpadUp: Bool

    var stripSlots: [Slot] {
        slots.filter { $0.isOccupied || $0.isHere || $0.isElsewhere }
    }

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
