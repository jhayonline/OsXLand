import Carbon.HIToolbox
import XCTest
@testable import OsXLand

final class XenithStarterTests: XCTestCase {
    private func defaults(keybinds: [Keybind]) -> XenithStarter.Source {
        XenithStarter.Source(
            keybinds: keybinds, superKey: .capsLock, doubleTapSuperTogglesCapsLock: true, focusFollowsMouse: true,
            mouseHoverPollHz: 120, swipeBetweenWorkspaces: true, swipeDirection: .inverted, gapSize: 8,
            outerPadding: 8, keepCursorOnWorkspaceSwitch: false, keepFloatingWindowsInFront: true,
            restoreLayoutOnLaunch: false, focusBracketStyle: .lens, focusBracketColorHex: "000000",
            floatingBorderColorHex: nil, windowCornerRadius: nil, showFocusBorder: false, focusBorderColorHex: nil,
            focusBorderFlash: true, animateFocusIndicator: true, dimInactiveWindows: true, dimIntensity: 0.135,
            chromeFadeDurationSec: 0.13, showNotch: true, notchOpensOnHover: true, notchShowsScreenshots: true,
            windowRules: [WindowRule(bundleID: "com.spotify.client", workspace: 9)],
            floatingRules: [FloatingRule(bundleID: "com.apple.finder", action: .float, match: .titleContains("Info"))],
            excludedBundleIDs: ["com.apple.FaceTime", "com.apple.systempreferences"],
            workspaceNames: ["2": "web"])
    }

    func testQuotingEscapesWhatXenithReads() {
        XCTAssertEqual(XenithStarter.quote(#"say "hi" {x} \ ok"#), #""say \"hi\" \{x\} \\ ok""#)
    }

    func testTheDefaultBindsGroupIntoSections() {
        let text = XenithStarter.render(defaults(keybinds: Keybind.defaults))
        XCTAssertTrue(text.contains("binds: arrows() + vim_keys() + workspaces() + other(),"), text)
        XCTAssertTrue(text.contains("{ mods: [Super, Shift], key: pair[0], action: SwapWindow(pair[1]) },"), text)
        XCTAssertTrue(text.contains("{ mods: [Super], key: digit(i), action: Workspace(i) },"), text)
        XCTAssertTrue(text.contains("input: { double_tap_super_toggles_caps_lock: true },"), text)
        XCTAssertTrue(text.contains("general: { gaps_in: 8, gaps_out: 8, keep_floating_in_front: true },"), text)
    }

    func testTheStarterBuildsAndGivesBackTheSameSettings() throws {
        try XCTSkipIf(XenithConfigLoader.xenithExecutable() == nil, "xenith is not installed")
        let ghostty = Keybind(keyCode: UInt16(kVK_Return), modifiers: [.superKey],
                              action: .runCommand(label: "New Ghostty window",
                                                  command: #"osascript -e 'tell application "Ghostty" to activate'"#))
        let source = defaults(keybinds: Keybind.defaults.filter { $0.id != ghostty.id } + [ghostty])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xenith-starter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("lib/osxland")
        let config = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: config.appendingPathComponent("src"), withIntermediateDirectories: true)
        try XenithStarter.manifest(libraryPath: library.path)
            .write(to: config.appendingPathComponent("xenith.toml"), atomically: true, encoding: .utf8)
        try XenithStarter.render(source)
            .write(to: config.appendingPathComponent("src/main.xen"), atomically: true, encoding: .utf8)
        let loader = XenithConfigLoader(configDirectory: config, libraryDirectory: library)
        loader.installLibrary(from: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("xenith/osxland"))
        guard case let .loaded(settings, problems) = loader.load() else {
            return XCTFail("starter didn't load: \(loader.load())")
        }
        XCTAssertEqual(problems, [])
        XCTAssertEqual(Set(settings.keybinds.map(\.id)), Set(source.keybinds.map(\.id)))
        XCTAssertEqual(settings.keybinds.count, source.keybinds.count)
        for bind in source.keybinds {
            XCTAssertEqual(settings.keybinds.first { $0.id == bind.id }?.action, bind.action)
        }
        XCTAssertTrue(settings.doubleTapSuperTogglesCapsLock)
        XCTAssertTrue(settings.keepFloatingWindowsInFront)
        XCTAssertEqual(settings.windowRules, source.windowRules)
        XCTAssertEqual(settings.floatingRules, source.floatingRules)
        XCTAssertEqual(settings.excludedBundleIDs, source.excludedBundleIDs)
        XCTAssertEqual(settings.workspaceNames, source.workspaceNames)
        XCTAssertEqual(settings.focusBracketColorHex, "000000")
    }
}
