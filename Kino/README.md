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
