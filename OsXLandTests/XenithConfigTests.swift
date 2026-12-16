import Carbon.HIToolbox
import XCTest
@testable import OsXLand

final class XenithConfigTests: XCTestCase {
    private func document(binds: String = "[]", rules: String? = nil, monitors: String = "[]",
                          extra: String = "") -> String {
        let rulesJSON = rules ?? #"{"homes":[],"floating":[],"never_tile":["com.apple.FaceTime"]}"#
        return """
        {"schema":1,
         "input":{"super_key":"CapsLock","double_tap_super_toggles_caps_lock":false,"focus_follows_mouse":true,
                  "hover_rate_hz":120,"swipe_between_workspaces":true,"natural_swipe":false},
         "general":{"gaps_in":6,"gaps_out":10,"keep_cursor_on_workspace_switch":false,
                    "keep_floating_in_front":false,"restore_layout_on_launch":false,
                    "accept_links":false},
         "decoration":{"focus":"Lens","focus_color":"#000000","rounding":12,"border":false,"flash_on_focus":true,
                       "animate":true,"dim_inactive":true,"dim_strength":0.135,"fade_seconds":0.13},
         "notch":{"enabled":true,"open_on_hover":true,"screenshots":true},
         "binds":\(binds),
         "rules":\(rulesJSON),
         "workspace_names":{"1":"code","42":"nope"},
         "scratchpads":{"tile":true,"inset":0.06,"names":{}},
         "monitors":\(monitors),
         "overlay":{"appearance":"System"},
         "status":{"export_state":false}\(extra)}
        """
    }

    private func translate(_ json: String,
                           apps: [String: String] = ["Ghostty": "com.mitchellh.ghostty"]) throws -> (XenithSettings, [String]) {
        let doc = try XenithConfigDocument.decode(Data(json.utf8))
        return XenithTranslation.settings(from: doc, resolveApp: { apps[$0] })
    }

    func testSectionsBecomeSettings() throws {
        let (s, problems) = try translate(document())
        XCTAssertEqual(problems, [])
        XCTAssertEqual(s.gapSize, 6)
        XCTAssertEqual(s.outerPadding, 10)
        XCTAssertEqual(s.windowCornerRadius, 12)
        XCTAssertEqual(s.focusBracketStyle, .lens)
        XCTAssertEqual(s.focusBracketColorHex, "000000")
        XCTAssertNil(s.floatingBorderColorHex)
        XCTAssertEqual(s.superKey, .capsLock)
        XCTAssertEqual(s.swipeDirection, .inverted)
        XCTAssertEqual(s.excludedBundleIDs, ["com.apple.FaceTime"])
        XCTAssertEqual(s.workspaceNames, ["1": "code"])
    }

