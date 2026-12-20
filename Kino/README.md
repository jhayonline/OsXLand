# Kino

A small video and audio player for macOS that fits any window you give it.

VLC, QuickTime and IINA shape their window to the video, so in a tiling window
manager they leave holes. Kino's window takes exactly the size it is told, down
to 200 × 120. The picture fits inside, and its own light fills what is left.

Kino lives in the OsXLand repo but is its own app: it runs the same with or without
OsXLand, and neither one is built into the other.

Kino needs macOS 26 on Apple silicon.

## Build

From this folder:

```sh
brew install xcodegen ffmpeg libass
scripts/build.sh        # → build/Kino.app
scripts/test.sh         # every test; add a folder to try your own files too
```

The app carries its own copies of the libraries it uses, so a later
`brew upgrade` can't break it.

## Keys

| Key | Does |
|---|---|
| Space, K | Play or pause |
| ← → | 5 seconds back or forward (with Shift, 30) |
| J, L | 10 seconds back or forward |
| ↑ ↓, scroll | Volume |
| M | Mute |
| Z | Fill the window, or show the whole picture |
| F | Full screen (see below for OsXLand) |
| S, A | Next subtitles, next audio track |
| N, P | Next or previous file in the queue |
| Q | Queue |
| R | What happens at the end: play the queue, repeat it, repeat this one, or stop after this one |
| X | Shuffle |
| Cmd-click, Shift-click, Cmd-A | Select in the queue |
| Delete | Remove the selection from the queue |
| Page Up, Page Down | Previous or next chapter |
| , . | One frame back or forward |
| E | Speed and reverb |
| [ ] | Slower or faster |

Kino queues only what you open: one file, several, or a folder. Opening something
while a file plays switches to it and keeps the old one as the previous. Removing
something from the queue never touches the file. The repeat button in the controls
has the same choices as R and X, and Kino remembers them. Turning shuffle off puts
the queue back in order. Files of five minutes or more
resume where you left them. Subtitle files with the video's name load by
themselves; drop any other one on the window.

## With OsXLand

Nothing to set up. Kino looks for a running OsXLand each time it matters.

- **F fills the screen through OsXLand** when Kino shares it with other tiles, and F or
  Esc puts the tile back. macOS full screen would move the window to a Space of its own.
  When Kino already fills the screen, F is macOS full screen. Control-Command-F always is.
- **The notch** shows the song's cover, or a picture from the video, and its controls
  work on Kino.
- **A key for it**, in your OsXLand config. The bundle id works wherever the app is;
  the name `"Kino"` works once it is in an Applications folder:

  ```xen
  { mods: [Super], key: M, action: App("com.jhayonline.Kino") },
  ```

Kino asks OsXLand by running the `osxlandctl` inside the running app
(`Kino/App/OsXLandLink.swift`), so `accept_links` can stay off. If OsXLand refuses, for
example while tiling is paused, F falls back to macOS full screen.

## How it works

- FFmpeg reads and decodes the file, in hardware where the Mac can.
- `AVSampleBufferDisplayLayer` and `AVSampleBufferAudioRenderer` show and play it,
  kept in time by one `AVSampleBufferRenderSynchronizer`. Core Animation scales the
  picture, so resizing a tile never waits for a frame.
- Speed is the clock's rate, with the pitch kept or left to fall with it. Reverb is
  Apple's effect, mixed in just before the sound is queued; a change replaces only
  the sound still to come, so nothing stops while you adjust it.
- libass draws subtitles. They grow in small tiles and move above the controls.
- `PlaybackEngine` runs on one thread per file. `Player` is the state the UI reads.

Window rules worth keeping: no minimum size from SwiftUI (`sizingOptions = []`), no
aspect ratio, no window that resizes itself, and no popovers, which a tiling window
manager may treat as windows. The window buttons fade to 0.02, never 0: at 0 macOS
calls them disabled and a window manager can no longer close the window.

## License note

Homebrew's FFmpeg is built with GPL parts. Building Kino for yourself is fine; an
app you hand to others has to follow the GPL.
