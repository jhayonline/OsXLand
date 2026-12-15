import XCTest
import AppKit
@testable import OsXLand

final class DimmingOverlayTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.environment["OSXLAND_HEADLESS_TESTS"] == "1" {
            throw XCTSkip("hostless run excludes tests that create AppKit panels")
        }
        guard !NSScreen.screens.isEmpty else {
            throw XCTSkip("no NSScreen available — dimming tests require a display")
        }
    }

    private func makeOverlay() -> DimmingOverlay {
        let overlay = DimmingOverlay()
        overlay.enabled = true
        overlay.intensity = 0.25
        overlay.primaryScreenHeight = NSScreen.screens.first?.frame.height ?? 1080
        return overlay
    }

    private func cgRectOnPrimary(x: CGFloat, y: CGFloat, w: CGFloat = 200, h: CGFloat = 200) -> CGRect {
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var screens: [NSScreen] { NSScreen.screens }

    func testHideImmediatelyRemovesPanelsAndUpdateBringsThemBack() throws {
        let overlay = makeOverlay()
        let rect = cgRectOnPrimary(x: 10, y: 10)
        overlay.update(focusedID: 1, tiledRects: [1: rect, 2: rect], floatingRects: [:], screens: screens)
        XCTAssertFalse(overlay.visiblePanels.isEmpty)

        overlay.hideImmediately()
        XCTAssertTrue(overlay.visiblePanels.isEmpty, "no fade: the panels are gone at once")

        overlay.update(focusedID: 1, tiledRects: [1: rect, 2: rect], floatingRects: [:], screens: screens)
        XCTAssertFalse(overlay.visiblePanels.isEmpty)
        overlay.hideImmediately()
    }

    func testEnableFromOffSetsCorrectTargets() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2, c: CGWindowID = 3
        overlay.update(
            focusedID: b,
            tiledRects: [
                a: cgRectOnPrimary(x: 100, y: 100),
                b: cgRectOnPrimary(x: 400, y: 100),
                c: cgRectOnPrimary(x: 700, y: 100),
            ],
            floatingRects: [:],
            screens: screens
        )
        let s = overlay.currentStates()
        XCTAssertEqual(s[a]?.target, 1, "non-focused window should target dim=1")
        XCTAssertEqual(s[b]?.target, 0, "focused window should target dim=0")
        XCTAssertEqual(s[c]?.target, 1, "non-focused window should target dim=1")
    }

    func testFocusTraversalFadesParallel() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
        ]
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        XCTAssertEqual(overlay.currentStates()[a]?.target, 0)
        XCTAssertEqual(overlay.currentStates()[b]?.target, 1)

        overlay.update(focusedID: b, tiledRects: tiles, floatingRects: [:], screens: screens)
        XCTAssertEqual(overlay.currentStates()[a]?.target, 1, "A: lost focus → dim=1")
        XCTAssertEqual(overlay.currentStates()[b]?.target, 0, "B: gained focus → dim=0")
    }

    func testIdempotentUpdateDoesNotFlipTargets() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
        ]
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        let before = overlay.currentStates()
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        let after = overlay.currentStates()
        XCTAssertEqual(before[a]?.target, after[a]?.target)
        XCTAssertEqual(before[b]?.target, after[b]?.target)
    }

    func testHideAllSetsAllTargetsToZero() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
        ]
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        overlay.hideAll()
        let s = overlay.currentStates()
        XCTAssertEqual(s[a]?.target, 0, "after hideAll, A target should be 0")
        XCTAssertEqual(s[b]?.target, 0, "after hideAll, B target should be 0")
    }

    func testSwitchDropsTheOutgoingDimAtOnceAndACloseStillFades() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2, c: CGWindowID = 3
        let tiles: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
            c: cgRectOnPrimary(x: 700, y: 100),
        ]
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        XCTAssertEqual(overlay.attachedLayerCount(), 3)

        overlay.beginInstantSwitch(incoming: [], outgoing: [b])
        overlay.update(focusedID: a, tiledRects: tiles.filter { $0.key == a },
                       floatingRects: [:], screens: screens)
        overlay.endInstantSwitch()
        XCTAssertNil(overlay.currentStates()[b])
        XCTAssertEqual(overlay.attachedLayerCount(), 2,
                       "B's layer is gone at once; C, which closed, is still fading out")
        XCTAssertEqual(overlay.currentStates()[a]?.target, 0, "the rest is left alone")
        overlay.hideImmediately()
    }

    func testSwitchFadesTheIncomingDimInUnderItsOwnFocus() {
        let overlay = makeOverlay()
        let old: CGWindowID = 9, a: CGWindowID = 1, b: CGWindowID = 2
        let rects: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
        ]
        overlay.beginInstantSwitch(incoming: [a, b], outgoing: [])
        overlay.update(focusedID: old, tiledRects: rects, floatingRects: [:], screens: screens)
        XCTAssertNil(overlay.currentStates()[a], "under the old focus the incoming windows wait")
        XCTAssertNil(overlay.currentStates()[b])

        overlay.update(focusedID: a, tiledRects: rects, floatingRects: [:], screens: screens)
        overlay.endInstantSwitch()
        XCTAssertEqual(overlay.animationKeys(for: a), [], "the focused window is never dimmed")
        XCTAssertEqual(overlay.currentStates()[a]?.target, 0)
        XCTAssertEqual(overlay.animationKeys(for: b)?.contains("fade"), true, "B's dim fades in")
        XCTAssertEqual(overlay.currentStates()[b]?.target, 1)
        overlay.hideImmediately()
    }

    func testReenableAfterHideRestoresTargets() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
        ]
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        overlay.hideAll()
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        let s = overlay.currentStates()
        XCTAssertEqual(s[a]?.target, 0)
        XCTAssertEqual(s[b]?.target, 1)
    }

    func testNewWindowGetsTargetFromFocus() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1
        overlay.update(
            focusedID: a,
            tiledRects: [a: cgRectOnPrimary(x: 100, y: 100)],
            floatingRects: [:],
            screens: screens
        )
        let b: CGWindowID = 2
        overlay.update(
            focusedID: a,
            tiledRects: [
                a: cgRectOnPrimary(x: 100, y: 100),
                b: cgRectOnPrimary(x: 400, y: 100),
            ],
            floatingRects: [:],
            screens: screens
        )
        let s = overlay.currentStates()
        XCTAssertEqual(s[a]?.target, 0)
        XCTAssertEqual(s[b]?.target, 1)
        XCTAssertEqual(s[b]?.model, 1, "new non-focused layer ramps from 0 to 1 — model is the target")
    }

    func testWindowLeavingScreenIsDroppedFromState() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2
        overlay.update(
            focusedID: a,
            tiledRects: [
                a: cgRectOnPrimary(x: 100, y: 100),
                b: cgRectOnPrimary(x: 400, y: 100),
            ],
            floatingRects: [:],
            screens: screens
        )
        XCTAssertNotNil(overlay.currentStates()[b])
        overlay.update(
            focusedID: a,
            tiledRects: [a: cgRectOnPrimary(x: 100, y: 100)],
            floatingRects: [:],
            screens: screens
        )
        XCTAssertNil(overlay.currentStates()[b], "removed window should not appear in current states")
    }

    func testFocusToZeroHidesEverything() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1, b: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            a: cgRectOnPrimary(x: 100, y: 100),
            b: cgRectOnPrimary(x: 400, y: 100),
        ]
        overlay.update(focusedID: a, tiledRects: tiles, floatingRects: [:], screens: screens)
        overlay.update(focusedID: 0, tiledRects: tiles, floatingRects: [:], screens: screens)
        let s = overlay.currentStates()
        XCTAssertEqual(s[a]?.target, 0)
        XCTAssertEqual(s[b]?.target, 0)
    }

    func testDisabledFlagShortCircuits() {
        let overlay = makeOverlay()
        overlay.enabled = false
        let a: CGWindowID = 1
        overlay.update(
            focusedID: a,
            tiledRects: [a: cgRectOnPrimary(x: 100, y: 100)],
            floatingRects: [:],
            screens: screens
        )
        XCTAssertTrue(overlay.currentStates().isEmpty)
    }

    func testDragOverrideRestampsPathWithoutChangingTargets() {
        let overlay = makeOverlay()
        let tileA: CGWindowID = 1, tileB: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            tileA: cgRectOnPrimary(x: 0, y: 0, w: 400, h: 400),
            tileB: cgRectOnPrimary(x: 400, y: 0, w: 400, h: 400),
        ]
        overlay.update(focusedID: tileA, tiledRects: tiles, floatingRects: [:], screens: screens)
        let targetsBefore = overlay.currentStates()
        let bPathBefore = overlay.currentPathBounds()[tileB]
        XCTAssertNotNil(bPathBefore)

        let floater = CGRect(x: 500, y: 100, width: 100, height: 100)
        overlay.setDragOverride(id: 99, rect: floater)

        XCTAssertEqual(overlay.currentDragOverride()?.id, 99)
        XCTAssertEqual(overlay.currentDragOverride()?.rect, floater)
        let targetsAfter = overlay.currentStates()
        XCTAssertEqual(targetsBefore[tileA]?.target, targetsAfter[tileA]?.target, "focused target unchanged")
        XCTAssertEqual(targetsBefore[tileB]?.target, targetsAfter[tileB]?.target, "dimmed target unchanged")
        XCTAssertNotNil(overlay.currentPathBounds()[tileB])
    }

    func testFullUpdateHonorsOverrideMergeSemantics() {
        let overlay = makeOverlay()
        let tileA: CGWindowID = 1, tileB: CGWindowID = 2
        let tiles: [CGWindowID: CGRect] = [
            tileA: cgRectOnPrimary(x: 0, y: 0, w: 400, h: 400),
            tileB: cgRectOnPrimary(x: 400, y: 0, w: 400, h: 400),
        ]
        let floaterID: CGWindowID = 99
        let stale = CGRect(x: 420, y: 20, width: 100, height: 100)
        overlay.update(focusedID: tileA, tiledRects: tiles,
                       floatingRects: [floaterID: stale], screens: screens)

        let live = CGRect(x: 600, y: 200, width: 100, height: 100)
        overlay.setDragOverride(id: floaterID, rect: live)
        XCTAssertEqual(overlay.currentDragOverride()?.rect, live)

        overlay.update(focusedID: tileA, tiledRects: tiles,
                       floatingRects: [floaterID: stale], screens: screens)
        XCTAssertEqual(overlay.currentDragOverride()?.rect, live, "override survives a full update")

        let liveLocalY = overlay.primaryScreenHeight - live.origin.y - live.height
        let liveLocal = NSRect(x: live.origin.x, y: liveLocalY, width: live.width, height: live.height)
        let bPath = overlay.currentPath(for: tileB)
        XCTAssertNotNil(bPath)
        XCTAssertFalse(bPath!.contains(CGPoint(x: liveLocal.midX, y: liveLocal.midY), using: .winding),
                       "B's dim path must NOT cover the live floater center (it's carved out)")

        overlay.clearDragOverride()
        XCTAssertNil(overlay.currentDragOverride())
    }

    func testPanelLevelAppliesAndFlipsOnReusedPanels() {
        let overlay = makeOverlay()
        let a: CGWindowID = 1
        let floatingMinus1 = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)

        overlay.panelLevel = .normal
        overlay.update(
            focusedID: a,
            tiledRects: [a: cgRectOnPrimary(x: 100, y: 100)],
            floatingRects: [:],
            screens: screens
        )
        let scrimLevels = overlay.currentPanelLevels()
        XCTAssertFalse(scrimLevels.isEmpty)
        for (_, level) in scrimLevels {
            XCTAssertEqual(level, .normal, "scrim mode should put every panel at .normal")
        }

        overlay.panelLevel = floatingMinus1
        overlay.update(
            focusedID: a,
            tiledRects: [a: cgRectOnPrimary(x: 100, y: 100)],
            floatingRects: [:],
            screens: screens
        )
        let normalLevels = overlay.currentPanelLevels()
        XCTAssertEqual(normalLevels.keys.sorted(), scrimLevels.keys.sorted(),
                       "same panels reused across the mode switch")
        for (_, level) in normalLevels {
            XCTAssertEqual(level, floatingMinus1, "normal mode should put every panel at floating-1")
        }
    }
}
