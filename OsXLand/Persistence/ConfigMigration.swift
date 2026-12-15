import Foundation

enum ConfigMigration {
    static let currentVersion: Int = 2

    static func schemaVersion(of saved: SavedConfig) -> Int {
        saved.version ?? 1
    }

    static func resolveFocusBracketColor(saved: SavedConfig) -> String? {
        guard saved.focusBracketStyle == nil else { return saved.focusBracketColorHex }
        return saved.focusBracketColorHex ?? saved.focusBorderColorHex
    }

    static func resolveMonitorConfig(
        local: SavedMonitorConfig?,
        embedded saved: SavedConfig?
    ) -> (maxSplits: [String: Int], disabled: Set<String>, needsLocalWrite: Bool) {
        if let local {
            return (local.maxSplitsPerMonitor ?? [:],
                    Set(local.disabledMonitors ?? []),
                    false)
        }
        let maxSplits = saved?.maxSplitsPerMonitor ?? [:]
        let disabled = Set(saved?.disabledMonitors ?? [])
        let needsWrite = !maxSplits.isEmpty || !disabled.isEmpty
        return (maxSplits, disabled, needsWrite)
    }
}
