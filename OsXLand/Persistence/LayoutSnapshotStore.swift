import Cocoa

struct SavedWindowRef: Codable, Hashable {
    let bundleID: String
    let title: String
}

extension SavedWindowRef {
    static func normalizedTitle(_ title: String) -> String {
        guard let range = title.range(of: #"\s—\s\d+×\d+$"#, options: .regularExpression) else { return title }
        return String(title[..<range.lowerBound])
    }
}

indirect enum LayoutNode: Equatable {
    case leaf(SavedWindowRef)
    case split(override: SplitDirection?, ratio: CGFloat, userSet: Bool,
               left: LayoutNode, right: LayoutNode)

    var leaves: [SavedWindowRef] {
        switch self {
        case .leaf(let ref):
            return [ref]
        case .split(_, _, _, let left, let right):
            return left.leaves + right.leaves
        }
    }
}

extension LayoutNode: Codable {
    private enum CaseKey: String, CodingKey { case leaf, split }
    private enum SplitKey: String, CodingKey { case override, ratio, userSet, left, right }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CaseKey.self)
        if let ref = try c.decodeIfPresent(SavedWindowRef.self, forKey: .leaf) {
            self = .leaf(ref)
            return
        }
        let s = try c.nestedContainer(keyedBy: SplitKey.self, forKey: .split)
        let override = try s.decodeIfPresent(SplitDirection.self, forKey: .override)
        let ratio = try s.decode(CGFloat.self, forKey: .ratio)
        let userSet = try s.decode(Bool.self, forKey: .userSet)
        let left = try s.decode(LayoutNode.self, forKey: .left)
        let right = try s.decode(LayoutNode.self, forKey: .right)
        self = .split(override: override, ratio: ratio, userSet: userSet, left: left, right: right)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CaseKey.self)
        switch self {
        case .leaf(let ref):
            try c.encode(ref, forKey: .leaf)
        case .split(let override, let ratio, let userSet, let left, let right):
            var s = c.nestedContainer(keyedBy: SplitKey.self, forKey: .split)
            try s.encodeIfPresent(override, forKey: .override)
            try s.encode(ratio, forKey: .ratio)
            try s.encode(userSet, forKey: .userSet)
            try s.encode(left, forKey: .left)
            try s.encode(right, forKey: .right)
        }
    }
}

struct WorkspaceLayout: Codable, Equatable {
    let workspace: Int
    let root: LayoutNode?
    var unplaced: [SavedWindowRef] = []

    var refs: [SavedWindowRef] { (root?.leaves ?? []) + unplaced }

    init(workspace: Int, root: LayoutNode?, unplaced: [SavedWindowRef] = []) {
        self.workspace = workspace
        self.root = root
        self.unplaced = unplaced
    }

    private enum CodingKeys: String, CodingKey { case workspace, root, unplaced }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.decode(Int.self, forKey: .workspace)
        root = try c.decodeIfPresent(LayoutNode.self, forKey: .root)
        unplaced = try c.decodeIfPresent([SavedWindowRef].self, forKey: .unplaced) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workspace, forKey: .workspace)
        try c.encodeIfPresent(root, forKey: .root)
        if !unplaced.isEmpty { try c.encode(unplaced, forKey: .unplaced) }
    }
}

struct LayoutSnapshot: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let displayKey: String
    let timestamp: Date
    let isManual: Bool
    let workspaces: [WorkspaceLayout]
}

final class LayoutSnapshotStore {
    static let shared = LayoutSnapshotStore(fileURL: defaultFileURL)

    static let maxSnapshots = 10

    static var defaultFileURL: URL {
        ConfigStore.configDir.appendingPathComponent("layout-snapshots.json")
    }

    let fileURL: URL

    private(set) var snapshots: [String: LayoutSnapshot] = [:]

    private var unreadable: [String: Any] = [:]

    init(fileURL: URL) {
        self.fileURL = fileURL
        load()
    }

    static func displayKey(screens: [NSScreen]) -> String {
        screens
            .map { "\($0.localizedName):\(Int($0.frame.width))x\(Int($0.frame.height))" }
            .sorted()
            .joined(separator: "|")
    }

