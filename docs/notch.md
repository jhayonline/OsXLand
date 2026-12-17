# The notch

OsXLand draws a live surface at the top of every enabled screen. On a MacBook
it grows out of the camera housing; on any other display it is a small pill in
the middle of the menu bar. It shows the workspace that screen is on and the
focused app (or, while something plays, its artwork and moving bars), and peeks
a strip of workspace marks after a switch. On hover or click it opens into a
media player beside the week and today's events. Volume, brightness and
battery changes show in its ears. A new screenshot drops down from it with
Copy, Edit, Show and Delete.

The config's `notch` section turns each part on or off; see `docs/config.md`.
A `ToggleNotch` keybind opens it on the pointer's screen without hovering;
opened that way it stays open until the key again or a click outside. While
open, the ears are blank: the player already shows the artwork and bars.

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
- `NowPlaying.swift`: the now-playing model, the helper's JSON lines, and the
  service that runs the helper. The model and parser are pure, tested.
- `NotchMediaView.swift`: the player: artwork, wave bars, scrubber, controls.
- `NotchCalendar.swift` and `NotchCalendarView.swift`: EventKit and the week
  strip. The strip and event choice are pure, tested.
- `ScreenRecording.swift`: the recording watcher, and the detector and ear
  clock it uses. The last two are pure, tested.
- `DeviceUseWatcher.swift`: reads the camera and which processes use the
  microphone.
- `NotchTimer.swift`: the timer's state and the duration parser.
- `NotchDownloads.swift`: the download watcher and its summary.
- `FileTray.swift`: the tray, its store (`tray.json`) and file commands.
- `NotchFeel.swift`: rubber band, pull gesture, haptics, lock phases and the
  onboarding pages.
- `NotchEarsView.swift`: every ear: activities, rings, lock and fingerprint.
- `NotchBubbleView.swift`: the gooey second-activity bubble beside the pill.
- `NotchShelfView.swift`: the timer controls and the tray in the open notch.
- `NotchOnboardingView.swift`: the first-run tour.
- `NotchActivity.swift`: what the ears show for recording, calls, camera
  and mic, the app lookup and the two-reading tracker. Pure, tested.
- `SystemLevels.swift`: volume (CoreAudio), brightness (DisplayServices),
  battery (IOKit power sources), the level steps and battery events. The last
  two are pure, tested.
- `NotchLevelView.swift`: the level and battery row shown in the ears.
- `../Core/Input/MediaKeyTap.swift`: takes the volume and brightness keys.
- `helpers/media/OsXLandMedia.m`: the now-playing helper library (see Media).
- `NotchSurface.swift`: one screen's panel, model and timers.
- `LockScreenSpace.swift`: the window-server space above the lock screen
  that the panels move into (see How it fits into OsXLand).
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
- The notch starts with tiling and stops with it, so pausing OsXLand clears it.
- The notch stays on the lock screen. Its panel and drop catcher move into
  a space OsXLand creates through SkyLight (`SLSSpaceCreate`,
  `SLSSpaceSetAbsoluteLevel` 400, `SLSShowSpaces`,
  `SLSSpaceAddWindowsAndRemoveFromSpaces`), since macOS has no public way to
  draw over the lock screen. Level 100 is below macOS 26's lock screen and
  400 is above it (a probe with one window per variant settled it on
  2026-12-15). Space ids are 64-bit.
- The move happens only on `com.apple.screenIsLocked`
  (`LockScreenSpace.engage`): the panels drop `canJoinAllSpaces` and
  `fullScreenAuxiliary`, since the shown space already spans every Space,
  and while engaged a panel is moved again each time it is ordered in,
  since ordering in can return it to the normal Spaces. On
  `com.apple.screenIsUnlocked` the controller closes the panels and builds
  new ones on the ordinary Spaces.
- Why only while locked: drags never reach a window in that space, so a
  notch kept there all the time took no file drops (AirDrop or the tray).
  Found 2026-12-16 with a synthetic drag; the same drag landed once the
  panels stayed on the ordinary Spaces.
