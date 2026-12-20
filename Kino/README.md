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
| Cmd-click, Shift-click, Cmd-A | Select in the queue |
| Delete | Remove the selection from the queue |
| Page Up, Page Down | Previous or next chapter |
| , . | One frame back or forward |
| E | Speed and reverb |
| [ ] | Slower or faster |

Kino queues only what you open: one file, several, or a folder. Opening something
while a file plays switches to it and keeps the old one as the previous. Removing
something from the queue never touches the file. Files of five minutes or more
resume where you left them. Subtitle files with the video's name load by
themselves; drop any other one on the window.
