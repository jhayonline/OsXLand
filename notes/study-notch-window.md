# Study notes: the notch window and geometry layer

> **Provenance.** Clean-room study notes, made 2026-12-15. An agent read DynamicNotch's source
> (GPLv3, https://github.com/jackson-storm/DynamicNotch) and wrote these notes in prose only:
> no code, and none of DynamicNotch's own type, function or file names. OsXLand's
> implementation is written from these notes, without its authors having DynamicNotch's source
> open. Apple API names (public and private) and numbers are facts and appear as such. Items
> marked "uncertain" were not verified.

## Summary

- **One window, never resized.** A borderless, non-activating NSPanel with a fixed 1000×1000 pt
  canvas, centred horizontally on the chosen screen, top edge 1 pt above the screen top. The
  black notch/pill is a vector shape in an NSHostingView; every size change is a SwiftUI frame or
  shape animation inside the fixed window.
- **Staying on top uses SkyLight.** Nominal level `NSWindow.Level.mainMenu + 3` (27). What keeps
  it above fullscreen apps and system UI: a private SkyLight space with absolute level
  Int32.max that the window is moved into. Lock-screen overlays use two more spaces at 400/401.
- **Notchless screens get a floating pill.** Notchless means `NSScreen.safeAreaInsets.top == 0`.
  Notch size comes from `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`.
- **Content model:** a priority-sorted stack of long-lived activities plus one slot for a
  temporary alert, which pre-empts. A serial queue runs each change as "animate out, wait
  0.3 s, animate in".
- **Interaction:** expand on hover (default), click, or 0.22 s press-and-hold; collapse on
  outside click or when the pointer leaves; trackpad swipes via scrollWheel monitors; rubber-band
  feedback; haptics via NSHapticFeedbackManager.
- **Window constrainer** (separate): on a notchless display showing the pill, it uses
  Accessibility and a HID event tap to stop other windows going under the pill, plus a
  drag-to-top snap gesture with a preview panel. A tiling WM can do this far more simply.

## Notch detection & displays

**Measuring a screen**
- Has a notch: `safeAreaInsets.top != 0`.
- Notch size (macOS 12+): width = `frame.width` − width of `auxiliaryTopLeftArea` − width of
  `auxiliaryTopRightArea`; height = height of `auxiliaryTopLeftArea`. Missing areas or width ≤ 0
  mean "no notch size".
- Menu bar height: on notched Macs the aux-area height is effectively it; otherwise
  `frame.maxY − visibleFrame.maxY`.
- Display IDs: CGDirectDisplayID from `deviceDescription["NSScreenNumber"]`; stable UUID from
  `CGDisplayCreateUUIDFromDisplayID` + `CFUUIDCreateString` (uppercased, persisted); built-in via
  `CGDisplayIsBuiltin`.

**Resting size**
- scale = max(0.35, screenWidth / 1440); width scale damped above 1: 1 + (scale − 1) × 0.35.
- User trims: width −5…+5 (plus a constant +2), height −1…+1.
- Notched: width = notchWidth + 14 × widthScale + trim; height = notchHeight + trim.
- No notch size: 190 × widthScale (notch mode) or 90 × widthScale (pill mode), 26 pt tall.
  Pill mode then × 0.85 width, +5 pt height.

**Display choice:** main (`CGMainDisplayID`), built-in, or a specific UUID (with optional
fallback to main, then first). No screen → window ordered out. Settings list: main first, then
built-in, then by position, then name; a missing chosen display shows as "unavailable".

**Notchless displays:** no fake notch. A floating rounded pill drawn 8 pt below the screen top.
A permanently black base-size pill is layered on top, apparently imitating a camera "hole"
(uncertain).

**Reacting to changes:** re-measure, re-centre without animation and `orderFrontRegardless` on
`NSApplication.didChangeScreenParametersNotification`,
`NSWorkspace.activeSpaceDidChangeNotification`, `didActivateApplicationNotification`, and
preference changes. No explicit sleep/wake handling for the main window.

**Fullscreen detection (private):** `CGSCopyManagedDisplaySpaces` (fallback
`SLSCopyManagedDisplaySpaces`) on the main connection; find the entry whose "Display Identifier"
matches the screen UUID (or "Main" when "Displays have separate Spaces" is off); "Current
Space" → "type" == 4 means fullscreen.

## The window

- NSPanel, style `[.borderless, .nonactivatingPanel]`, buffered, defer false. `isFloatingPanel`,
  not opaque, clear background, no shadow (drawn in SwiftUI), `hidesOnDeactivate` false, not
  movable, `animationBehavior .none`, `acceptsMouseMovedEvents`.
- Key status hack: claims `canBecomeKey`/`canBecomeMain` and also `isKeyWindow`/`isMainWindow`
  are always true, apparently so SwiftUI controls look active without activating the app. The
  hosting view accepts first mouse.
- Collection behaviour `[.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`.
  No special Stage Manager / Mission Control handling.
- Clicks through the transparent area: no explicit hit-testing; relies on WindowServer's
  alpha-based click-through (inferred, uncertain). Shadows and blur halos can catch clicks.
- Fullscreen: long-lived activities hidden in fullscreen (default), alerts (HUDs) still shown.
  On notchless screens the empty pill is hidden, window ordered out after a 0.35 s debounce.

**Lock screen:** lock detected via distributed notifications `com.apple.screenIsLocked` /
`com.apple.screenIsUnlocked`, plus `NSWorkspace.sessionDidResignActiveNotification` /
`sessionDidBecomeActiveNotification`; 0.82 s delay after unlock. On lock the main window is
ordered out and a mirror overlay panel is shown at `CGShieldingWindowLevel() + 1` in the
level-401 space. Other lock-screen panels use `CGShieldingWindowLevel()` and the level-400
space.

**SkyLight functions** (dlopen `/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight`, dlsym):
- `SLSMainConnectionID`
- `SLSSpaceCreate(connection, 1, 0)` (argument meaning uncertain)
- `SLSSpaceSetAbsoluteLevel(connection, space, level)`
- `SLSShowSpaces(connection, [space])`
- `SLSSpaceAddWindowsAndRemoveFromSpaces(connection, space, [windowNumber], 7)` (7 is an
  undocumented flags mask)
- Spaces are created once and never destroyed; failures are silent.

Risks: signatures can change with any macOS update; Int32.max sits above nearly everything
(possibly system alerts, capture UI, screensaver); the custom space seems to break drag-and-drop
registration (re-registered at 0.2, 0.6 and 1.0 s, and after unlock).

## Interaction

- **Hover:** SwiftUI hover on the shape. Haptic `.levelChange` on entry if expandable. Hover
  mode scales up (ease-out ≤ 0.25 s) and expands after a 0.22 s dwell; expand plays `.alignment`.
- **Press/click:** zero-distance drag gesture alongside the shape's own. Press scale 1.08 (notch)
  / 1.14 (pill), ease-in-out 0.22 s. Tap tolerance 8 pt. Modes: click, 0.22 s hold, 0.22 s hover
  dwell. A non-expanding tap runs the content's "open app" action. Right-click: context menu.
- **Outside-click collapse:** while expanded only, local + global `NSEvent` monitors for left,
  right and other mouse-down. Ignore clicks inside the current shape rect grown by 12 pt
  horizontally and 8 pt vertically; 0.15 s grace after expanding.
- **Hover-leave collapse:** after ≥ 0.5 s expanded, check `NSEvent.mouseLocation` against the
  same rect.
- **Trackpad swipes:** local + global `.scrollWheel` monitors, accepting events with precise
  deltas, a non-empty `phase` and empty `momentumPhase`; must begin inside the shape (+4 pt up);
  corrected for `isDirectionInvertedFromDevice`. Threshold 60 pt, dead zone 2 pt, one trigger per
  gesture. Up = dismiss, down = restore last dismissed, horizontal inward = dismiss, outward =
  restore. Suppressed over scrollable content.
- **Mouse drags:** local monitors only, threshold 60 pt, dead zone 3 pt, decided on mouse-up.
- **Rubber band:** progress eased as 1.5p / (0.5 + p). Compact width shrinks by 18% (28–44 pt);
  expanded height by 16% (12–28 pt). Outward grows width 9% (≥ 14 pt) or height 8% (6–14 pt) on
  a decelerating curve. Content blurs ≤ 10 pt and dims ≤ 20%. Reset spring 0.42.
- **Drag-and-drop:** an AppKit drop view over the shape (hit-test returns nil for normal events,
  so it only takes part in dragging); window registers file URL, URL and data types. On drag
  entry a high-priority activity grows the surface into drop zones (36 pt side inset, 12 pt gap,
  ≤ 90 pt tall). No global drag detection; reacts only when the drag reaches the shape.
- **Keyboard:** nothing general; features make their own fields first responder.

## State model & arbitration

- State: optional long-lived activity, optional secondary activity (pill mode), optional
  temporary alert, expanded flag. Shown = alert ?? activity. A presentation id (content id plus
  an "expanded" suffix) drives SwiftUI transitions. In-place updates bump an update token.
- **Activity stack:** each activity has an id and a stack id (same stack id replaces). Sorted by
  priority descending, then id. Winner: a user-preferred id (set when the user taps/expands it)
  if not dismissed, else the highest-priority non-dismissed. Dismissed ids form a LIFO for
  restore.
- **Pill-mode secondary:** the next activity with a "minimal" presentation appears as a circle
  8 pt right of the pill, joined by a gooey metaball bridge (Canvas, blur + alpha threshold) when
  the gap is under 8 pt.
- **Priorities:** user-adjustable 0–20; defaults hotspot 1, VPN 2, timer 3, download 4, file tray
  5, AirDrop 6, now playing 7, calendar 8, screen recording 9. Fixed: drag-and-drop 10001,
  software update 10002, timer setup 10003, lock screen 10004, Face ID 10005, onboarding 10006.
- **Temporary alerts:** have a duration, pre-empt the activity, restore it when they end.
  Re-sending the same id updates in place and restarts the timer. Timer pauses while expanded.
  No priority among alerts.
- **Event queue:** show/update, hide, dismiss, show alert, hide all; processed serially with
  0.3 s pacing (hide, wait 0.3 s, show). "Hide all" cancels the in-flight transition.
- **Feature contract:** identity, stack identity, priority, accent colour; flags (expandable,
  expand on tap, restorable, resize blur, press-scale, minimal presentation); optional "open app"
  action; compact view (left/right slots), minimal view, expanded view; size functions of base
  size (compact, expanded, pill variants); top/bottom corner radii. Width never below base.
  Examples: media compact base+70 wide; media expanded base+180 × base+160; HUD expanded
  base+40 tall. Features use a small command interface fed by their own event handlers.

## Shape, sizing & animation

- **Notch outline:** the top edge is wider than the body; from each top corner a quadratic curve
  flares down and inward by the top radius (control point at the inner top), a concave fillet
  merging into the menu bar. Vertical sides; bottom corners are quadratic curves of the bottom
  radius. Both radii animatable. Default compact radii: top = base/3 − 4, bottom = base/3.
- **Pill:** rounded rect, radius clamped to half the short side; 0.5 × height compact,
  0.2 × height expanded.
- **Fill/stroke:** black fill; 2 pt stroke in the content's accent colour × user opacity
  (default 0.2 white). Content masked by an inset copy of the shape. Shadow (radius 20, opacity
  0.2) only when height ≥ base + 30. Forced dark scheme. Scale anchored top-centre (notch) or
  centre (pill).
- **Morph tricks:** staged height (shrink lags behind); a small post-collapse height overshoot
  reset after 0.3 s; resize-aware blur (content blurs ≤ 20 pt and fades ≤ 90% in proportion to
  the gap between animated and target size) to hide reflow.
- **Transitions:** compact in/out with blur 10, opacity 0, x-scale base/width, y offset
  −0.7 × extra height; expanded in blur 20, scale 0.6 × 0.2; expanded out 0.4 × 0.2.
- **Springs (response/damping):** hide 0.52/0.76, show 0.48/0.76, expand 0.46/0.76, collapse
  0.52/0.76, content update 0.48, stretch reset 0.42, re-measure interactive 0.25/0.85.
- **Effects:** pulse +30 w / +10 h (spring 0.5/0.7, reset 0.12 s); shake amplitude 14 with
  decaying offsets.

## Coexisting with other windows

- The constrainer keeps windows below the pill on notchless displays (13 pt below the menu bar),
  via per-app AXObservers, a global mouse-up monitor, and a modifying HID CGEventTap that rewrites
  drag positions; plus a drag-to-top snap with a preview panel (borderless, non-activating,
  `.floating`, `ignoresMouseEvents`, `[.canJoinAllSpaces, .transient, .ignoresCycle,
  .fullScreenAuxiliary]`, radius 16, 16% black, 3 pt white border at 60%, fades 0.14 s / 0.12 s).
- **For OsXLand:** the tiling engine owns window frames, so it just reserves a top inset on any
  display showing a floating pill. No event tap fighting other apps. On notched displays the
  notch sits in the menu bar band, so no inset is needed. OsXLand already has its own drop
  previews.

## Permissions & requirements

- The bare surface needs no permission (global mouse/scroll monitors don't need Accessibility).
  The constrainer needs Accessibility. OsXLand already has it.
- Not sandboxed, hardened runtime; private frameworks via dlopen. Activation policy switched at
  runtime between `.regular` and `.accessory`. Gates the aux-area API on macOS 12.

## Weaknesses & improvement ideas

- **Hit-testing:** the 1000×1000 transparent window relies on alpha click-through; shadows and
  halos steal clicks. Better: a hit test that returns nil outside the current shape path, or a
  window sized to the current bounding box plus a margin, resized only between animations.
- **Faked key status** lies to AppKit (focus rings, first responder, text input). Better: become
  key only when expanded content needs keyboard input (`becomesKeyOnlyIfNeeded`).
- **SkyLight:** Int32.max is excessive; flag 7 undocumented; spaces never torn down; silent
  failure leaves the window at menu-bar+3 (behind fullscreen apps); custom space breaks drag
  registration. Better: a level just high enough, SkyLight optional behind a flag, logged
  failures.
- **Fullscreen check** runs in SwiftUI body on every render; should be cached and refreshed on
  notifications. No sleep/wake handling. Notch detection is a bare equality test.
- **Global scroll monitors** installed forever process every scroll on the system. Better: arm
  them only while the pointer is near the surface (tracking area).
- **Event tap** returns events retained on pass-through (likely a leak), runs on the main run
  loop with synchronous AX queries (lag/timeouts), and rewrites cursor positions.
- **Outside-click rect** ignores pill offsets and the secondary circle.
- **Timing** is a web of `asyncAfter` with magic delays (0.12, 0.15, 0.22, 0.3, 0.35, 0.5, 0.82,
  1.25 s). Better: one explicit, testable state machine with cancellable timers.
- Screen scaling hard-coded to a 1440 pt reference. Lock-screen surface is a duplicate window
  mirroring the same model (flicker risk, duplicated logic).
- **For OsXLand:** make the surface a client of the WM's layout (reserved rect per display);
  drive the morph with one animatable shape (width, height, both radii) in a window sized to
  the bounding box; keep pointer handling in one place (tracking area, local monitors when
  active, global mouse-down only while expanded).

## Open questions

- Meaning of `SLSSpaceCreate`'s (1, 0) and flags 7; whether collection behaviour matters in a
  custom space.
- Whether click-through really comes from alpha testing with a layer-backed SwiftUI view.
- Whether SwiftUI hover works on a non-activating panel while another app is active without
  faked key status.
- Behaviour with fast user switching, Stage Manager and the screensaver.
- Whether a space at Int32.max covers system alerts and screenshot/recording UI.
