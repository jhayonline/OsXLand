import Cocoa

struct RelaunchHandoff: Codable, Equatable {
    static let currentSchemaVersion = 1
    static let maxAge: TimeInterval = 10 * 60

    struct WindowKey: Codable, Hashable {
        let id: CGWindowID
        let pid: pid_t
    }

    struct Floater: Codable, Equatable {
        let window: WindowKey
        let workspace: Int
        let frame: CGRect?
    }

    var schemaVersion = RelaunchHandoff.currentSchemaVersion
    let savedAt: Date
    let displayKey: String
    let visibleWorkspaces: [Int]
    let focused: WindowKey?
    let workspaces: [WorkspaceLayout]
    let floaters: [Floater]
    let scratchpad: [WindowKey]
    var customScratchpads: [CustomScratchpad]? = nil

    struct CustomScratchpad: Codable, Equatable {
        let id: Int
        let windows: [WindowKey]
    }

    static func customScratchpads(_ members: Set<CGWindowID>,
                                  scratchpadOf: (CGWindowID) -> ScratchpadID?,
                                  key: (CGWindowID) -> WindowKey?) -> [CustomScratchpad]? {
        var byID: [Int: [WindowKey]] = [:]
        for id in members.sorted() {
            guard let scratchpad = scratchpadOf(id), scratchpad.ownsWholeApps, let key = key(id) else { continue }
            byID[scratchpad.workspace, default: []].append(key)
        }
        guard !byID.isEmpty else { return nil }
        return byID.keys.sorted().map { CustomScratchpad(id: $0, windows: byID[$0] ?? []) }
    }

    static func ref(id: CGWindowID, pid: pid_t) -> SavedWindowRef {
        SavedWindowRef(bundleID: "pid:\(pid)", title: "wid:\(id)")
    }

    static func windowID(_ ref: SavedWindowRef) -> CGWindowID? {
        guard ref.title.hasPrefix("wid:") else { return nil }
        return CGWindowID(ref.title.dropFirst(4))
    }

    func isUsable(now: Date, displayKey: String, maxAge: TimeInterval? = RelaunchHandoff.maxAge) -> Bool {
        let age = now.timeIntervalSince(savedAt)
        return schemaVersion == Self.currentSchemaVersion
            && age >= 0 && age <= (maxAge ?? .infinity)
            && displayKey == self.displayKey
    }

    var layoutSnapshot: LayoutSnapshot {
        LayoutSnapshot(schemaVersion: LayoutSnapshot.currentSchemaVersion,
                       displayKey: displayKey, timestamp: savedAt,
                       isManual: false, workspaces: workspaces)
    }
}

struct RelaunchHandoffStore {
    static let shared = RelaunchHandoffStore(
        fileURL: ConfigStore.configDir.appendingPathComponent("relaunch-handoff.json"))

    let fileURL: URL

    func write(_ handoff: RelaunchHandoff) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoder.encode(handoff).write(to: fileURL, options: .atomic)
    }

    func discard() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    static let tutorialDesk = RelaunchHandoffStore(
        fileURL: ConfigStore.configDir.appendingPathComponent("tutorial-desk.json"))

    func take(now: Date = Date(), displayKey: String,
              maxAge: TimeInterval? = RelaunchHandoff.maxAge) -> RelaunchHandoff? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        try? FileManager.default.removeItem(at: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let handoff = try? decoder.decode(RelaunchHandoff.self, from: data) else {
            hyprLog(.notice, .lifecycle, "relaunch handoff: unreadable, ignored")
            return nil
        }
        guard handoff.isUsable(now: now, displayKey: displayKey, maxAge: maxAge) else {
            hyprLog(.notice, .lifecycle, "relaunch handoff: ignored, saved \(Int(now.timeIntervalSince(handoff.savedAt)))s ago"
                    + " for '\(handoff.displayKey)', now '\(displayKey)'")
            return nil
        }
        return handoff
    }
}
