import XCTest
@testable import OsXLand

final class RuntimeVariantTests: XCTestCase {
    private var savedArguments: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        savedArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = savedArguments
        arguments.removeValue(forKey: "iCloudSyncEnabled")
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    override func tearDown() {
        UserDefaults.standard.setVolatileDomain(savedArguments, forName: UserDefaults.argumentDomain)
        super.tearDown()
    }

    func testReleaseDefaultsDoNotInheritAnotherDomain() throws {
        let suite = "RuntimeVariantTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(RuntimeVariant.inheritedBool(
            forKey: "iCloudSyncEnabled", standard: defaults,
            releaseDomain: ["iCloudSyncEnabled": true], debugApp: false))
    }

    func testDefaultPolicyMatchesCompiledVariant() throws {
        let suite = "RuntimeVariantTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(RuntimeVariant.inheritedBool(
            forKey: "iCloudSyncEnabled", standard: defaults,
            releaseDomain: ["iCloudSyncEnabled": true]), RuntimeVariant.isDebugApp)
    }

    func testDebugDefaultsPreferLocalThenReadReleaseFallback() throws {
        let suite = "RuntimeVariantTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(RuntimeVariant.inheritedBool(
            forKey: "iCloudSyncEnabled", standard: defaults,
            releaseDomain: ["iCloudSyncEnabled": true], debugApp: true))
        defaults.set(false, forKey: "iCloudSyncEnabled")
        XCTAssertFalse(RuntimeVariant.inheritedBool(
            forKey: "iCloudSyncEnabled", standard: defaults,
            releaseDomain: ["iCloudSyncEnabled": true], debugApp: true))
    }

    func testClosingTheLastWindowDoesNotQuit() {
        XCTAssertFalse(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    func testAppBundleStartsOutOfTheDock() throws {
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OsXLand/Info.plist")
        let info = try XCTUnwrap(NSDictionary(contentsOf: plist))
        XCTAssertEqual(info["LSUIElement"] as? Bool, true)
    }

    func testOnlyANixInstallLeavesUpdatesToNix() {
        let nix = ["/nix/store/abc123-osxland-0.24.2/Applications/OsXLand.app",
                   "/Applications/Nix Apps/OsXLand.app",
                   "/Users/me/Applications/Home Manager Apps/OsXLand.app"]
        for path in nix { XCTAssertTrue(RuntimeVariant.isNixInstall(bundlePath: path), path) }

        let other = ["/Applications/OsXLand.app",
                     "/Users/me/Applications/OsXLand.app",
                     "/Users/me/Nix Apps Backup/OsXLand.app",
                     "/Volumes/OsXLand/OsXLand.app"]
        for path in other { XCTAssertFalse(RuntimeVariant.isNixInstall(bundlePath: path), path) }
    }

    func testTheDefaultsKeyLeavesUpdatesToAnExternalManager() throws {
        let suite = "RuntimeVariantTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = RuntimeVariant.updatesManagedExternallyKey
        XCTAssertEqual(key, "OsXLandUpdatesManagedExternally")

        XCTAssertFalse(RuntimeVariant.updatesManagedExternally(nixInstall: false, defaults: defaults))
        XCTAssertTrue(RuntimeVariant.updatesManagedExternally(nixInstall: true, defaults: defaults))

        defaults.set(true, forKey: key)
        XCTAssertTrue(RuntimeVariant.updatesManagedExternally(nixInstall: false, defaults: defaults))
        XCTAssertTrue(RuntimeVariant.updatesManagedExternally(nixInstall: true, defaults: defaults))

        defaults.set(false, forKey: key)
        XCTAssertFalse(RuntimeVariant.updatesManagedExternally(nixInstall: false, defaults: defaults))
        XCTAssertTrue(RuntimeVariant.updatesManagedExternally(nixInstall: true, defaults: defaults))
    }
}