    static func hasUnnamedDisplay(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return key.split(separator: "|", omittingEmptySubsequences: false).contains { segment in
            let name = segment.lastIndex(of: ":").map { segment[..<$0] } ?? segment
            return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    @discardableResult
    func save(displayKey: String, workspaces: [WorkspaceLayout], manual: Bool) throws -> Bool {
        if Self.hasUnnamedDisplay(displayKey) {
            hyprLog(.notice, .lifecycle,
                    "layout \(manual ? "save" : "auto-save") skipped — a display has no name in '\(displayKey)'")
            return false
        }
        if !manual, let existing = snapshots[displayKey], existing.isManual {
            hyprLog(.debug, .lifecycle, "layout auto-save skipped — manual snapshot exists for '\(displayKey)'")
            return false
        }
        if !manual, unreadable[displayKey] != nil {
            hyprLog(.debug, .lifecycle, "layout auto-save skipped — unreadable snapshot kept for '\(displayKey)'")
            return false
        }
        let previous = (snapshots, unreadable)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        snapshots[displayKey] = LayoutSnapshot(
            schemaVersion: LayoutSnapshot.currentSchemaVersion,
            displayKey: displayKey,
            timestamp: now,
            isManual: manual,
            workspaces: workspaces
        )
        unreadable[displayKey] = nil
        pruneOldest()
        guard snapshots[displayKey] != nil else {
            (snapshots, unreadable) = previous
            hyprLog(.debug, .lifecycle, "layout auto-save skipped — no room beside manual snapshots for '\(displayKey)'")
            return false
        }
        do {
            try persist()
        } catch {
            (snapshots, unreadable) = previous
            hyprLog(.warning, .lifecycle, "layout snapshot not written for '\(displayKey)': \(error)")
            throw error
        }
        let windows = workspaces.reduce(0) { $0 + $1.refs.count }
        hyprLog(.notice, .lifecycle,
                "layout \(manual ? "saved" : "auto-saved"): \(workspaces.count) workspaces, \(windows) windows for '\(displayKey)'")
        return true
    }

    func snapshot(for displayKey: String) -> LayoutSnapshot? {
        snapshots[displayKey]
    }

    private func pruneOldest() {
        while snapshots.count > Self.maxSnapshots {
            let automatic = snapshots.filter { !$0.value.isManual }
            let pool = automatic.isEmpty ? snapshots : automatic
            guard let oldest = pool.min(by: {
                ($0.value.timestamp, $0.key) < ($1.value.timestamp, $1.key)
            }) else { break }
            snapshots.removeValue(forKey: oldest.key)
            hyprLog(.debug, .lifecycle, "pruned layout snapshot '\(oldest.key)' (manual=\(oldest.value.isManual))")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            moveAside()
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for (key, value) in raw {
            if let entry = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
               let snap = try? decoder.decode(LayoutSnapshot.self, from: entry),
               snap.schemaVersion == LayoutSnapshot.currentSchemaVersion {
                snapshots[key] = snap
            } else {
                unreadable[key] = value
            }
        }
        let unnamed = Set(snapshots.keys).union(unreadable.keys).filter(Self.hasUnnamedDisplay).sorted()
        if !unnamed.isEmpty {
            for key in unnamed {
                snapshots[key] = nil
                unreadable[key] = nil
            }
            hyprLog(.notice, .lifecycle, "layout snapshots: dropped \(unnamed.count) saved under a display with no name: "
                    + unnamed.map { "'\($0)'" }.joined(separator: ", "))
            do {
                try persist()
            } catch {
                hyprLog(.warning, .lifecycle, "layout snapshots: cleanup not written: \(error)")
            }
        }
        hyprLog(.debug, .lifecycle,
                "layout snapshots loaded: \(snapshots.count) configs"
                + (unreadable.isEmpty ? "" : " (\(unreadable.count) kept unread: schema mismatch)"))
    }

    private func moveAside() {
        let aside = URL(fileURLWithPath: fileURL.path + ".unreadable")
        try? FileManager.default.removeItem(at: aside)
        do {
            try FileManager.default.moveItem(at: fileURL, to: aside)
            hyprLog(.warning, .lifecycle, "layout snapshots unreadable, moved to \(aside.lastPathComponent)")
        } catch {
            hyprLog(.warning, .lifecycle, "layout snapshots unreadable and not moved aside: \(error)")
        }
    }

    private func persist() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var raw = try JSONSerialization.jsonObject(with: encoder.encode(snapshots)) as? [String: Any] ?? [:]
        for (key, value) in unreadable where raw[key] == nil { raw[key] = value }
        let data = try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: fileURL, options: .atomic)
    }
}
