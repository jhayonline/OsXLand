import XCTest
@testable import OsXLand

final class KeybindDecoderToleranceTests: XCTestCase {
    func testOverlayAccentRoundTrips() throws {
        let json = #"{"keybinds":[],"gapSize":8,"outerPadding":8,"enabled":true,"overlayAccentHex":"30D158"}"#
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        let reloaded = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.overlayAccentHex, "30D158")
    }

    func testABadOverlayAccentCostsOnlyThatField() throws {
        let json = #"{"keybinds":[],"gapSize":12,"outerPadding":8,"enabled":true,"overlayAccentHex":42}"#
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.gapSize, 12)
        XCTAssertNil(saved.overlayAccentHex)
    }

    func testFocusDirectionWireFormatDecodes() throws {
        let json = #"{"action":{"focusDirection":{"_0":"left"}},"keyCode":123,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .focusDirection(.left))
        XCTAssertEqual(kb.keyCode, 123)
        XCTAssertEqual(kb.modifiers, .superKey)
    }

    func testSwapDirectionWireFormatDecodes() throws {
        let json = #"{"action":{"swapDirection":{"_0":"down"}},"keyCode":125,"modifiers":3}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .swapDirection(.down))
        XCTAssertEqual(kb.modifiers, [.superKey, .shift])
    }

    func testSwitchDesktopWireFormatDecodes() throws {
        let json = #"{"action":{"switchDesktop":{"_0":3}},"keyCode":20,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .switchWorkspace(3))
    }

    func testMoveToDesktopWireFormatDecodes() throws {
        let json = #"{"action":{"moveToDesktop":{"_0":7}},"keyCode":26,"modifiers":3}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveToWorkspace(7))
    }

    func testMoveWorkspaceToMonitorWireFormatDecodes() throws {
        let json = #"{"action":{"moveWorkspaceToMonitor":{"_0":"left"}},"keyCode":123,"modifiers":9}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveWindowToMonitor(.left))
        XCTAssertEqual(kb.modifiers, [.superKey, .control])
    }

    func testToggleFloatingWireFormatDecodes() throws {
        let json = #"{"action":{"toggleFloating":{}},"keyCode":17,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .toggleFloating)
    }

    func testToggleSplitWireFormatDecodes() throws {
        let json = #"{"action":{"toggleSplit":{}},"keyCode":38,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .toggleSplit)
    }

    func testRunCommandWireFormatDecodes() throws {
        let json = #"{"action":{"runCommand":{"label":"Screenshot","command":"/usr/sbin/screencapture -i ~/Desktop/shot.png"}},"keyCode":1,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .runCommand(label: "Screenshot",
                                              command: "/usr/sbin/screencapture -i ~/Desktop/shot.png"))
        XCTAssertEqual(kb.keyCode, 1)
    }

    func testRunCommandMissingLabelDecodesAsEmpty() throws {
        let json = #"{"action":{"runCommand":{"command":"/usr/bin/true"}},"keyCode":1,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .runCommand(label: "", command: "/usr/bin/true"))
    }

    func testRunCommandMissingCommandThrows() {
        let json = #"{"action":{"runCommand":{"label":"Screenshot"}},"keyCode":1,"modifiers":1}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Keybind.self, from: Data(json.utf8)))
    }

    func testRunCommandEncodesLabelAndCommandKeys() throws {
        let kb = Keybind(keyCode: 1, modifiers: .superKey,
                         action: .runCommand(label: "Screenshot", command: "/usr/bin/true -x"))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""runCommand":{"#), "expected runCommand key in: \(s)")
        XCTAssertTrue(s.contains(#""label":"Screenshot""#), "expected label key in: \(s)")
        XCTAssertTrue(s.contains(#""command":"\/usr\/bin\/true -x""#)
                      || s.contains(#""command":"/usr/bin/true -x""#),
                      "expected command key in: \(s)")
    }

    func testRunCommandRoundTripsThroughSavedConfig() throws {
        let kb = Keybind(keyCode: 1, modifiers: [.superKey, .shift],
                         action: .runCommand(label: "", command: #"/usr/bin/true "two words""#))
        let json = """
        {"keybinds":[\(String(data: try JSONEncoder().encode(kb), encoding: .utf8)!)],
         "gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.count, 1)
        let reloaded = try JSONDecoder().decode(
            SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.keybinds.first?.action, kb.action)
        XCTAssertEqual(reloaded.keybinds.first?.keyCode, kb.keyCode)
        XCTAssertEqual(reloaded.keybinds.first?.modifiers, kb.modifiers)
    }

    func testLaunchAppWireFormatDecodes() throws {
        let json = #"{"action":{"launchApp":{"bundleID":"com.apple.Safari"}},"keyCode":11,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .launchApp(bundleID: "com.apple.Safari"))
    }

    func testCycleWorkspaceNegativeWireFormatDecodes() throws {
        let json = #"{"action":{"cycleWorkspace":{"_0":-1}},"keyCode":48,"modifiers":3}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .cycleWorkspace(-1))
    }

    func testCycleWindowFocusWireFormatDecodes() throws {
        let next = #"{"action":{"cycleWindowFocus":{"_0":1}},"keyCode":126,"modifiers":3}"#
        let previous = #"{"action":{"cycleWindowFocus":{"_0":-1}},"keyCode":125,"modifiers":3}"#
        XCTAssertEqual(try JSONDecoder().decode(Keybind.self, from: Data(next.utf8)).action,
                       .cycleWindowFocus(1))
        XCTAssertEqual(try JSONDecoder().decode(Keybind.self, from: Data(previous.utf8)).action,
                       .cycleWindowFocus(-1))
    }

    func testCycleWindowFocusOddStepKeepsItsSign() throws {
        for (step, expected) in [(3, 1), (0, 1), (-4, -1)] {
            let json = #"{"action":{"cycleWindowFocus":{"_0":\#(step)}},"keyCode":126,"modifiers":3}"#
            XCTAssertEqual(try JSONDecoder().decode(Keybind.self, from: Data(json.utf8)).action,
                           .cycleWindowFocus(expected), json)
        }
    }

    func testCycleWindowFocusRoundTripsThroughSavedConfig() throws {
        let with = #"{"keybinds":[{"action":{"cycleWindowFocus":{"_0":1}},"keyCode":126,"modifiers":3},"# +
            #"{"action":{"cycleWindowFocus":{"_0":-1}},"keyCode":125,"modifiers":3},"# +
            #"{"action":{"focusDirection":{"_0":"left"}},"keyCode":123,"modifiers":1}],"# +
            #""gapSize":8,"outerPadding":8,"enabled":true}"#
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(with.utf8))
        let reloaded = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.keybinds.map(\.action),
                       [.cycleWindowFocus(1), .cycleWindowFocus(-1), .focusDirection(.left)])

        let without = #"{"keybinds":[{"action":{"focusDirection":{"_0":"left"}},"keyCode":123,"modifiers":1}],"# +
            #""gapSize":8,"outerPadding":8,"enabled":true}"#
        let plain = try JSONDecoder().decode(SavedConfig.self, from: Data(without.utf8))
        let replain = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(plain))
        XCTAssertEqual(replain.keybinds.map(\.action), [.focusDirection(.left)])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
            .contains("cycleWindowFocus"))
    }

    func testMalformedCycleWindowFocusDropsOnlyThatBind() throws {
        let json = #"{"keybinds":[{"action":{"cycleWindowFocus":{"_0":"next"}},"keyCode":126,"modifiers":3},"# +
            #"{"action":{"focusDirection":{"_0":"left"}},"keyCode":123,"modifiers":1}],"# +
            #""gapSize":8,"outerPadding":8,"enabled":true}"#
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.map(\.action), [.focusDirection(.left)])
    }

    func testFocusMenuBarWireFormatDecodes() throws {
        let json = #"{"action":{"focusMenuBar":{}},"keyCode":50,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .focusMenuBar)
    }

    func testFocusFloatingWireFormatDecodes() throws {
        let json = #"{"action":{"focusFloating":{}},"keyCode":3,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .focusFloating)
    }

    func testMoveToNextEmptyWorkspaceWireFormatDecodes() throws {
        let json = #"{"action":{"moveToNextEmptyWorkspace":{}},"keyCode":3,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveToNextEmptyWorkspace)
        XCTAssertEqual(kb.keyCode, 3)
        XCTAssertEqual(kb.modifiers, .superKey)
    }

    func testShowKeybindsWireFormatDecodes() throws {
        let json = #"{"action":{"showKeybinds":{}},"keyCode":40,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .showKeybinds)
    }

    func testCloseWindowWireFormatDecodes() throws {
        let json = #"{"action":{"closeWindow":{}},"keyCode":13,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .closeWindow)
    }

    func testLayoutSnapshotWireFormatsDecode() throws {
        let save = #"{"action":{"saveLayout":{}},"keyCode":1,"modifiers":1}"#
        let restore = #"{"action":{"restoreLayout":{}},"keyCode":15,"modifiers":1}"#
        XCTAssertEqual(try JSONDecoder().decode(Keybind.self, from: Data(save.utf8)).action, .saveLayout)
        XCTAssertEqual(try JSONDecoder().decode(Keybind.self, from: Data(restore.utf8)).action, .restoreLayout)
    }

    func testLayoutSnapshotActionsRoundTripThroughSavedConfig() throws {
        let binds = [Keybind(keyCode: 1, modifiers: [.superKey, .control], action: .saveLayout),
                     Keybind(keyCode: 15, modifiers: [.superKey, .control], action: .restoreLayout)]
        let encoded = try binds.map { String(data: try JSONEncoder().encode($0), encoding: .utf8)! }
        XCTAssertTrue(encoded[0].contains(#""saveLayout":{}"#), encoded[0])
        XCTAssertTrue(encoded[1].contains(#""restoreLayout":{}"#), encoded[1])
        let json = """
        {"keybinds":[\(encoded.joined(separator: ","))],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        let reloaded = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.keybinds.map(\.action), [.saveLayout, .restoreLayout])
    }

    func testUnknownLayoutActionBesideKnownOnesKeepsTheRest() throws {
        let json = """
        {"keybinds":[
            {"action":{"futureLayoutThing":{}},"keyCode":1,"modifiers":1},
            {"action":{"restoreLayout":{}},"keyCode":15,"modifiers":1}
        ],"gapSize":8,"outerPadding":8,"enabled":true,"restoreLayoutOnLaunch":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.map(\.action), [.restoreLayout])
        XCTAssertEqual(saved.restoreLayoutOnLaunch, true)
    }

    func testRetileAllWireFormatDecodes() throws {
        let json = #"{"action":{"retileAll":{}},"keyCode":15,"modifiers":1}"#
        XCTAssertEqual(try JSONDecoder().decode(Keybind.self, from: Data(json.utf8)).action, .retileAll)
    }

    func testRetileAllRoundTripsThroughSavedConfig() throws {
        let bind = Keybind(keyCode: 15, modifiers: .superKey, action: .retileAll)
        let encoded = String(data: try JSONEncoder().encode(bind), encoding: .utf8)!
        XCTAssertTrue(encoded.contains(#""retileAll":{}"#), encoded)
        let json = """
        {"keybinds":[\(encoded)],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        let reloaded = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.keybinds.map(\.action), [.retileAll])
    }

    func testUnknownActionBesideRetileAllKeepsTheRest() throws {
        let json = """
        {"keybinds":[
            {"action":{"futureRetileThing":{}},"keyCode":1,"modifiers":1},
            {"action":{"retileAll":{}},"keyCode":15,"modifiers":1}
        ],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.map(\.action), [.retileAll])
    }

    func testShowWindowRulesRoundTripsThroughSavedConfig() throws {
        let bind = Keybind(keyCode: 34, modifiers: .superKey, action: .showWindowRules)
        let encoded = String(data: try JSONEncoder().encode(bind), encoding: .utf8)!
        XCTAssertTrue(encoded.contains(#""showWindowRules":{}"#), encoded)
        let json = """
        {"keybinds":[\(encoded)],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        let reloaded = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.keybinds.map(\.action), [.showWindowRules])
    }

    func testAnUnknownBindBesideShowWindowRulesKeepsTheRest() throws {
        let json = """
        {"keybinds":[
            {"action":{"futureRuleThing":{}},"keyCode":1,"modifiers":1},
            {"action":{"showWindowRules":{}},"keyCode":34,"modifiers":1}
        ],"gapSize":8,"outerPadding":8,"enabled":true,
        "floatingRules":[{"bundleID":"us.zoom.xos","action":"float","match":{"titleIs":"Zoom Meeting"}}]}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.map(\.action), [.showWindowRules])
        XCTAssertEqual(saved.floatingRules?.count, 1)
    }

    func testTheDroppedRuleActionsDecodeAsUnknown() throws {
        let json = """
        {"keybinds":[
            {"action":{"floatWindowsLikeThis":{}},"keyCode":2,"modifiers":1},
            {"action":{"forgetWindowRule":{}},"keyCode":3,"modifiers":1},
            {"action":{"retileAll":{}},"keyCode":15,"modifiers":1}
        ],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.map(\.action), [.retileAll])
    }

    func testSuperIIsAddedOnlyWhenTheChordIsFree() {
        let free = UserConfig.mergeNewDefaults(saved: [Keybind(keyCode: 15, modifiers: .superKey, action: .retileAll)])
        XCTAssertTrue(free.contains(Keybind(keyCode: 34, modifiers: .superKey, action: .showWindowRules)))

        let mine = Keybind(keyCode: 34, modifiers: .superKey, action: .launchApp(bundleID: "com.example.app"))
        let taken = UserConfig.mergeNewDefaults(saved: [mine])
        XCTAssertTrue(taken.contains(mine))
        XCTAssertFalse(taken.contains { $0.action == .showWindowRules }, "never onto a chord the user bound")
        XCTAssertEqual(taken.filter { $0.keyCode == 34 && $0.modifiers == .superKey }.count, 1)
    }

    func testMoveToWorkspaceAndFollowWireFormatDecodes() throws {
        let json = #"{"action":{"moveToWorkspaceAndFollow":{"_0":10}},"keyCode":29,"modifiers":11}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveToWorkspaceAndFollow(10))
        XCTAssertEqual(kb.keyCode, 29)
        XCTAssertEqual(kb.modifiers, [.superKey, .control, .shift])
    }

    func testMoveToWorkspaceAndFollowEncodesUnderItsOwnKey() throws {
        let kb = Keybind(keyCode: 20, modifiers: [.superKey, .control, .shift],
                         action: .moveToWorkspaceAndFollow(3))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""moveToWorkspaceAndFollow":{"_0":3}"#), s)
        XCTAssertFalse(s.contains("moveToDesktop"), s)

        let json = #"{"keybinds":[\#(s)],"gapSize":8,"outerPadding":8,"enabled":true}"#
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        let reloaded = try JSONDecoder().decode(SavedConfig.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(reloaded.keybinds, [kb])
    }

    func testUnknownOrBrokenFollowBindBesideKnownOnesKeepsTheRest() throws {
        let json = """
        {"keybinds":[
            {"action":{"moveToDesktop":{"_0":3}},"keyCode":20,"modifiers":3},
            {"action":{"moveToWorkspaceAndFollowLater":{"_0":3}},"keyCode":21,"modifiers":11},
            {"action":{"moveToWorkspaceAndFollow":{}},"keyCode":23,"modifiers":11},
            {"action":{"moveToWorkspaceAndFollow":{"_0":3}},"keyCode":20,"modifiers":11}
        ],"gapSize":14,"outerPadding":6,"enabled":true,"focusFollowsMouse":false,
          "excludedBundleIDs":["com.apple.FaceTime"]}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.map(\.action), [.moveToWorkspace(3), .moveToWorkspaceAndFollow(3)])
        XCTAssertEqual(saved.gapSize, 14)
        XCTAssertEqual(saved.outerPadding, 6)
        XCTAssertEqual(saved.focusFollowsMouse, false)
        XCTAssertEqual(saved.excludedBundleIDs, ["com.apple.FaceTime"])
    }

    func testMalformedFocusDirectionFallsBack() throws {
        let json = #"{"action":{"focusDirection":{"_0":"diagonal"}},"keyCode":123,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .focusDirection(.right))
    }

    func testEmptyFocusDirectionFallsBack() throws {
        let json = #"{"action":{"focusDirection":{"_0":""}},"keyCode":123,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .focusDirection(.right))
    }

    func testMalformedSwapDirectionFallsBack() throws {
        let json = #"{"action":{"swapDirection":{"_0":"NORTH"}},"keyCode":126,"modifiers":3}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .swapDirection(.right))
    }

    func testMalformedMoveWorkspaceDirectionFallsBack() throws {
        let json = #"{"action":{"moveWorkspaceToMonitor":{"_0":"sideways"}},"keyCode":123,"modifiers":9}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveWindowToMonitor(.right))
    }

    func testMixedActionShapesInArrayDecode() throws {
        let json = """
        [
            {"action":{"focusDirection":{"_0":"down"}},"keyCode":125,"modifiers":1},
            {"action":{"toggleFloating":{}},"keyCode":17,"modifiers":1},
            {"action":{"cycleWorkspace":{"_0":-1}},"keyCode":48,"modifiers":3},
            {"action":{"launchApp":{"bundleID":"com.apple.Terminal"}},"keyCode":36,"modifiers":1},
            {"action":{"cycleWindowFocus":{"_0":-1}},"keyCode":125,"modifiers":3}
        ]
        """
        let kbs = try JSONDecoder().decode([Keybind].self, from: Data(json.utf8))
        XCTAssertEqual(kbs.count, 5)
        XCTAssertEqual(kbs[4].action, .cycleWindowFocus(-1))
        XCTAssertEqual(kbs[0].action, .focusDirection(.down))
        XCTAssertEqual(kbs[1].action, .toggleFloating)
        XCTAssertEqual(kbs[2].action, .cycleWorkspace(-1))
        XCTAssertEqual(kbs[3].action, .launchApp(bundleID: "com.apple.Terminal"))
    }

    func testEncoderProducesSwitchDesktopKey() throws {
        let kb = Keybind(keyCode: 18, modifiers: .superKey, action: .switchWorkspace(1))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""switchDesktop":{"_0":1}"#),
                      "expected switchDesktop key in encoded JSON: \(s)")
    }

    func testEncoderProducesMoveToDesktopKey() throws {
        let kb = Keybind(keyCode: 18, modifiers: [.superKey, .shift], action: .moveToWorkspace(2))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""moveToDesktop":{"_0":2}"#),
                      "expected moveToDesktop key in encoded JSON: \(s)")
    }

    func testEncoderProducesFocusDirectionKey() throws {
        let kb = Keybind(keyCode: 123, modifiers: .superKey, action: .focusDirection(.left))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""focusDirection":{"_0":"left"}"#),
                      "expected focusDirection key in encoded JSON: \(s)")
    }

    func testEncoderProducesEmptyObjectForUnitCases() throws {
        let kb = Keybind(keyCode: 17, modifiers: .superKey, action: .toggleFloating)
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""toggleFloating":{}"#),
                      "expected toggleFloating:{} in encoded JSON: \(s)")
    }

    func testEncoderProducesMoveToNextEmptyWorkspaceKey() throws {
        let kb = Keybind(keyCode: 3, modifiers: .superKey, action: .moveToNextEmptyWorkspace)
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""moveToNextEmptyWorkspace":{}"#),
                      "expected moveToNextEmptyWorkspace:{} in encoded JSON: \(s)")
    }

    func testAllDefaultKeybindsRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for kb in Keybind.defaults {
            let data = try encoder.encode(kb)
            let decoded = try decoder.decode(Keybind.self, from: data)
            XCTAssertEqual(decoded.keyCode, kb.keyCode)
            XCTAssertEqual(decoded.modifiers, kb.modifiers)
            XCTAssertEqual(decoded.action, kb.action)
        }
    }

    func testSwitchWorkspaceAliasDecodesAsSwitchDesktop() throws {
        let json = #"{"action":{"switchWorkspace":{"_0":4}},"keyCode":21,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .switchWorkspace(4))
    }

    func testMoveToWorkspaceAliasDecodesAsMoveToDesktop() throws {
        let json = #"{"action":{"moveToWorkspace":{"_0":5}},"keyCode":23,"modifiers":3}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveToWorkspace(5))
    }

    func testMoveWindowToMonitorAliasDecodes() throws {
        let json = #"{"action":{"moveWindowToMonitor":{"_0":"right"}},"keyCode":124,"modifiers":9}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        XCTAssertEqual(kb.action, .moveWindowToMonitor(.right))
    }

    func testEncoderProducesMoveWorkspaceToMonitorKey() throws {
        let kb = Keybind(keyCode: 124, modifiers: [.superKey, .control], action: .moveWindowToMonitor(.right))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""moveWorkspaceToMonitor":{"_0":"right"}"#),
                      "expected moveWorkspaceToMonitor key in encoded JSON: \(s)")
    }

    func testEncoderDoesNotEmitWorkspaceAliases() throws {
        let json = #"{"action":{"switchWorkspace":{"_0":4}},"keyCode":21,"modifiers":1}"#
        let kb = try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        let s = String(data: try JSONEncoder().encode(kb), encoding: .utf8)!
        XCTAssertTrue(s.contains(#""switchDesktop":{"_0":4}"#),
                      "expected canonical switchDesktop key, got: \(s)")
        XCTAssertFalse(s.contains("switchWorkspace"),
                       "encoder must not emit alias keys")
    }

    func testUnknownActionKeyThrows() throws {
        let json = #"{"action":{"deletEverything":{"_0":42}},"keyCode":99,"modifiers":1}"#
        XCTAssertThrowsError(
            try JSONDecoder().decode(Keybind.self, from: Data(json.utf8))
        )
    }

    func testSavedConfigSkipsUnknownActionKeybind() throws {
        let json = """
        {"keybinds":[
            {"action":{"deletEverything":{"_0":42}},"keyCode":99,"modifiers":1},
            {"action":{"focusDirection":{"_0":"left"}},"keyCode":123,"modifiers":1}
        ],"gapSize":22,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.count, 1)
        XCTAssertEqual(saved.keybinds.first?.action, .focusDirection(.left))
        XCTAssertEqual(saved.keybinds.first?.keyCode, 123)
        XCTAssertEqual(saved.gapSize, 22)
        XCTAssertEqual(saved.outerPadding, 8)
        XCTAssertEqual(saved.enabled, true)
    }

    func testSavedConfigWithEveryKeybindBadKeepsOtherFields() throws {
        let json = """
        {"keybinds":[
            {"action":{"deletEverything":{"_0":42}},"keyCode":99,"modifiers":1},
            {"action":{"summonKraken":{}},"keyCode":98,"modifiers":1}
        ],"gapSize":22,"outerPadding":4,"enabled":true,
          "excludedBundleIDs":["com.apple.FaceTime"],
          "focusBorderColorHex":"FF00FF","dimIntensity":0.5}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertTrue(saved.keybinds.isEmpty)
        XCTAssertEqual(saved.gapSize, 22)
        XCTAssertEqual(saved.outerPadding, 4)
        XCTAssertEqual(saved.excludedBundleIDs, ["com.apple.FaceTime"])
        XCTAssertEqual(saved.focusBorderColorHex, "FF00FF")
        XCTAssertEqual(saved.dimIntensity, 0.5)
    }

    func testSavedConfigSkipsMalformedKeybindElements() throws {
        let json = """
        {"keybinds":[
            42,
            "nonsense",
            null,
            {"action":{"toggleFloating":{}}},
            {"action":{"toggleSplit":{}},"keyCode":38,"modifiers":1}
        ],"gapSize":6,"outerPadding":8,"enabled":false}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertEqual(saved.keybinds.count, 1)
        XCTAssertEqual(saved.keybinds.first?.action, .toggleSplit)
        XCTAssertEqual(saved.gapSize, 6)
        XCTAssertEqual(saved.enabled, false)
    }

    func testSavedConfigKeepsEveryGoodKeybind() throws {
        let saved = SavedConfig(
            version: nil, keybinds: Keybind.defaults,
            gapSize: 8, outerPadding: 8, enabled: true,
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
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(SavedConfig.self, from: data)
        XCTAssertEqual(decoded.keybinds.count, Keybind.defaults.count)
        XCTAssertEqual(decoded.keybinds.map(\.action), Keybind.defaults.map(\.action))
    }

    func testRawValueObjectModifiersAreDropped() throws {
        let documented = #"{ "keyCode": 123, "modifiers": { "rawValue": 1 }, "action": { "focusDirection": { "_0": "left" } } }"#
        XCTAssertThrowsError(try JSONDecoder().decode(Keybind.self, from: Data(documented.utf8)))

        let json = """
        {"keybinds":[\(documented)],"gapSize":8,"outerPadding":8,"enabled":true}
        """
        let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
        XCTAssertTrue(saved.keybinds.isEmpty)
    }

    func testDocumentedJSONExamplesDecode() throws {
        let doc = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/keybinds-and-actions.md")
        let text = try String(contentsOf: doc, encoding: .utf8)

        var examples: [String] = []
        var inJSONBlock = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inJSONBlock = !inJSONBlock && trimmed == "```json"
                continue
            }
            if inJSONBlock && !trimmed.isEmpty { examples.append(trimmed) }
        }
        XCTAssertGreaterThanOrEqual(examples.count, 8, "found only \(examples.count) examples")

        for example in examples {
            if example.contains(#""keyCode""#) {
                let kb = try JSONDecoder().decode(Keybind.self, from: Data(example.utf8))
                let json = """
                {"keybinds":[\(example)],"gapSize":8,"outerPadding":8,"enabled":true}
                """
                let saved = try JSONDecoder().decode(SavedConfig.self, from: Data(json.utf8))
                XCTAssertEqual(saved.keybinds, [kb], example)
            } else {
                XCTAssertNoThrow(try JSONDecoder().decode(Action.self, from: Data(example.utf8)), example)
            }
        }
    }

    func testSavedConfigEncodedKeySetUnchanged() throws {
        let saved = SavedConfig(
            version: nil,
            keybinds: [Keybind(keyCode: 18, modifiers: .superKey, action: .switchWorkspace(1))],
            gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: true, superKey: .capsLock,
            excludedBundleIDs: ["com.apple.FaceTime"],
            showMenuBarIndicator: true,
            maxSplitsPerMonitor: ["Display A": 4], disabledMonitors: ["Display B"],
            showFocusBorder: true,
            focusBorderColorHex: "007AFF", floatingBorderColorHex: "FF9500",
            focusBracketStyle: .rounded, focusBracketColorHex: "FFFFFF",
            focusBracketRadius: 14,
            focusBracketThickness: 3,
            dimInactiveWindows: true, dimIntensity: 0.5,
            mouseHoverPollHz: 30, chromeFadeDurationSec: 0.15,
            windowCornerRadius: 13,
            scratchpadTileByDefault: true, scratchpadRegionInset: 0.03)
        let data = try JSONEncoder().encode(saved)
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(Set(object.keys), [
            "keybinds", "gapSize", "outerPadding", "enabled",
            "focusFollowsMouse", "hyprKey", "excludedBundleIDs", "showMenuBarIndicator",
            "maxSplitsPerMonitor", "disabledMonitors",
            "showFocusBorder", "focusBorderColorHex", "floatingBorderColorHex",
            "focusBracketStyle", "focusBracketColorHex",
            "focusBracketRadius", "focusBracketThickness",
            "dimInactiveWindows", "dimIntensity", "mouseHoverPollHz",
            "chromeFadeDurationSec", "windowCornerRadius",
            "scratchpadTileByDefault", "scratchpadRegionInset",
        ], "encoded key set changed; version stays omitted while it is nil")
    }

    func testSavedConfigEncodeDecodeEncodeIsByteStable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let saved = SavedConfig(
            version: nil,
            keybinds: [Keybind(keyCode: 18, modifiers: .superKey, action: .switchWorkspace(1)),
                       Keybind(keyCode: 17, modifiers: .superKey, action: .toggleFloating)],
            gapSize: 8, outerPadding: 8, enabled: true,
            focusFollowsMouse: true, superKey: .capsLock,
            excludedBundleIDs: ["com.apple.FaceTime"],
            showMenuBarIndicator: true,
            maxSplitsPerMonitor: nil, disabledMonitors: nil,
            showFocusBorder: true,
            focusBorderColorHex: "007AFF", floatingBorderColorHex: nil,
            focusBracketStyle: .rounded, focusBracketColorHex: nil,
            focusBracketRadius: nil,
            focusBracketThickness: nil,
            dimInactiveWindows: true, dimIntensity: 0.5,
            mouseHoverPollHz: 30, chromeFadeDurationSec: 0.15,
            windowCornerRadius: 13,
            scratchpadTileByDefault: true, scratchpadRegionInset: 0.03)
        let first = try encoder.encode(saved)
        let decoded = try JSONDecoder().decode(SavedConfig.self, from: first)
        let second = try encoder.encode(decoded)
        XCTAssertEqual(first, second,
                       "re-encoding a decoded config must be byte-equal: \(String(data: first, encoding: .utf8)!)")
    }
}