- The first move and any failure are logged. If a call is missing the
  panels keep their ordinary space and hide with the desktop.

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

## Media

- macOS 15.4 and later answer MediaRemote only for Apple-signed processes, so
  OsXLand can't read what is playing itself. `/usr/bin/perl` is Apple-signed:
  OsXLand runs it with a short script that loads
  `Contents/Resources/libOsXLandMedia.dylib` (built from `helpers/media/` by
  the `OsXLandMedia` target) and calls `osxland_media_run`. The library
  writes one JSON line per change to stdout and reads `toggle`, `next`,
  `previous`, `seek <seconds>` and `refresh` from stdin. It exits when
  OsXLand closes the pipe. If it dies, OsXLand restarts it after 2 s, backing
  off to 60 s.
- Doing the work in a library constructor deadlocks under the loader lock;
  that's why the script calls an exported function after loading.
- Anything that reports to Now Playing shows: Music, Spotify, Safari and
  Chrome tabs (YouTube, YouTube Music), QuickTime, VLC. A web player reports
  as `com.apple.WebKit.GPU`; its parent (Safari) is used for the badge.
- The reported position is stale between events, so the shown position is
  elapsed + (now − timestamp) × rate.
- Seeking sends command 24 with `kMRMediaRemoteOptionPlaybackPosition`.
  `MRMediaRemoteSetElapsedTime` was ignored by Safari.
