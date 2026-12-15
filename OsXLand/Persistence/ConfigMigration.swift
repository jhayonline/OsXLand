import Carbon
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

    static func migrateToggleFloating(saved: [Keybind]) -> [Keybind] {
        let old = Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: [.superKey, .shift],
                          action: .toggleFloating)
        let replacement = Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: .superKey,
                                  action: .toggleFloating)
        guard saved.filter({ $0.action == .toggleFloating }) == [old],
              saved.filter({ $0.id == old.id }).count == 1,
              !saved.contains(where: { $0.id == replacement.id }),
              let index = saved.firstIndex(of: old) else { return saved }
        var migrated = saved
        migrated[index] = replacement
        return migrated
    }

    static func migrateFocusFloating(saved: [Keybind]) -> [Keybind] {
        let old = Keybind(keyCode: UInt16(kVK_ANSI_F), modifiers: .superKey,
                          action: .focusFloating)
        let replacement = Keybind(keyCode: UInt16(kVK_ANSI_T), modifiers: [.superKey, .shift],
                                  action: .focusFloating)
        guard saved.filter({ $0.action == .focusFloating }) == [old],
              saved.filter({ $0.id == old.id }).count == 1,
              !saved.contains(where: { $0.id == replacement.id }),
              !saved.contains(where: { $0.action == .moveToNextEmptyWorkspace }),
              !saved.contains(where: { $0.action == .toggleMaximize }),
              let index = saved.firstIndex(of: old) else { return saved }
        var migrated = saved
        migrated[index] = replacement
        return migrated
    }

    static func migrateSuperFToMaximize(saved: [Keybind], fromVersion version: Int) -> [Keybind] {
        guard version < 2 else { return saved }
        let old = Keybind(keyCode: UInt16(kVK_ANSI_F), modifiers: .superKey,
                          action: .moveToNextEmptyWorkspace)
        guard saved.filter({ $0.id == old.id }).count == 1,
              !saved.contains(where: { $0.action == .toggleMaximize }),
              let index = saved.firstIndex(of: old) else { return saved }
        var migrated = saved
        migrated[index] = Keybind(keyCode: old.keyCode, modifiers: old.modifiers,
                                  action: .toggleMaximize)
        return migrated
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
