import XCTest
@testable import OsXLand

final class LegacyDataMigrationTests: XCTestCase {
    private var root: URL!
    private var old: URL { root.appendingPathComponent("HyprOsX") }
    private var new: URL { root.appendingPathComponent("OsXLand") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{\"a\":1}".utf8).write(to: old.appendingPathComponent("config.json"))
        try Data("lock".utf8).write(to: old.appendingPathComponent("instance.lock"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testTheOldFolderIsCopiedWithoutTheLock() throws {
        XCTAssertTrue(LegacyDataMigration.copyFolder(from: old, to: new))
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("config.json")), "{\"a\":1}")
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.appendingPathComponent("instance.lock").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("config.json").path),
                      "the old folder stays as a backup")
    }

    func testSettingsMadeUnderTheNewNameAreNeverOverwritten() throws {
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: new.appendingPathComponent("config.json"))
        XCTAssertFalse(LegacyDataMigration.copyFolder(from: old, to: new))
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("config.json")), "new")
    }

    func testNothingHappensWithoutAnOldFolder() throws {
        try FileManager.default.removeItem(at: old)
        XCTAssertFalse(LegacyDataMigration.copyFolder(from: old, to: new))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path))
    }

    func testDefaultsAreCopiedOnceAndOnlyIntoAnEmptyDomain() {
        let suite = "LegacyDataMigrationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let oldDomain = "\(suite).old", newDomain = "\(suite).new"
        defaults.setPersistentDomain(["setupDone": true], forName: oldDomain)
        defer {
            defaults.removePersistentDomain(forName: oldDomain)
            defaults.removePersistentDomain(forName: newDomain)
            defaults.removePersistentDomain(forName: suite)
        }
        XCTAssertTrue(LegacyDataMigration.copyDefaults(from: oldDomain, to: newDomain, defaults: defaults))
        XCTAssertEqual(defaults.persistentDomain(forName: newDomain)?["setupDone"] as? Bool, true)

        defaults.setPersistentDomain(["setupDone": false], forName: newDomain)
        XCTAssertFalse(LegacyDataMigration.copyDefaults(from: oldDomain, to: newDomain, defaults: defaults))
        XCTAssertEqual(defaults.persistentDomain(forName: newDomain)?["setupDone"] as? Bool, false)
    }
}