- When nothing is playing any more, the last track stays, paused ("last
  played"). Before anything plays the player says "Nothing playing".
- The wave bars are animated, not driven by the audio.

## Calendar

- EventKit full access is asked for the first time the notch opens, not at
  launch. Denied access shows a link to the Calendars privacy settings.
- Release builds need `com.apple.security.personal-information.calendars`
  (hardened runtime) and the `NSCalendars*UsageDescription` keys; both are in.
- The strip is today ± 2 days with a dot on days that have events; below it
  the next two of today's timed events that haven't ended, then all-day ones.

## Volume, brightness and battery

- A session event tap takes NX_SYSDEFINED media keys (subtype 8): volume up,
  down, mute and brightness up, down. OsXLand sets the level itself, in 1/16
  steps (1/64 with Option+Shift), and shows it in the ears for 1.6 s; macOS's
  own HUD doesn't appear because the key never reaches it.
- Keys pass through to macOS when OsXLand can't handle them: an output whose
  volume can't be set (some HDMI and USB devices), no built-in display
  (brightness), or Option alone (which opens Sound or Displays settings).
  The log says which keys the notch handles.
- Brightness uses the private `DisplayServicesSetBrightness` on the built-in
  display only. External displays keep macOS's behaviour.
- Battery: plugging in shows "Charging" with the percentage, reaching full
  charge shows "Charged", and on battery crossing 20, 10 or 5 % shows "Low
  battery", each for 3.5 s. Unplugging is quiet.

## Recording, calls, camera and microphone

The resting ears show the first of these that is going on, in place of the
workspace badge and the media artwork, on every screen:

1. The screen is recorded: a pulsing red dot and the elapsed time.
2. A call: the calling app's icon and the call's length in green, with a
   green dot before it while the camera is on.
3. The camera or the microphone is in use outside a call: a green camera
   and an orange mic glyph (the colours of macOS's own dots), and the icon
   of the app using the mic.

`notch: { recording, calls, camera, microphone }` turn each off.

- Camera: CoreMediaIO's `kCMIODevicePropertyDeviceIsRunningSomewhere` on
  every video device. It doesn't say which app, so the camera never makes
  a call on its own.
- Microphone: CoreAudio's process objects (macOS 14) with
  `kAudioProcessPropertyIsRunningInput`. Each process is named by its
  responsible process (`responsibility_get_pid_responsible_for_pid`, which
  maps a WebKit or Chrome helper to the browser), else its own bundle id,
  else its name. `avconferenced`, where FaceTime's audio runs, counts as
  FaceTime. OsXLand itself is left out. Every change is logged with the
  pid and the name found, so a new calling app can be added from the log.
- Only apps count (`CallApps.countsAsMicUser`): the process or its
  responsible process must be a registered app that isn't `prohibited`, or
  be a known call process. System daemons with no app, such as
  `historicalaudiod` and `corespeechd` (Siri and dictation listening), keep
  the mic flagged on and off all day; they are logged with ", ignored" and
  don't light the ear. A command-line recorder counts, since its terminal
  is responsible for it.
- A call is the mic used by an app in `CallApps.calling` (FaceTime, Zoom,
  Teams, Slack, Discord, WhatsApp, Telegram, Signal, Skype, Webex,
  Messenger) or by a browser (Meet and other web calls). Dictation in a
  browser counts too. The call's length runs from when that app took the
  mic.
- Both are read once a second and, like recording, need two readings in a
  row to change.

### Screen recording

- While anything records or shares the screen (⌘⇧5, QuickTime, OBS,
  CleanShot, a video call sharing a screen), the left ear shows a pulsing
  red dot and the right ear the elapsed time (`m:ss`, then `1h05`). It
  takes the ears over from the workspace badge and the media artwork, on
  every screen. `notch: { recording: false }` turns it off.
- macOS has no public "is the screen being recorded" call. The private
  `SLSIsScreenWatcherPresent()` (SkyLight, loaded with `dlsym`) is true
  while any capture stream runs and false otherwise; a one-shot screenshot
  never sets it (checked on macOS 26.6, 2026-12-16). The Control Center
  menu bar item also says "Screen Recording is in use", but that text is
  localised. Without the symbol the notch logs one line and shows nothing.
- It is read once a second, and two readings in a row are needed to start
  or end a recording, so a brief capture doesn't flash the dot. The clock
  counts from the first of the two.
- OsXLand's own floater stand-ins stream windows through ScreenCaptureKit,
  and any stream sets the flag. While one runs, and for 2 s after, readings
  are ignored and the state stays as it was
  (`FloaterStandIn.isStreaming`). A recording that starts while a stand-in
  streams shows once the stand-in stops; one that ends then clears then.

## Timer, downloads and the tray

- Timer: `osxlandctl timer 25m` or the presets in the open notch. The ears
  show an orange ring and the time left; at zero the notch opens with "Timer
  done" for 8 s and plays Glass. Timer state lives in the controller, not on
  disk, so a restart drops it.
- Downloads: `DownloadWatcher` subscribes with
  `Progress.addSubscriber(forFileURL:)` to `~/Downloads`. Safari, and other
  apps that publish file progress, show a blue ring with the percentage (or a
  spinning ring and a count when sizes are unknown). Browsers that don't
  publish a `Progress` (Chrome, Firefox) don't show. A finished file opens a
  short "Downloaded" notice. Partial-file extensions (`.download`,
  `.crdownload`, `.part`, `.partial`) are stripped from the name.
- A file drag opens the drop target as soon as it comes near the notch,
  not only over the housing: the global drag monitor checks the drag
  pasteboard, and a pasteboard that changed since the last mouse-up and
  holds files counts (`FileDragWatch`). The area is the open drop shape.
- Tray: dropping files on the right half of the notch keeps them; the left
  half is AirDrop. With `notch.airdrop` off the whole target is the tray, and
  the other way round. The open notch shows the tray below the switcher with
  the timer: drag a file out, double-click to open, x removes. It stores
  paths in `~/Library/Application Support/OsXLand/tray.json`, keeps 12, and
  drops files that no longer exist each time the notch opens.
- Activities stack in this order: recording, call or devices, timer,
  download. The first is in the ears.

## Second activity bubble

- On a display without a housing, the second activity in the stack (or the
  playing track's artwork, when the first is an activity) sits in a round
  bubble to the left of the pill. It grows out of the pill's edge and
  separates with a gooey neck: a `Canvas` with `alphaThreshold` over `blur`
  draws the pill and circle as one metaball. Retracting runs it backwards.
- Under a hardware notch there is no room beside the housing, so the bubble
  doesn't show; only the first activity does.
- `GooeyBubbleRenderTests` renders the shapes and checks the neck is there
  part-way out and gone once apart. Set `OSXLAND_RENDER_DIR` to keep the PNGs.

## Lock and unlock

- Any Touch ID or password prompt shows the lock and the sweeping
  fingerprint while it is open: `AuthPromptWatcher` polls the on-screen
  window list every 0.5 s for windows of `coreautha` (Touch ID for apps,
  Safari, `sudo` with pam_tid) and `SecurityAgent` (admin prompts). macOS
  tells only the asking app whether it succeeded, so when the prompt closes
  the ears simply clear; there is no green check.
- Locking the screen shows a lock and a sweeping Touch ID glyph in the ears
  (on the lock-screen space, see `LockScreenSpace.swift`). On
  `com.apple.screenIsUnlocked` the lock opens, the glyph turns green with a
  check, and it clears after 1.8 s. This follows the session unlock; it is
  not tied to Touch ID itself, so a password unlock animates the same way.
- `osxlandctl notch preview lock` plays it without locking.

## Feel

- Two-finger swipe down on the notch opens it, swipe up closes the open
  notch. The shape stretches with a rubber band (`RubberBand.stretch`, at
  most 30 pt) and snaps back with a bouncy spring; past 28 pt of travel it
  commits. Sideways swipes and momentum pass through, so the tray scrolls.
- Haptics (`NSHapticFeedbackManager`): opening, crossing the pull threshold,
  moving between the AirDrop and tray halves, a drop, the timer ending, an
  unlock and each onboarding step. Force Touch trackpads only, and only
  while a finger is on the trackpad.
- Opening springs with more overshoot than other morphs.

## Onboarding

- On first run, 1.5 s after the notch starts, it opens on the pointer's
  screen with a five-page tour: what the notch is, opening it, drops,
  timers, and where the config lives. Skip or Done stores
  `OsXLandNotchOnboardingDone` in user defaults, so it shows once.
- While it shows, hovering, clicks outside, workspace changes, screenshots,
  HUDs and notices leave it alone (`NotchInteraction`, phase `.onboarding`).
- `osxlandctl notch preview onboarding` shows it again.

## Notices

- Every `ConfigNoticeController` message (config problems and errors, a window
  that couldn't tile, missing Accessibility) goes to the notch while it runs:
  it opens on the pointer's screen with the text in bright yellow (warning),
  bright red (error) or green (info). The old banner below the menu bar is
  the fallback when the notch is off or a file drag is over it.
- Warnings play the Funk sound and errors Basso, either way, so a message
  isn't missed when you're looking elsewhere. Info is silent.
- A notice stays 8 s (info 1.6 s), waits while the pointer is on it, and a
  click dismisses it. It takes over the open notch or a screenshot card.

## Window rules

- On a notched screen the ears are 26 pt each, enough for an icon or a
  workspace number. They widen to 38 pt while the first activity shows a
  clock, a percentage or two glyphs (`NotchActivity.needsWideEars`).
- The open notch is 520 pt wide. `NotchOpenPanelFitTests` measures the player,
  the calendar and the shelf against its fixed heights; set
  `OSXLAND_RENDER_DIR` to a folder to have it write pictures of the notch.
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
- The player, calendar and level indicators were built 2026-12-15 and only
  the helper start-up was seen live; the controls, the key takeover and the
  battery events still need a check on the MacBook.
- AirDrop: sending from the notch and the received card were both seen
  working with a real transfer (2026-12-15).
- The screenshot card shows live on a notched MacBook (checked 2026-12-15).
  Dragging the thumbnail into another app works too. Copy, Edit, Show and
  Delete are not confirmed yet.
