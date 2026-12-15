import Foundation

enum LegacyDataMigration {
    static let oldName = "HyprOsX"
    static let newName = "OsXLand"
    static let skippedFiles: Set<String> = ["instance.lock"]

    static func runAtLaunch() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let moved = copyFolder(from: support.appendingPathComponent(oldName, isDirectory: true),
                               to: support.appendingPathComponent(newName, isDirectory: true))
        if moved {
            NSLog("OsXLand: settings copied from \(oldName) in Application Support")
        }
        if let bundleID = Bundle.main.bundleIdentifier,
           copyDefaults(from: bundleID.replacingOccurrences(of: newName, with: oldName), to: bundleID) {
            NSLog("OsXLand: defaults copied from the \(oldName) app")
        }
    }

    @discardableResult
    static func copyFolder(from old: URL, to new: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: old.path, isDirectory: &isDirectory), isDirectory.boolValue,
              !fileManager.fileExists(atPath: new.path) else { return false }
        do {
            try fileManager.createDirectory(at: new, withIntermediateDirectories: true)
            for name in try fileManager.contentsOfDirectory(atPath: old.path) where !skippedFiles.contains(name) {
                try fileManager.copyItem(at: old.appendingPathComponent(name), to: new.appendingPathComponent(name))
            }
            return true
        } catch {
            NSLog("OsXLand: copying settings from \(old.path) failed: \(error)")
            return false
        }
    }

    @discardableResult
    static func copyDefaults(from oldDomain: String, to newDomain: String,
                             defaults: UserDefaults = .standard) -> Bool {
        guard oldDomain != newDomain,
              defaults.persistentDomain(forName: newDomain)?.isEmpty ?? true,
              let old = defaults.persistentDomain(forName: oldDomain), !old.isEmpty else { return false }
        defaults.setPersistentDomain(old, forName: newDomain)
        return true
    }
}
