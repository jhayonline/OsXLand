import XCTest
@testable import OsXLand
import AppKit
import Carbon.HIToolbox
import SwiftUI

final class ConfigMigrationTests: XCTestCase {
    func testFocusChromeDefaultsUseDimAndBlackCorners() {
        XCTAssertFalse(UserConfigDefaults.showFocusBorder)
        XCTAssertTrue(UserConfigDefaults.dimInactiveWindows)
        XCTAssertEqual(UserConfigDefaults.dimIntensity, 0.135, accuracy: 0.0001)
        XCTAssertEqual(UserConfigDefaults.chromeFadeDurationSec, 0.13, accuracy: 0.0001)
        XCTAssertEqual(UserConfigDefaults.focusBracketStyle, .lens)
        XCTAssertEqual(UserConfigDefaults.focusBracketRadius, 20)
        XCTAssertEqual(UserConfigDefaults.focusBracketThickness, 4.5)
        XCTAssertEqual(SavedConfig.empty.focusBracketStyle, .lens)
        XCTAssertEqual(SavedConfig.empty.focusBracketLength, 15)
        XCTAssertEqual(UserConfigDefaults.focusBracketColor, NSColor.black)
        XCTAssertNil(SavedConfig.empty.focusBracketColorHex)
        XCTAssertNil(SavedConfig.empty.focusBracketRadius)
        XCTAssertNil(SavedConfig.empty.focusBracketThickness)
    }

    func testOverlayFloatingColorFollowsConfiguredHex() {
        let config = UserConfig.shared
        let saved = config.floatingBorderColorHex
        defer { config.floatingBorderColorHex = saved }

        config.floatingBorderColorHex = nil
        XCTAssertEqual(config.resolvedFloatingColor, Color.hyprMagenta)

        config.floatingBorderColorHex = "FF8800"
        XCTAssertEqual(config.resolvedFloatingColor, Color(nsColor: NSColor.fromHex("FF8800")!))

        config.floatingBorderColorHex = "not-a-color"
        XCTAssertEqual(config.resolvedFloatingColor, Color.hyprMagenta)
    }

    func testCornerLengthIsOptionalAndRoundTripsIndependently() throws {
        let legacy = Data(#"{"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true,"focusBracketThickness":5}"#.utf8)
        let decoded = try JSONDecoder().decode(SavedConfig.self, from: legacy)
        XCTAssertNil(decoded.overlayAppearance)
        XCTAssertNil(decoded.focusBracketLength)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object["focusBracketLength"] = 12
        let explicit = try JSONDecoder().decode(SavedConfig.self, from: JSONSerialization.data(withJSONObject: object))
        let roundTrip = try JSONDecoder().decode(SavedConfig.self, from: JSONEncoder().encode(explicit))
        XCTAssertEqual(roundTrip.focusBracketLength, 12)
        XCTAssertEqual(roundTrip.focusBracketThickness, 5)
        XCTAssertEqual(UserConfigDefaults.focusBracketLength, 15)
    }

    func testBracketColorMigrationPreservesExplicitLegacyFocusColor() {
        let saved = SavedConfig(
            version: nil, keybinds: [], gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: nil, superKey: nil, excludedBundleIDs: nil,
            showMenuBarIndicator: nil, maxSplitsPerMonitor: nil, disabledMonitors: nil,
            showFocusBorder: false, focusBorderColorHex: "000000", floatingBorderColorHex: nil,
            focusBracketStyle: nil, focusBracketColorHex: nil,
            focusBracketRadius: nil,
            focusBracketThickness: nil,
            dimInactiveWindows: true, dimIntensity: 0.135, mouseHoverPollHz: nil,
            chromeFadeDurationSec: 0.13, windowCornerRadius: nil,
            scratchpadTileByDefault: nil, scratchpadRegionInset: nil)

        XCTAssertEqual(ConfigMigration.resolveFocusBracketColor(saved: saved), "000000")
    }

    func testBracketColorMigrationUsesNewFieldFirstAndNilMeansNeutral() throws {
        let explicit = SavedConfig(
            version: nil, keybinds: [], gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: nil, superKey: nil, excludedBundleIDs: nil,
            showMenuBarIndicator: nil, maxSplitsPerMonitor: nil, disabledMonitors: nil,
            showFocusBorder: nil, focusBorderColorHex: "00FFFF", floatingBorderColorHex: nil,
            focusBracketStyle: .rounded, focusBracketColorHex: "FFFFFF",
            focusBracketRadius: 8,
            focusBracketThickness: nil,
            dimInactiveWindows: nil, dimIntensity: nil, mouseHoverPollHz: nil,
            chromeFadeDurationSec: nil, windowCornerRadius: nil,
            scratchpadTileByDefault: nil, scratchpadRegionInset: nil)
        var neutralJSON = try JSONEncoder().encode(SavedConfig.empty)
        var neutralObject = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: neutralJSON) as? [String: Any])
        neutralObject.removeValue(forKey: "focusBracketColorHex")
        neutralObject.removeValue(forKey: "focusBorderColorHex")
        neutralJSON = try JSONSerialization.data(withJSONObject: neutralObject)
        let neutral = try JSONDecoder().decode(SavedConfig.self, from: neutralJSON)

