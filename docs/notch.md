# The notch

OsXLand draws a live surface at the top of every enabled screen. On a MacBook
it grows out of the camera housing; on any other display it is a small pill in
the middle of the menu bar. It shows the workspace that screen is on and the
focused app, peeks a strip of workspace marks after a switch, and opens into a
workspace switcher on hover or click. A new screenshot drops down from it
with Copy, Edit, Show and Delete.

Settings → Appearance → Notch turns it off (`showNotch`), makes it open on
click only (`notchOpensOnHover`), or turns the screenshot preview off
(`notchShowsScreenshots`). All three are in `config.json`.

The notch is written for OsXLand from scratch. It is not derived from
DynamicNotch's code; see `notes/study-notch-window.md` for how that project
was studied and why the code was not used.

## Files

All in `OsXLand/Notch/`.

- `NotchGeometry.swift`: measures a screen (housing from `safeAreaInsets.top`
  and the widths of `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, else a
  pill inside the menu bar) and sizes each presentation. Pure, tested.
- `NotchInteraction.swift`: the state machine (resting, peeking, expanded,
  capturing, dropping).
  It returns timers to start or cancel instead of running them, so every rule
  is tested without waiting. Pure, tested.
- `NotchContent.swift`: one screen's content, built from `StatusSnapshot`, the
  same snapshot the status bar export writes. Pure, tested.
- `NotchView.swift`: the SwiftUI shape and views.
- `NotchCaptureView.swift`: the screenshot card and its animations.
- `NotchDropView.swift`: the AirDrop drop target.
- `NotchAirDrop.swift`: hands files to the AirDrop share sheet and reads file
  URLs off a drag pasteboard.
- `AirDropReceiveWatcher.swift`: finds files received by AirDrop in Downloads.
  The quarantine and freshness checks are pure and tested.
- `ScreenshotWatcher.swift`: finds new screenshots, loads them, and carries
  out the card's actions. The folder scan and save-folder lookup are pure and
  tested.
- `NotchSurface.swift`: one screen's panel, model and timers.
- `NotchController.swift`: one surface per display, rebuilt on
  `didChangeScreenParametersNotification`, mouse monitors, change coalescing.

## How it fits into OsXLand

- `WindowManager` owns the controller. It calls `notch.noteChange()` at the
  same points that feed the status bar export (`refreshWorkspaceOverview`,
  focus changes, config changes), so the notch never polls. Changes within
  30 ms make one refresh.
- Screens map to the snapshot's monitors by position: both come from
  `WorkspaceManager.enabledScreensLeftToRight()`. A disabled screen gets no
  content: the housing stays bare and a pill hides.
- Workspace buttons call `WindowManager.handleAction(.switchWorkspace(n))`,
  the same path as a keybind.
- The notch starts with tiling and stops with it, so pausing OsXLand clears it.

## Screenshots

- The watcher listens (a dispatch source on the folder, no Spotlight) to the
  folder in the `location` key of the `com.apple.screencapture` defaults, the
  Desktop without one, and checks every 5 s whether that setting moved.
- A file counts only if it is a visible image, made in the last 30 s, and has
  the `com.apple.metadata:kMDItemIsScreenCapture` extended attribute that
  macOS puts on screenshots. Copied, downloaded or renamed files never show.
  Recordings (`.mov`) are left out.
- The card shows on the screen the pointer is on. It stays 6 s, holds while
  the pointer is on it, and leaves 2.5 s after the pointer does. Up to three
  stack, newest in front.
- With the macOS floating thumbnail on (⌘⇧5 → Options), macOS writes the file
  only once its thumbnail goes, about 5 s later. Turn the thumbnail off for
  the card to show at once.
- Copy puts PNG and TIFF data and the file URL on one pasteboard item. Delete
  moves the file to the Trash. Edit opens it in its default app (Preview).
  AirDrop (the waves button) opens the AirDrop sheet for that screenshot.

## AirDrop

- Drag files from any app to the notch and it opens into a drop target. Drop
  them and the AirDrop sheet opens with those files. Move away and it closes,
  back to a screenshot card if one was up.
- macOS doesn't deliver mouse events to other apps' monitors during a drag, so
  the notch can't watch for one. Instead a small panel (the catcher) sits
  under the notch panel exactly over the housing, black on a hardware notch
  and almost clear over a pill. It takes mouse events, so it is a drag
  destination, and forwards hover through its own tracking area. A drag of
  file URLs from another app (`draggingSource == nil`) entering it opens the
  drop target. Text, images from a browser and file promises (Photos, Mail)
  don't open it, and nor does a screenshot pulled out of the notch.
- While the target is open the notch panel takes mouse events and accepts
  `.fileURL` too, and a 30 Hz timer reads the pointer and button: it closes
  when the pointer leaves the drop shape, or 0.5 s after the button is up
  with no drop (the grace lets a drop land first).
- The AirDrop sheet needs OsXLand in front, so `NotchAirDrop` activates it and
  gives focus back to the app that was in front when the sheet closes. With
  Wi-Fi or Bluetooth off the service refuses: a beep and a log line.
- Files received by AirDrop get the screenshot card, titled with the file's
  name and with Open in place of Edit. macOS saves them to Downloads with a
  `com.apple.quarantine` value whose agent field is `sharingd`; the watcher
  takes such a file when its date added (not its creation date, which keeps
  the sender's) is under 60 s old, waits until its size stops changing, and
  shows it. Non-images get a Quick Look thumbnail, or the file's icon. The
  macOS Accept prompt and "AirDrop Complete" banner can't be replaced and
  still show. Watching Downloads makes macOS ask once for access to it.
- `notch: { airdrop: false }` in the config turns off the button, the drop
  target and the received card.

## Window rules

- The panel is fixed-size, large enough for the expanded switcher, and never
  resized while the shape animates.
- It ignores mouse events until the pointer is over the shape (plus 4 pt), so
  the menu bar and the windows under its empty corners keep their clicks.
- It never becomes key or main, so the app in front keeps focus; its hosting
  view accepts the first click.
- Level `statusBar + 1`: above the menu bar and status items, below menus and
  alerts. Collection behaviour `canJoinAllSpaces`, `stationary`,
  `fullScreenAuxiliary`, `ignoresCycle`. No private APIs.
- While the switcher or a screenshot is open the panel is tracked in `OwnPanelTracker`, which
  pauses hover focus, so moving across the switcher can't focus a window
  under it.

## Known gaps

- Not yet checked live on a notched MacBook, an external display or in a
  fullscreen app. Tests cover geometry, state and content only.
- Over a fullscreen app on a display without a housing the pill may not show,
  since `statusBar + 1` can sit below a fullscreen Space. SkyLight would fix
  that if it matters.
- No media, HUDs or other activities yet besides screenshots and AirDrop.
- AirDrop: sending from the notch was seen working (2026-12-15). The received
  card was checked with tagged test files, not a real transfer.
- The screenshot card shows live on a notched MacBook (checked 2026-12-15).
  Dragging the thumbnail into another app works too. Copy, Edit, Show and
  Delete are not confirmed yet.
