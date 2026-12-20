<img src="docs/logo.svg" width="112" alt="OsXLand logo: three tiled windows">

# OsXLand

A desktop environment for macOS, configured in code.

OsXLand tiles your windows the way [Hyprland](https://hyprland.org) does, gives you ten
workspaces you switch with one key, and turns the notch into something you can use. There is
no settings window. You describe your desktop in a [Xenith](https://github.com/jhayonline/xenith)
program, save it, and OsXLand reloads it. The only thing in your menu bar is a switch that turns
OsXLand on and off.

System Integrity Protection stays on. macOS 13 or later.

> [!NOTE]
> OsXLand is young and there are no releases yet. You build it yourself, which takes a few
> minutes.

## What you get

- **Dwindle tiling.** Each new window splits the focused one, alternating direction, so the
  screen fills the way you'd expect. SUPER + E flips a split.
- **Ten workspaces per screen.** Each workspace has a home monitor. Switching shows the
  workspace number at the bottom of the screen.
- **Scratchpads.** A main one for anything you want close at hand, and named ones, each with
  its own apps and its own key.
- **A notch that does things.** It shows your workspaces, opens when you hover it, and holds
  your latest screenshots.
- **A focus ring.** A soft lens hugs the focused window while SUPER is held and glides when
  focus moves.
- **A player that fits.** [Kino](Kino/) is a small video and audio player made for tiles. It is
  a separate app, and works without OsXLand too.
- **Many monitors.** Move windows between screens and pin workspaces to the screen you want.

## Your desktop, as code

Your config lives in `~/.config/osxland`. It's a short program:

```xen
grab { Config, Bind, emit } from "osxland";

const TERMINAL: string = "Ghostty";

function main() -> i32 {
    return emit(Config {
        general: { gaps_in: 8, gaps_out: 8 },
        decoration: { focus: Lens },
        binds: [
            { mods: [Super], key: Return, action: App(TERMINAL) },
            { mods: [Super], key: H, action: MoveFocus(Left) },
            { mods: [Super, Shift], key: H, action: SwapWindow(Left) },
        ],
    });
}
```

Because it's a real language, you get constants, functions and loops. One `range(1, 11)` binds
all ten workspaces. A typo is reported in a banner under the notch, with its line and column,
and the last good config stays in place.

OsXLand ships with no keybinds. Everything comes from your config, so start from the
[example config](examples/config/). [The Xenith config](docs/config.md) covers every setting
and action.

## Get it running

You need Xcode 16 or later, plus two tools from Homebrew:

```sh
brew install xcodegen jhayonline/xenith/xenith
```

Build OsXLand and open it:

```sh
git clone https://github.com/jhayonline/OsXLand.git
cd OsXLand
./scripts/build-local.sh
open build/local/Build/Products/Debug/OsXLand.app
```

The first build makes a local signing certificate, so macOS remembers the app between builds.
When asked, allow OsXLand in System Settings → Privacy & Security → Accessibility.

Then give it a config:

```sh
mkdir -p ~/.config/osxland
cp -R examples/config/. ~/.config/osxland/
```

Edit `~/.config/osxland/src/main.xen` and save. OsXLand picks up the change within a second.

> [!IMPORTANT]
> SUPER is Caps Lock in the example config. Leave Caps Lock set to **"⇪ Caps Lock"** in
> System Settings → Keyboard → Keyboard Shortcuts → Modifier Keys. "No Action" hides the key
> from OsXLand.

To quit OsXLand, run `pkill -x OsXLand`.

## Keys in the example config

| Keys | Action |
|------|--------|
| SUPER + H J K L, or arrows | Focus the window in that direction |
| SUPER + Shift + H J K L, or arrows | Swap with the window in that direction |
| SUPER + Shift + Ctrl + arrows | Resize |
| SUPER + Ctrl + arrows | Move the window to the next monitor |
| SUPER + 1 … 9, 0 | Go to workspace 1 to 10 |
| SUPER + Shift + 1 … 9, 0 | Send the window to a workspace |
| SUPER + Tab, SUPER + Shift + Tab | Next and previous workspace |
| SUPER + Return | Open a terminal |
| SUPER + B | Open a browser |
| SUPER + F | Fill the screen with the window, or put it back |
| SUPER + T | Float or tile the window |
| SUPER + E | Flip the split |
| SUPER + S | Show or hide the scratchpad |
| SUPER + W | Close the window |
| SUPER + O | Overview of all workspaces |
| SUPER + / | List every keybind |

## Coming from Hyprland

The ideas carry over: dwindle layout, numbered workspaces, special workspaces (here called
scratchpads), `exec` binds (here `Exec({ run: "…" })`) and a config file you edit by hand. The
differences come from macOS. Workspaces are OsXLand's own, because macOS offers no public way to
drive Spaces, so windows on other workspaces are moved out of view. Native fullscreen opens a
separate Space and breaks the layout, so SUPER + F fills the screen instead.

## Docs

- [The Xenith config](docs/config.md): writing it, how it loads, every setting and action
- [Notch](docs/notch.md): what the notch shows and how it works
- [Tiling algorithm](docs/tiling-algorithm.md): dwindle, smart insertion, layout passes
- [Status bars](docs/status-bar.md): `state.json` and a change hook for bars like sketchybar
- [Control from other apps](docs/external-control.md): `osxland://action/…` links
- [Kino](Kino/README.md): the video and audio player, how to build it and its keys
- [Architecture](docs/architecture.md): how the pieces fit together
- [Debugging](docs/debugging.md): logs and recipes

To run the tests: `./scripts/test-isolated.sh --debug-variant`.

## Thanks

To [Hyprland](https://hyprland.org), which OsXLand is modelled on.

## License

[MIT](LICENSE). Kino links to FFmpeg, and Homebrew's build of it is GPL: a built Kino you give to
others has to follow the GPL. OsXLand itself doesn't use it.