        XCTAssertEqual(ConfigMigration.resolveFocusBracketColor(saved: explicit), "FFFFFF")
        XCTAssertNil(ConfigMigration.resolveFocusBracketColor(saved: neutral))
    }

    func testResetNeutralBracketDoesNotReimportLegacyBorderColor() throws {
        var data = try JSONEncoder().encode(SavedConfig.empty)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["focusBorderColorHex"] = "000000"
        object["focusBracketStyle"] = FocusBracketStyle.rounded.rawValue
        object.removeValue(forKey: "focusBracketColorHex")
        data = try JSONSerialization.data(withJSONObject: object)
        let saved = try JSONDecoder().decode(SavedConfig.self, from: data)

        XCTAssertNil(ConfigMigration.resolveFocusBracketColor(saved: saved))
    }

    func testUnknownFutureBracketStyleDoesNotDiscardConfig() throws {
        var data = try JSONEncoder().encode(SavedConfig.empty)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["focusBracketStyle"] = "future-style"
        object["focusBorderColorHex"] = "000000"
        object.removeValue(forKey: "focusBracketColorHex")
        object["dimIntensity"] = 0.17
        data = try JSONSerialization.data(withJSONObject: object)

        let saved = try JSONDecoder().decode(SavedConfig.self, from: data)

        XCTAssertEqual(saved.focusBracketStyle, .lens)
        XCTAssertNil(ConfigMigration.resolveFocusBracketColor(saved: saved))
        XCTAssertEqual(saved.dimIntensity, 0.17)
    }

    private let fullConfig = SavedConfig(
        version: nil,
        keybinds: [Keybind(keyCode: 18, modifiers: .superKey, action: .switchWorkspace(1))],
        gapSize: 12, outerPadding: 6, enabled: true,
        focusFollowsMouse: false, superKey: .rightCommand,
        excludedBundleIDs: ["com.apple.FaceTime"],
        showMenuBarIndicator: false,
        overlayAppearance: .dark,
        maxSplitsPerMonitor: ["Display A": 4], disabledMonitors: ["Display B"],
        showFocusBorder: true,
        focusBorderColorHex: "007AFF", floatingBorderColorHex: "FF9500",
        focusBracketStyle: .rounded, focusBracketColorHex: "FFFFFF",
        focusBracketRadius: 14, focusBracketThickness: 3, focusBracketLength: 12,
        dimInactiveWindows: false, dimIntensity: 0.17,
        mouseHoverPollHz: 60, chromeFadeDurationSec: 0.2,
        windowCornerRadius: 13,
        scratchpadTileByDefault: false, scratchpadRegionInset: 0.03,
        restoreLayoutOnLaunch: true,
        windowRules: [WindowRule(bundleID: "com.apple.Terminal", workspace: 2)],
        workspaceNames: ["4": "term"],
        keepFloatingWindowsInFront: true,
        focusBorderFlash: false,
        showNotch: false,
        notchOpensOnHover: false,
        notchShowsScreenshots: false,
        doubleTapSuperTogglesCapsLock: true,
        offeredDefaultKeys: ["toggleMaximize"],
        swipeBetweenWorkspaces: false,
        swipeDirection: .natural)

    private let tolerantFields = [
        "focusFollowsMouse", "hyprKey", "excludedBundleIDs", "showMenuBarIndicator",
        "maxSplitsPerMonitor", "disabledMonitors", "showFocusBorder",
        "focusBorderColorHex", "floatingBorderColorHex", "focusBracketColorHex",
        "focusBracketRadius", "focusBracketThickness", "focusBracketLength",
        "dimInactiveWindows", "dimIntensity", "mouseHoverPollHz", "chromeFadeDurationSec",
        "windowCornerRadius", "scratchpadTileByDefault", "scratchpadRegionInset",
        "restoreLayoutOnLaunch", "windowRules", "workspaceNames", "focusBorderFlash",
        "doubleTapHyprTogglesCapsLock", "keepFloatingWindowsInFront", "offeredDefaultKeys",
        "swipeBetweenWorkspaces", "swipeDirection",
        "showNotch", "notchOpensOnHover", "notchShowsScreenshots",
    ]

    private func jsonObject(_ saved: SavedConfig) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
    }

    private func decode(_ object: [String: Any]) throws -> SavedConfig {
        try JSONDecoder().decode(SavedConfig.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testUnknownSuperKeyKeepsEveryOtherSetting() throws {
        var object = try jsonObject(fullConfig)
        object["hyprKey"] = "rightFn"

        let saved = try decode(object)

        XCTAssertNil(saved.superKey)
        XCTAssertEqual(saved.superKey ?? UserConfigDefaults.superKey, .capsLock)
        XCTAssertEqual(saved.keybinds, fullConfig.keybinds)
        XCTAssertEqual(saved.gapSize, 12)
        XCTAssertEqual(saved.excludedBundleIDs, ["com.apple.FaceTime"])
        XCTAssertEqual(saved.focusBorderColorHex, "007AFF")
        XCTAssertEqual(saved.dimIntensity, 0.17)
        XCTAssertEqual(saved.overlayAppearance, .dark)
        XCTAssertEqual(saved.restoreLayoutOnLaunch, true)
        object.removeValue(forKey: "hyprKey")
        XCTAssertEqual(try jsonObject(saved) as NSDictionary, object as NSDictionary)
    }

    func testEachOptionalFieldDropsOnlyItselfWhenUnreadable() throws {
        let original = try jsonObject(fullConfig)
        XCTAssertEqual(Set(tolerantFields).subtracting(original.keys), [],
                       "the fixture must set every tolerant field")

        var cases: [(String, Any)] = tolerantFields.map { ($0, ["future": "value"]) }
        cases += [
            ("hyprKey", "rightFn"),
            ("hyprKey", 3),
            ("mouseHoverPollHz", 119.5),
            ("excludedBundleIDs", [42]),
            ("maxSplitsPerMonitor", ["Display A": "four"]),
            ("dimIntensity", "0.2"),
            ("showFocusBorder", "yes"),
            ("focusBorderColorHex", 0x007AFF),
            ("workspaceNames", ["4": 4]),
            ("workspaceNames", ["11": "x", "4": ""]),
        ]
        for (key, bad) in cases {
            var object = original
            object[key] = bad
            let saved = try decode(object)
            var expected = original
            expected.removeValue(forKey: key)
            XCTAssertEqual(try jsonObject(saved) as NSDictionary, expected as NSDictionary,
                           "\(key) = \(bad)")
        }
    }

    func testTolerantDecodeRoundTripIsByteStable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        let first = try encoder.encode(fullConfig)
        XCTAssertEqual(try encoder.encode(JSONDecoder().decode(SavedConfig.self, from: first)), first)

        var object = try jsonObject(fullConfig)
        object["hyprKey"] = "rightFn"
        object["dimIntensity"] = ["future": "value"]
        let dropped = try encoder.encode(decode(object))
        XCTAssertEqual(try encoder.encode(JSONDecoder().decode(SavedConfig.self, from: dropped)), dropped)
    }

    func testEverySuperKeyRoundTripsByteStable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for key in SuperKey.allCases {
            var object = try jsonObject(fullConfig)
            object["hyprKey"] = key.rawValue
            let first = try encoder.encode(decode(object))
            let again = try JSONDecoder().decode(SavedConfig.self, from: first)
            XCTAssertEqual(again.superKey, key)
            XCTAssertEqual(try encoder.encode(again), first, key.rawValue)
        }
    }

    func testLeftoverOverlayStyleKeyIsIgnored() throws {
        let expected = try jsonObject(fullConfig) as NSDictionary
        for value in ["classic", "glass"] {
            var object = try jsonObject(fullConfig)
            object["overlayStyle"] = value
            let saved = try decode(object)
            XCTAssertEqual(try jsonObject(saved) as NSDictionary, expected, value)
        }
    }

    func testCoreFieldsStayStrict() throws {
        let cases: [(String, Any)] = [
            ("gapSize", "8"), ("outerPadding", "8"), ("enabled", "yes"), ("version", "2"),
        ]
        for (key, bad) in cases {
            var object = try jsonObject(fullConfig)
            object[key] = bad
            XCTAssertThrowsError(try decode(object), key)
        }
    }

    private let oldFloat = Keybind(keyCode: 17, modifiers: [.superKey, .shift], action: .toggleFloating)
    private let newFloat = Keybind(keyCode: 17, modifiers: .superKey, action: .toggleFloating)
    private let oldFloatingFocus = Keybind(keyCode: 3, modifiers: .superKey, action: .focusFloating)
    private let newFloatingFocus = Keybind(keyCode: 17, modifiers: [.superKey, .shift], action: .focusFloating)

    private let oldSuperF = Keybind(keyCode: 3, modifiers: .superKey, action: .moveToNextEmptyWorkspace)
    private let newSuperF = Keybind(keyCode: 3, modifiers: .superKey, action: .toggleMaximize)

    private let focusNext = Keybind(keyCode: 30, modifiers: .superKey, action: .cycleWindowFocus(1))
    private let focusPrevious = Keybind(keyCode: 33, modifiers: .superKey, action: .cycleWindowFocus(-1))
    private let windowRules = Keybind(keyCode: 34, modifiers: .superKey, action: .showWindowRules)

    private func cycleBinds(_ binds: [Keybind]) -> [Keybind] {
        binds.filter { if case .cycleWindowFocus = $0.action { return true }; return false }
    }

    private var olderDefaults: [Keybind] { Keybind.sample.filter { cycleBinds([$0]).isEmpty } }
    private var olderOffered: Set<String> {
        Keybind.defaultKeyNames.subtracting(["cycleWindowFocus(1)", "cycleWindowFocus(-1)"])
    }

    private func tempStore() throws -> (ConfigStore, URL, () -> Void) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("OfferedDefaults-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent("config.json")
        let store = ConfigStore(localConfigURL: local,
                                monitorConfigURL: dir.appendingPathComponent("monitor-config.json"),
                                iCloudRootURL: dir.appendingPathComponent("cloud", isDirectory: true))
        return (store, local, { try? fm.removeItem(at: dir) })
    }

    private func load(_ store: ConfigStore) -> UserConfig {
        let config = UserConfig(store: store, iCloudSyncEnabled: false, repairsOnLaunch: false)
        store.stopFileWatcher()
        return config
    }

    func testDefaultKeyNamesComeFromTheWireFormatAndAreUnique() {
        XCTAssertEqual(Keybind.defaultKeyNames.count, Keybind.sample.count)
        XCTAssertEqual(Action.cycleWindowFocus(-1).defaultKeyName, "cycleWindowFocus(-1)")
        XCTAssertEqual(Action.switchWorkspace(10).defaultKeyName, "switchDesktop(10)")
        XCTAssertEqual(Action.focusDirection(.left).defaultKeyName, "focusDirection(left)")
        XCTAssertEqual(Action.moveWindowToMonitor(.up).defaultKeyName, "moveWorkspaceToMonitor(up)")
        XCTAssertEqual(Action.launchApp(bundleID: "com.apple.Terminal").defaultKeyName,
                       "launchApp(com.apple.Terminal)")
        XCTAssertEqual(Action.toggleMaximize.defaultKeyName, "toggleMaximize")
    }

    func testFreshInstallHasTheSwipeOnAndInverted() throws {
        let (store, _, cleanup) = try tempStore()
        defer { cleanup() }
        let config = load(store)
        XCTAssertTrue(config.swipeBetweenWorkspaces)
        XCTAssertEqual(config.swipeDirection, .inverted)
    }

    func testAConfigFromBeforeTheSwipeLoadsWithItOnAndInverted() throws {
        let (store, local, cleanup) = try tempStore()
        defer { cleanup() }
        try Data(#"{"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true}"#.utf8).write(to: local)
        let config = load(store)
        XCTAssertTrue(config.swipeBetweenWorkspaces)
        XCTAssertEqual(config.swipeDirection, .inverted)
    }

    func testOfferedListIsOptionalAndTolerant() throws {
        var object = try jsonObject(fullConfig)
        XCTAssertEqual(object["offeredDefaultKeys"] as? [String], ["toggleMaximize"])
        object["offeredDefaultKeys"] = 42
        XCTAssertNil(try decode(object).offeredDefaultKeys)
        XCTAssertEqual(try decode(object).gapSize, 12)
        object.removeValue(forKey: "offeredDefaultKeys")
        XCTAssertNil(try decode(object).offeredDefaultKeys)
    }

    func testScratchpadTilesNewMembersByDefault() {
        XCTAssertTrue(UserConfigDefaults.scratchpadTileByDefault)
        XCTAssertTrue(SavedConfig.empty.scratchpadTileByDefault == true)
    }

    func testExplicitFloatingScratchpadPreferenceRoundTrips() throws {
        var json = try JSONEncoder().encode(SavedConfig.empty)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        object["scratchpadTileByDefault"] = false
        json = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(SavedConfig.self, from: json)
        XCTAssertEqual(decoded.scratchpadTileByDefault, false)
    }

    func testScratchpadEntryModeUsesDefaultAndPreservesExistingMembers() {
        XCTAssertEqual(ScratchpadController.entryMode(
            isExistingMember: false, tileByDefault: true), .tiled)
        XCTAssertEqual(ScratchpadController.entryMode(
            isExistingMember: false, tileByDefault: false), .floating)
        XCTAssertEqual(ScratchpadController.entryMode(
            isExistingMember: true, tileByDefault: true), .preserve)
        XCTAssertEqual(ScratchpadController.entryMode(
            isExistingMember: true, tileByDefault: false), .preserve)
    }

    func testSavedConfigWithoutVersionDecodesAsV1() throws {
        let json = """
        {"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertNil(saved.version)
        XCTAssertEqual(ConfigMigration.schemaVersion(of: saved), 1)
    }

    func testSavedConfigWithExplicitVersionDecodes() throws {
        let json = """
        {"version":1,"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.version, 1)
        XCTAssertEqual(ConfigMigration.schemaVersion(of: saved), 1)
    }

    func testEncoderOmitsVersionWhenNil() throws {
        let saved = SavedConfig.empty
        let s = String(data: try JSONEncoder().encode(saved), encoding: .utf8)!
        XCTAssertFalse(s.contains("\"version\""),
                       "version field must be omitted from encoded JSON: \(s)")
    }

    func testMinimalSavedConfigDecodes() throws {
        let json = """
        {"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.count, 0)
        XCTAssertEqual(saved.gapSize, 8)
        XCTAssertNil(saved.focusFollowsMouse)
        XCTAssertNil(saved.superKey)
        XCTAssertNil(saved.excludedBundleIDs)
        XCTAssertNil(saved.dimIntensity)
        XCTAssertNil(saved.maxSplitsPerMonitor)
        XCTAssertNil(saved.windowCornerRadius)
        XCTAssertNil(saved.focusBracketStyle)
        XCTAssertNil(saved.focusBracketColorHex)
        XCTAssertNil(saved.focusBracketRadius)
        XCTAssertNil(saved.scratchpadTileByDefault)
        XCTAssertNil(saved.scratchpadRegionInset)
    }

    func testSavedConfigRoundTripsFullPayload() throws {
        let original = SavedConfig(
            version: nil,
            keybinds: [Keybind(keyCode: 18, modifiers: .superKey, action: .switchWorkspace(1))],
            gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: true, superKey: .capsLock,
            excludedBundleIDs: ["com.apple.FaceTime"],
            showMenuBarIndicator: true,
            maxSplitsPerMonitor: nil, disabledMonitors: nil,
            showFocusBorder: true,
            focusBorderColorHex: "007AFF", floatingBorderColorHex: nil,
            focusBracketStyle: .rounded, focusBracketColorHex: "FFFFFF",
            focusBracketRadius: 8,
            focusBracketThickness: 4.5,
            dimInactiveWindows: true, dimIntensity: 0.5,
            mouseHoverPollHz: nil, chromeFadeDurationSec: nil,
            windowCornerRadius: 13,
            scratchpadTileByDefault: true, scratchpadRegionInset: 0.03)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SavedConfig.self, from: data)
        XCTAssertEqual(decoded.keybinds.first?.action, .switchWorkspace(1))
        XCTAssertEqual(decoded.focusFollowsMouse, true)
        XCTAssertEqual(decoded.superKey, .capsLock)
        XCTAssertEqual(decoded.excludedBundleIDs, ["com.apple.FaceTime"])
        XCTAssertEqual(decoded.dimIntensity, 0.5)
        XCTAssertEqual(decoded.focusBorderColorHex, "007AFF")
        XCTAssertEqual(decoded.focusBracketStyle, .rounded)
        XCTAssertEqual(decoded.focusBracketColorHex, "FFFFFF")
        XCTAssertEqual(decoded.focusBracketRadius, 8)
        XCTAssertEqual(decoded.focusBracketThickness, 4.5)
        XCTAssertEqual(decoded.windowCornerRadius, 13)
        XCTAssertEqual(decoded.scratchpadTileByDefault, true)
        XCTAssertEqual(decoded.scratchpadRegionInset, 0.03)
    }

    func testResolveMonitorConfigPrefersLocalFile() {
        let local = SavedMonitorConfig(
            maxSplitsPerMonitor: ["Display A": 4],
            disabledMonitors: ["Display B"])
        let embedded = SavedConfig(
            version: nil, keybinds: [], gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: nil, superKey: nil, excludedBundleIDs: nil,
            showMenuBarIndicator: nil,
            maxSplitsPerMonitor: ["Old": 99], disabledMonitors: ["Old"],
            showFocusBorder: nil, focusBorderColorHex: nil,
            floatingBorderColorHex: nil, focusBracketStyle: nil, focusBracketColorHex: nil,
            focusBracketRadius: nil,
            focusBracketThickness: nil,
            dimInactiveWindows: nil, dimIntensity: nil,
            mouseHoverPollHz: nil, chromeFadeDurationSec: nil,
            windowCornerRadius: nil,
            scratchpadTileByDefault: nil, scratchpadRegionInset: nil)
        let r = ConfigMigration.resolveMonitorConfig(local: local, embedded: embedded)
        XCTAssertEqual(r.maxSplits, ["Display A": 4])
        XCTAssertEqual(r.disabled, ["Display B"])
        XCTAssertFalse(r.needsLocalWrite,
                       "local file present — no migration needed")
    }

    func testResolveMonitorConfigMigratesFromEmbeddedWhenLocalAbsent() {
        let embedded = SavedConfig(
            version: nil, keybinds: [], gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: nil, superKey: nil, excludedBundleIDs: nil,
            showMenuBarIndicator: nil,
            maxSplitsPerMonitor: ["DELL U2723QE": 2],
            disabledMonitors: ["External"],
            showFocusBorder: nil, focusBorderColorHex: nil,
            floatingBorderColorHex: nil, focusBracketStyle: nil, focusBracketColorHex: nil,
            focusBracketRadius: nil,
            focusBracketThickness: nil,
            dimInactiveWindows: nil, dimIntensity: nil,
            mouseHoverPollHz: nil, chromeFadeDurationSec: nil,
            windowCornerRadius: nil,
            scratchpadTileByDefault: nil, scratchpadRegionInset: nil)
        let r = ConfigMigration.resolveMonitorConfig(local: nil, embedded: embedded)
        XCTAssertEqual(r.maxSplits, ["DELL U2723QE": 2])
        XCTAssertEqual(r.disabled, ["External"])
        XCTAssertTrue(r.needsLocalWrite,
                      "embedded data present + no local file → must persist locally")
    }

    func testResolveMonitorConfigEmptyWhenNothingPresent() {
        let r = ConfigMigration.resolveMonitorConfig(local: nil, embedded: nil)
        XCTAssertEqual(r.maxSplits, [:])
        XCTAssertEqual(r.disabled, [])
        XCTAssertFalse(r.needsLocalWrite)
    }

    func testResolveMonitorConfigEmptyEmbeddedDoesNotTriggerWrite() {
        let embedded = SavedConfig(
            version: nil, keybinds: [], gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: nil, superKey: nil, excludedBundleIDs: nil,
            showMenuBarIndicator: nil,
            maxSplitsPerMonitor: nil, disabledMonitors: nil,
            showFocusBorder: nil, focusBorderColorHex: nil,
            floatingBorderColorHex: nil, focusBracketStyle: nil, focusBracketColorHex: nil,
            focusBracketRadius: nil,
            focusBracketThickness: nil,
            dimInactiveWindows: nil, dimIntensity: nil,
            mouseHoverPollHz: nil, chromeFadeDurationSec: nil,
            windowCornerRadius: nil,
            scratchpadTileByDefault: nil, scratchpadRegionInset: nil)
        let r = ConfigMigration.resolveMonitorConfig(local: nil, embedded: embedded)
        XCTAssertFalse(r.needsLocalWrite,
                       "no monitor data anywhere — nothing to write")
    }

    func testFromHexValidSixDigit() {
        XCTAssertNotNil(NSColor.fromHex("007AFF"))
        XCTAssertNotNil(NSColor.fromHex("#007AFF"))
    }

    func testWindowCornerRadiusDefaultsPreservePreviousBehavior() {
        XCTAssertEqual(UserConfigDefaults.windowCornerRadius(forOSMajorVersion: 15), 10)
        XCTAssertEqual(UserConfigDefaults.windowCornerRadius(forOSMajorVersion: 26), 16)
        XCTAssertEqual(UserConfigDefaults.windowCornerRadius(forOSMajorVersion: 27), 16)
    }

    func testUnsetWindowCornerRadiusTracksOSVersion() {
        XCTAssertEqual(UserConfigDefaults.resolvedWindowCornerRadius(
            override: nil, forOSMajorVersion: 15), 10)
        XCTAssertEqual(UserConfigDefaults.resolvedWindowCornerRadius(
            override: nil, forOSMajorVersion: 26), 16)
    }

    func testExplicitWindowCornerRadiusOverridesOSDefault() {
        XCTAssertEqual(UserConfigDefaults.resolvedWindowCornerRadius(
            override: 13, forOSMajorVersion: 15), 13)
        XCTAssertEqual(UserConfigDefaults.resolvedWindowCornerRadius(
            override: 13, forOSMajorVersion: 26), 13)
    }

    func testOSDefaultWindowCornerRadiusIsNotPersisted() throws {
        let saved = SavedConfig.empty
        XCTAssertNil(saved.windowCornerRadius)

        let json = String(data: try JSONEncoder().encode(saved), encoding: .utf8)!
        XCTAssertFalse(json.contains("\"windowCornerRadius\""),
                       "OS-default mode must stay adaptive instead of pinning a resolved value: \(json)")
    }

    func testFromHexEmptyReturnsNil() {
        XCTAssertNil(NSColor.fromHex(""))
    }

    func testFromHexWrongLengthReturnsNil() {
        XCTAssertNil(NSColor.fromHex("ABC"))
        XCTAssertNil(NSColor.fromHex("12345"))
        XCTAssertNil(NSColor.fromHex("1234567"))
    }

    func testFromHexNonHexCharsReturnsNil() {
        XCTAssertNil(NSColor.fromHex("ZZZZZZ"))
        XCTAssertNil(NSColor.fromHex("not!ok"))
    }

    func testFromHexDoesNotCrashOnArbitraryInput() {
        let pathological = ["", "#", "##", "12 34 56", "💀💀💀💀💀💀", "\n\n\n"]
        for h in pathological {
            _ = NSColor.fromHex(h)
        }
    }
}

private extension Keybind {
    var chordKey: String { "\(modifiers.rawValue)-\(keyCode)" }
}