    func testLaunchAtLoginIsLeftAloneUnlessTheConfigSetsIt() throws {
        XCTAssertNil(try translate(document()).0.launchAtLogin)
        let on = document().replacingOccurrences(of: #""accept_links":false"#,
                                                 with: #""accept_links":false,"launch_at_login":true"#)
        XCTAssertEqual(try translate(on).0.launchAtLogin, true)
        let off = document().replacingOccurrences(of: #""accept_links":false"#,
                                                  with: #""accept_links":false,"launch_at_login":false"#)
        XCTAssertEqual(try translate(off).0.launchAtLogin, false)
    }

    func testBetaUpdatesAreLeftAloneUnlessTheConfigSetsThem() throws {
        XCTAssertNil(try translate(document()).0.betaUpdates)
        let on = document().replacingOccurrences(of: #""accept_links":false"#,
                                                 with: #""accept_links":false,"beta_updates":true"#)
        XCTAssertEqual(try translate(on).0.betaUpdates, true)
        let off = document().replacingOccurrences(of: #""accept_links":false"#,
                                                  with: #""accept_links":false,"beta_updates":false"#)
        XCTAssertEqual(try translate(off).0.betaUpdates, false)
    }

    func testWorkspaceSwitchCutsUnlessTheConfigAsksForASlide() throws {
        XCTAssertNil(try translate(document()).0.workspaceSlideSeconds)
        let cut = document(extra: #","animations":{"workspace_switch":"Cut","workspace_switch_ms":300}"#)
        XCTAssertNil(try translate(cut).0.workspaceSlideSeconds)
        let slide = document(extra: #","animations":{"workspace_switch":"Slide","workspace_switch_ms":300}"#)
        let (settings, problems) = try translate(slide)
        XCTAssertEqual(settings.workspaceSlideSeconds, 0.3)
        XCTAssertEqual(problems, [])
    }

    func testASlideDurationOutsideTheRangeIsClampedAndNamed() throws {
        let slow = document(extra: #","animations":{"workspace_switch":"Slide","workspace_switch_ms":5000}"#)
        let (settings, problems) = try translate(slow)
        XCTAssertEqual(settings.workspaceSlideSeconds, 1.0)
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(problems[0].contains("workspace_switch_ms"))
        let quick = document(extra: #","animations":{"workspace_switch":"Slide","workspace_switch_ms":0}"#)
        XCTAssertEqual(try translate(quick).0.workspaceSlideSeconds, 0.05)
    }

    func testAnUnknownTransitionCutsAndIsNamed() throws {
        let odd = document(extra: #","animations":{"workspace_switch":"Spin","workspace_switch_ms":200}"#)
        let (settings, problems) = try translate(odd)
        XCTAssertNil(settings.workspaceSlideSeconds)
        XCTAssertEqual(problems.count, 1)
    }

    func testASlideNamesWhatItIsMissing() throws {
        let slide = try translate(document(extra: #","animations":{"workspace_switch":"Slide","workspace_switch_ms":220}"#)).0
        XCTAssertNil(XenithConfigCoordinator.slideProblem(slide, macOS14: true, screenRecording: true))
        XCTAssertTrue(XenithConfigCoordinator.slideProblem(slide, macOS14: true, screenRecording: false)?
            .contains("Screen Recording") == true)
        XCTAssertTrue(XenithConfigCoordinator.slideProblem(slide, macOS14: false, screenRecording: true)?
            .contains("macOS 14") == true)
        let cut = try translate(document()).0
        XCTAssertNil(XenithConfigCoordinator.slideProblem(cut, macOS14: false, screenRecording: false))
    }

    func testNotchAirDropIsOnUnlessTheConfigTurnsItOff() throws {
        XCTAssertTrue(try translate(document()).0.notchAirDrop)
        let off = document().replacingOccurrences(of: #""screenshots":true}"#,
                                                  with: #""screenshots":true,"airdrop":false}"#)
        XCTAssertFalse(try translate(off).0.notchAirDrop)
    }

    func testNotchPanelsAndIndicatorsAreOnUnlessTheConfigTurnsThemOff() throws {
        XCTAssertEqual(try translate(document()).0.notchFeatures, NotchFeatures())
        let off = document().replacingOccurrences(of: #""screenshots":true}"#,
                                                  with: #""screenshots":true,"calendar":false,"volume":false}"#)
        XCTAssertEqual(try translate(off).0.notchFeatures,
                       NotchFeatures(media: true, calendar: false, volume: false, brightness: true, battery: true))
        let noRecording = document().replacingOccurrences(of: #""screenshots":true}"#,
                                                          with: #""screenshots":true,"recording":false}"#)
        XCTAssertFalse(try translate(noRecording).0.notchFeatures.recording)
        let quiet = document().replacingOccurrences(of: #""screenshots":true}"#,
                                                    with: #""screenshots":true,"calls":false,"camera":false,"microphone":false}"#)
        let features = try translate(quiet).0.notchFeatures
        XCTAssertFalse(features.calls || features.camera || features.microphone)
        XCTAssertTrue(features.recording)
        let more = document().replacingOccurrences(of: #""screenshots":true}"#,
                                                   with: #""screenshots":true,"timer":false,"downloads":false,"tray":false,"lock":false,"haptics":false}"#)
        let extras = try translate(more).0.notchFeatures
        XCTAssertFalse(extras.timer || extras.downloads || extras.tray || extras.lock || extras.haptics)
        let defaults = try translate(document()).0.notchFeatures
        XCTAssertTrue(defaults.timer && defaults.downloads && defaults.tray && defaults.lock && defaults.haptics)
    }

    func testFinderIsFoundByName() {
        XCTAssertEqual(InstalledApps.bundleID(for: "Finder"), "com.apple.finder")
    }

    func testModsAsAListBecomeModifierFlags() throws {
        let binds = #"[{"mods":["Super","Shift"],"key":"H","action":{"SwapWindow":"Left"}}]"#
        let (s, problems) = try translate(document(binds: binds))
        XCTAssertEqual(problems, [])
        XCTAssertEqual(s.keybinds, [Keybind(keyCode: UInt16(kVK_ANSI_H), modifiers: [.superKey, .shift],
                                            action: .swapDirection(.left))])
    }

    func testEveryActionShapeTranslates() throws {
        let binds = """
        [{"mods":["Super"],"key":"H","action":{"MoveFocus":"Left"}},
         {"mods":["Super"],"key":"Digit1","action":{"Workspace":1}},
         {"mods":["Super","Shift"],"key":"Digit0","action":{"MoveToWorkspace":10}},
         {"mods":["Super"],"key":"Return","action":{"App":"Ghostty"}},
         {"mods":["Super","Ctrl"],"key":"Return","action":{"App":"com.apple.Safari"}},
         {"mods":["Super","Shift"],"key":"Return","action":{"Exec":{"run":"open -na Ghostty","label":""}}},
         {"mods":["Super"],"key":"F","action":"Maximize"},
         {"mods":["Super"],"key":"Slash","action":"ShowKeybinds"},
         {"mods":["Super","Alt"],"key":"S","action":{"CustomScratchpad":2}},
         {"mods":["Super","Cmd"],"key":"Tab","action":{"CycleWorkspace":-1}}]
        """
        let (s, problems) = try translate(document(binds: binds))
        XCTAssertEqual(problems, [])
        XCTAssertEqual(s.keybinds.map(\.action), [
            .focusDirection(.left), .switchWorkspace(1), .moveToWorkspace(10),
            .launchApp(bundleID: "com.mitchellh.ghostty"), .launchApp(bundleID: "com.apple.Safari"),
            .runCommand(label: "open -na Ghostty", command: "open -na Ghostty"),
            .toggleMaximize, .showKeybinds, .toggleCustomScratchpad(102), .cycleWorkspace(-1),
        ])
        XCTAssertEqual(s.keybinds[9].modifiers, [.superKey, .command])
    }

    func testABadBindIsDroppedAndNamedWhileTheRestApply() throws {
        let binds = """
        [{"mods":["Super"],"key":"H","action":{"MoveFocus":"Left"}},
         {"mods":["Super"],"key":"H","action":"Close"},
         {"mods":["Super"],"key":"B","action":{"App":"NoSuchApp"}},
         {"mods":["Super"],"key":"Digit1","action":{"Workspace":11}},
         {"mods":["Super"],"key":"T","action":{"Teleport":1}},
         {"mods":["Super"],"key":"J","action":{"MoveFocus":"Down"}}]
        """
        let (s, problems) = try translate(document(binds: binds))
        XCTAssertEqual(s.keybinds.map(\.action), [.focusDirection(.left), .focusDirection(.down)])
        XCTAssertEqual(problems, [
            "bind 5: this OsXLand doesn't know its action",
            "bind 2: Super+H is already bound by bind 1",
            "bind 3: no app named NoSuchApp",
            "bind 4: workspace 11 is not 1–10",
        ])
    }

    func testRulesResolveAppsAndTitles() throws {
        let rules = """
        {"homes":[{"app":"Ghostty","workspace":2},{"app":"Missing","workspace":3},{"app":"com.x.y","workspace":0}],
         "floating":[{"app":"com.apple.finder","float":true,"title_contains":"Info"},
                     {"app":"com.apple.Notes","float":false}],
         "never_tile":[]}
        """
        let (s, problems) = try translate(document(rules: rules))
        XCTAssertEqual(s.windowRules, [WindowRule(bundleID: "com.mitchellh.ghostty", workspace: 2)])
        XCTAssertEqual(s.floatingRules, [
            FloatingRule(bundleID: "com.apple.finder", action: .float, match: .titleContains("Info")),
            FloatingRule(bundleID: "com.apple.Notes", action: .tile, match: nil),
        ])
        XCTAssertEqual(problems, ["home for Missing: no such app", "home for com.x.y: workspace 0 is not 1–10"])
    }

    func testScratchpadsNumberFromOneAndNameTheirLayers() throws {
        let json = document(binds: #"[{"mods":["Super"],"key":"M","action":{"CustomScratchpad":3}}]"#,
                            rules: #"{"homes":[{"app":"com.apple.Music","workspace":0,"scratchpad":1},{"app":"com.x.y","workspace":0,"scratchpad":0}],"floating":[],"never_tile":[]}"#)
            .replacingOccurrences(of: #""names":{}"#, with: #""names":{"1":"Music"}"#)
        let (s, problems) = try translate(json)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(s.windowRules, [WindowRule(bundleID: "com.apple.Music", workspace: 101),
                                       WindowRule(bundleID: "com.x.y", workspace: ScratchpadID.main.workspace)])
        XCTAssertEqual(s.scratchpads.map(\.id), [101, 103])
        XCTAssertEqual(s.scratchpads.first?.name, "Music")
        XCTAssertNotNil(ScratchpadID(workspace: s.scratchpads[1].id))
    }

    func testMonitorsReplaceTheMonitorSettingsOnlyWhenGiven() throws {
        XCTAssertNil(try translate(document()).0.monitors)
        let monitors = #"[{"name":"LG","workspaces":[6,7,12],"gaps_out":20,"max_splits":3,"tile":true},{"name":"Air","workspaces":[],"tile":false}]"#
        let (s, problems) = try translate(document(monitors: monitors))
        XCTAssertEqual(problems, ["monitor LG: workspace 12 is not 1–10"])
        XCTAssertEqual(s.monitors?.workspaces, ["LG": [6, 7]])
        XCTAssertEqual(s.monitors?.outerPadding["LG"], EdgePadding(top: 20, left: 20, bottom: 20, right: 20))
        XCTAssertEqual(s.monitors?.maxSplits, ["LG": 3])
        XCTAssertEqual(s.monitors?.disabled, ["Air"])
    }

    func testOverlayStatusAndCorners() throws {
        let json = document()
            .replacingOccurrences(of: #""overlay":{"appearance":"System"}"#, with: ##""overlay":{"appearance":"Dark","accent":"#ff8800"}"##)
            .replacingOccurrences(of: #""status":{"export_state":false}"#, with: #""status":{"export_state":true,"on_change":"sketchybar --trigger osxland"}"#)
            .replacingOccurrences(of: #""fade_seconds":0.13"#, with: #""fade_seconds":0.13,"corner_radius":18,"corner_length":22"#)
        let (s, problems) = try translate(json)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(s.overlayAppearance, .dark)
        XCTAssertEqual(s.overlayAccentHex, "FF8800")
        XCTAssertTrue(s.statusExportEnabled)
        XCTAssertEqual(s.statusHookCommand, "sketchybar --trigger osxland")
        XCTAssertEqual(s.focusBracketRadius, 18)
        XCTAssertEqual(s.focusBracketLength, 22)
        XCTAssertNil(s.focusBracketThickness)
    }

    func testANewerSchemaIsRefused() {
        let json = document().replacingOccurrences(of: #""schema":1"#, with: #""schema":2"#)
        XCTAssertThrowsError(try XenithConfigDocument.decode(Data(json.utf8)))
    }

    func testABadColourIsNamed() throws {
        let json = document().replacingOccurrences(of: ##""focus_color":"#000000""##, with: ##""focus_color":"black""##)
        let (s, problems) = try translate(json)
        XCTAssertNil(s.focusBracketColorHex)
        XCTAssertEqual(problems, ["focus_color: black is not a colour like #1A2B3C"])
    }

    func testBuildReportReadsDiagnosticsAndTheSummary() {
        let output = """
        {"type":"diagnostic","severity":"error","code":"XEN0001","message":"unknown field `gaps_ot` of `General`","file":"/Users/me/.config/osxland/src/main.xen","line":7,"column":20,"end_line":7,"end_column":27,"note":null,"help":"did you mean `gaps_out`?"}
        {"type":"diagnostic","severity":"error","code":"XEN0002","message":"second","file":null,"line":null,"column":null,"end_line":null,"end_column":null,"note":null,"help":null}
        {"type":"build","success":false}
        """
        let report = XenithBuildReport.parse(output)
        XCTAssertFalse(report.success)
        XCTAssertEqual(report.failureMessage,
                       "main.xen:7:20: unknown field `gaps_ot` of `General` (did you mean `gaps_out`?) (+1 more)")
        let ok = XenithBuildReport.parse(#"{"type":"build","success":true,"fresh":true,"executable":"/x/osxland"}"#)
        XCTAssertTrue(ok.success)
        XCTAssertEqual(ok.executable, "/x/osxland")
    }

    func testVersionCheck() {
        XCTAssertEqual(XenithConfigLoader.version(in: "xenith 0.4.0 (edition 2027)"), [0, 4, 0])
        XCTAssertTrue([0, 3, 9].lexicographicallyPrecedes(XenithConfigLoader.minimumVersion))
        XCTAssertFalse([0, 4, 0].lexicographicallyPrecedes(XenithConfigLoader.minimumVersion))
        XCTAssertNil(XenithConfigLoader.version(in: "garbage"))
    }

    func testOnlyConfigSourcesTriggerAReload() {
        let dir = "/Users/me/.config/osxland"
        XCTAssertTrue(XenithConfigCoordinator.matters(dir + "/src/main.xen", in: dir))
        XCTAssertTrue(XenithConfigCoordinator.matters(dir + "/xenith.toml", in: dir))
        XCTAssertTrue(XenithConfigCoordinator.matters(dir, in: dir))
        XCTAssertFalse(XenithConfigCoordinator.matters(dir + "/target/host/debug/osxland", in: dir))
        XCTAssertFalse(XenithConfigCoordinator.matters(dir + "/src/.main.xen.swp", in: dir))
        XCTAssertFalse(XenithConfigCoordinator.matters("/Users/me/.config/osxlandish/a.xen", in: dir))
    }
}
