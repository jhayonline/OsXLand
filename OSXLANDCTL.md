# osxlandctl

`osxlandctl` is OsXLand's command-line tool. It is to OsXLand what `hyprctl` is to
Hyprland: from a terminal, a script, a status bar or a launcher, you can tell the
running OsXLand to do anything a keybind does, ask it what is on screen, and reload
or check its config.

```sh
osxlandctl dispatch workspace 3           # go to workspace 3
osxlandctl dispatch movefocus l           # focus the window on the left
osxlandctl activewindow                   # what has focus?
osxlandctl -j clients | jq '.[].app'      # every managed window, as JSON
osxlandctl reload                         # rebuild and apply the config
```

- [What it is](#what-it-is)
- [Installing it](#installing-it)
- [Commands](#commands)
- [Dispatching actions](#dispatching-actions)
- [Reading state](#reading-state)
- [Config and app control](#config-and-app-control)
- [Exit codes and errors](#exit-codes-and-errors)
- [Recipes](#recipes)
- [Talking to the socket directly](#talking-to-the-socket-directly)
- [Troubleshooting](#troubleshooting)
- [Differences from hyprctl](#differences-from-hyprctl)

## What it is

OsXLand is configured from a file (`~/.config/osxland/`, see `docs/config.md`) and has
no settings window. `osxlandctl` is the other half of that terminal-first design:
the way to drive and inspect OsXLand while it runs.

It is two small pieces:

- **A socket inside OsXLand.** While OsXLand runs, it listens on
  `~/Library/Application Support/OsXLand/osxland.sock`. The socket file is mode
  `0600`, and OsXLand also checks that whoever connects is the same user, so other
  accounts on the Mac cannot use it. It opens when OsXLand starts, even before
  Accessibility is granted, so `osxlandctl status` can tell you what is missing. It
  disappears when OsXLand quits.
- **A thin client.** `osxlandctl` sends its arguments to that socket, prints the
  reply, and exits. All the understanding of commands lives in the app, so the tool
  never drifts from the OsXLand it talks to.

The tool ships inside the app, at `OsXLand.app/Contents/MacOS/osxlandctl`. There is
nothing separate to download or keep up to date.

Unlike `osxland://` links (`docs/external-control.md`), the socket needs no setting
turned on: only programs running as you can reach it, which is not true of a link a
web page can open. That is also why `osxlandctl` can do things links cannot, such as
`exec`, `launchApp` and `saveLayout`.

## Installing it

Link it onto your `PATH` once:

```sh
/Applications/OsXLand.app/Contents/MacOS/osxlandctl install
```

This creates `~/.local/bin/osxlandctl`, a link pointing into the app. Because it is
a link, every OsXLand update brings a matching `osxlandctl` with it. If
`~/.local/bin` is not on your `PATH`, `install` says so; add it to your shell
profile:

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

To link it into `/usr/local/bin` instead (which may need `sudo`):

```sh
sudo /Applications/OsXLand.app/Contents/MacOS/osxlandctl install --system
```

`install` must run from the copy inside the app. A loose copy refuses, since its
link would go stale. Running `install` again replaces the link. To uninstall, delete
the link: `rm ~/.local/bin/osxlandctl`.

If you build OsXLand yourself, the tool is at
`build/local/Build/Products/Debug/OsXLand.app/Contents/MacOS/osxlandctl` after
`scripts/build-local.sh`.

## Commands

```
osxlandctl [-j] <command> [args]
```

| Command | What it does |
|---|---|
| `dispatch <action> [args]` | Run an action exactly as its keybind would. |
| `workspaces` | List the workspaces that have a window or are on screen. |
| `clients` | List every window OsXLand manages, on workspaces and in scratchpads. |
| `activewindow` | Show the focused window. |
| `monitors` | List displays and the workspace each one shows. |
| `reload` | Rebuild and apply the config, and report the result. |
| `status` | Check tiling, Accessibility, the config, Xenith and the Command Line Tools. |
| `version` | Show the running OsXLand's version, build, bundle id and source revision. |
| `restart` | Quit OsXLand and open it again. |
| `update` | Check for an update now, and install it. |
| `install [--system]` | Link `osxlandctl` onto your `PATH`. |
| `help` | Print the usage text. |

`-j` (or `--json`), before the command, prints JSON instead of text for
`workspaces`, `clients`, `activewindow` and `monitors`. Use it in scripts: the text
is for people and may change, while JSON keys are only ever added.

`help` and `install` work when OsXLand is not running. Everything else needs it.

## Dispatching actions

`dispatch` runs an action the same way pressing its keybind does, with the same
rules. If tiling is paused, only `toggleTiling`, `showKeybinds` and
`showWorkspaceOverview` run; anything else is refused with a message telling you
how to resume.

### Hyprland names

If you know Hyprland's dispatchers, these work as you expect:

| Command | Does |
|---|---|
| `dispatch movefocus l\|r\|u\|d` | Focus the window in that direction. |
| `dispatch swapwindow l\|r\|u\|d` | Swap the focused window with the one in that direction. |
| `dispatch movewindow l\|r\|u\|d` | Same as `swapwindow`: in a BSP layout, moving is swapping. |
| `dispatch movewindow mon:l\|r\|u\|d` | Send the window to the monitor in that direction. |
| `dispatch workspace 1-10` | Go to a workspace. |
| `dispatch workspace e+1` / `e-1` | Go to the next or previous occupied workspace on this monitor. |
| `dispatch movetoworkspace 1-10` | Send the window to a workspace and follow it. |
| `dispatch movetoworkspacesilent 1-10` | Send the window to a workspace and stay where you are. |
| `dispatch movetoworkspace empty` | Send the window to the next empty workspace. |
| `dispatch movetoworkspace special` | Send the window to the scratchpad (`movetoworkspacesilent special` too). |
| `dispatch togglefloating` | Float or tile the focused window. |
| `dispatch togglesplit` | Flip the split direction. |
| `dispatch fullscreen` | Fill the display with the window, or put it back. |
| `dispatch killactive` | Close the focused window. |
| `dispatch cyclenext` / `cyclenext prev` | Focus the next tile clockwise, or counterclockwise. |
| `dispatch togglespecialworkspace` | Show or hide the main scratchpad. |
| `dispatch togglespecialworkspace <name>` | Show or hide a custom scratchpad, by its config name or its 1-based position. |
| `dispatch exec <command>` | Run a program. |

Directions accept `l`, `r`, `u`, `d` or `left`, `right`, `up`, `down`.

### OsXLand names

Every OsXLand action is available by its own name, which is the name the
`osxland://action/` links and the config use. Arguments are positional:

| Command | Does |
|---|---|
| `dispatch focusDirection left` | Focus in a direction. |
| `dispatch swapDirection left` | Swap in a direction. |
| `dispatch resizeDirection left` | Move the nearest split one step. |
| `dispatch moveWindowToMonitor left` | Send the window to another monitor. |
| `dispatch switchWorkspace 3` | Go to a workspace. |
| `dispatch moveToWorkspace 3` | Send the window to a workspace. |
| `dispatch moveToWorkspaceAndFollow 3` | Send the window and follow it. |
| `dispatch cycleWorkspace 1` / `-1` | Next or previous occupied workspace on this monitor. |
| `dispatch cycleWindowFocus 1` / `-1` | Next tile clockwise, or counterclockwise. |
| `dispatch moveToNextEmptyWorkspace` | Send the window to the next empty workspace. |
| `dispatch toggleFloating` | Float or tile. |
| `dispatch toggleSplit` | Flip the split. |
| `dispatch toggleMaximize` | Maximize, or put back. |
| `dispatch closeWindow` | Close the focused window. |
| `dispatch toggleScratchpad` | Show or hide the main scratchpad. |
| `dispatch moveToScratchpad` | Send the window to the main scratchpad. |
| `dispatch toggleCustomScratchpad <name>` | Show or hide a custom scratchpad. |
| `dispatch focusFloating` | Cycle focus through floating windows. |
| `dispatch focusMenuBar` | Move the pointer to the menu bar. |
| `dispatch showKeybinds` | Open the keybind list (SUPER+/). |
| `dispatch showWorkspaceOverview` | Open the workspace overview. |
| `dispatch showWindowRules` | Show the window rules. |
| `dispatch toggleNotch` | Show or hide the notch. |
| `dispatch toggleTiling` | Pause or resume tiling. |
| `dispatch saveLayout` | Save the current layout. |
| `dispatch restoreLayout` | Restore the saved layout. |
| `dispatch retileAll` | Retile every workspace. |
| `dispatch launchApp <bundle id>` | Open or focus an app, e.g. `com.apple.Terminal`. |
| `dispatch runCommand <command>` | Same as `exec`. |

Names ignore case: `switchworkspace`, `SwitchWorkspace` and `switchWorkspace` are the
same action.

### Running programs with exec

`exec` starts a program the way a `runCommand` keybind does: directly, **without a
shell**. Pipes, `&&`, globs and `$VARIABLES` are not interpreted. For those, point it
at a script.

You can pass the command either way:

```sh
osxlandctl dispatch exec 'open -a "Visual Studio Code"'   # one argument: used as the command line
osxlandctl dispatch exec open -a "Visual Studio Code"     # several: each kept as one word
osxlandctl dispatch exec ~/bin/my-script.sh               # pipes and variables go in the script
```

The program starts in the background. `exec` replies `ok` once it has been handed
off; a program that then fails is logged by OsXLand but not reported back.

## Reading state

All four queries read the same snapshot OsXLand writes to `state.json` for status
bars (`docs/status-bar.md`), so they agree with each other and with your bar. Window
titles are never reported, only the app.

### workspaces

Workspaces that have a window or are showing on a display. Empty, hidden workspaces
are left out.

```
$ osxlandctl workspaces
workspace 1 on monitor Built-in Retina Display:
	visible: yes
	focused: yes
	windows: 2

workspace 4 (media) on monitor Built-in Retina Display:
	visible: no
	focused: no
	windows: 1
```

```json
$ osxlandctl -j workspaces
[
  { "id": 1, "monitor": "Built-in Retina Display", "visible": true, "windows": 2 },
  { "id": 4, "monitor": "Built-in Retina Display", "name": "media", "visible": false, "windows": 1 }
]
```

`name` appears only when the config names the workspace. `monitor` is the
workspace's home display.

### clients

Every window OsXLand manages: those on workspaces first, in workspace order, then
the main scratchpad, then custom scratchpads. Windows of hidden apps, minimized
windows and windows closed while their app keeps running are left out, as in the
menu bar.

```
$ osxlandctl clients
window 863 -> Ghostty:
	app: Ghostty
	bundleID: com.mitchellh.ghostty
	workspace: 1
	monitor: Built-in Retina Display
	floating: no
	focused: yes
```

```json
$ osxlandctl -j clients
[
  { "app": "Ghostty", "bundleID": "com.mitchellh.ghostty", "floating": false,
    "focused": true, "id": 863, "monitor": "Built-in Retina Display", "workspace": 1 },
  { "app": "Music", "bundleID": "com.apple.Music", "floating": true,
    "focused": false, "id": 40, "scratchpad": "main" }
]
```

A window has either `workspace` (1–10) or `scratchpad` (`"main"`, or a custom
scratchpad's name). Scratchpad windows are always `floating`. `id` is the macOS
window number, the same one OsXLand's logs use.

### activewindow

The focused window, in the same shape as one `clients` entry. With no focused
window it prints `no focused window`, or `{}` with `-j`.

"Focused" follows the status bar rule: right after you switch to a workspace, that
workspace counts as focused, even if it is empty. In that case no window is
focused until you click one or focus moves.

### monitors

```
$ osxlandctl monitors
monitor Built-in Retina Display:
	workspace: 1
	focused: yes
```

```json
$ osxlandctl -j monitors
[ { "focused": true, "name": "Built-in Retina Display", "visibleWorkspace": 1 } ]
```

Monitors are listed left to right and named as macOS names them, so two monitors of
the same model share a name.

## Config and app control

### reload

```
$ osxlandctl reload
config applied: 84 binds
```

OsXLand already reloads the config within a second of saving it. `reload` is for when
you want to know the result: it waits for `xenith build` to finish (up to 60 s) and
prints how many keybinds applied, one `problem:` line per setting that was dropped,
or the Xenith error. When the build fails, the last good config stays in effect and
`reload` exits with 1.

### status

```
$ osxlandctl status
tiling: on
accessibility: granted
config: applied, 84 binds
xenith: /opt/homebrew/bin/xenith
command line tools: installed
updates: automatic, stable channel
```

Each line that has a problem says how to fix it, for example
`accessibility: missing: System Settings → Privacy & Security → Accessibility`.
`status` exits with 0 when everything is in place and 1 otherwise, so a script can
use it as a health check.

### version

```
$ osxlandctl version
OsXLand 0.30.1 (build 300199) com.jhayonline.OsXLand
```

The bundle id tells a release build (`com.jhayonline.OsXLand`) from a Debug build
(`com.jhayonline.OsXLand.debug`). Builds made with `scripts/build-debug.sh` also show
their source revision.

### update

OsXLand keeps itself up to date: it checks in the background, downloads a new
version on its own, and installs it once the Mac has been idle for a few minutes
(never while the screen is locked or a fullscreen app is in front). The notch says
when a version is ready and, after the restart, that OsXLand was updated.

`update` skips the wait:

```
$ osxlandctl update
OsXLand 0.30.1 is up to date
$ osxlandctl update
Found OsXLand 0.31.0; downloading and installing it, OsXLand restarts when it is done
```

When a version has already downloaded, `update` installs it straight away. Betas come
only with `general: { beta_updates: Some(true) }` in the config (`docs/config.md`).
A Nix install is updated by Nix, and a Debug build never updates itself; `update`
says so. A build made from source with `scripts/build-local.sh` only updates when
you run `update`, so it never replaces itself behind your back. `status` shows which
of these applies on its `updates:` line.

### timer

A countdown in the notch's ears, with a ring that empties as it runs. When it ends the
notch opens with "Timer done" and plays the Glass sound.

```
$ osxlandctl timer 25m
timer: 25:00 left of 25 min, ends at 14:05
$ osxlandctl timer add 5m
timer: 29:48 left of 30 min, ends at 14:10
$ osxlandctl timer
timer: 29:40 left of 30 min, ends at 14:10
$ osxlandctl timer cancel
timer stopped
```

A bare number is minutes (`timer 5`). `90s`, `1h30m`, `2:30` and `1:00:00` work too,
from 1 second to 24 hours. Starting a timer replaces the one running. The open notch
has the same controls: 1, 5, 10 and 25 minute presets, "+ 1 min" and stop.

### tray

The notch keeps files you drop on the right half of it (the left half is AirDrop), up to
12, newest first. The open notch shows them: drag one out to use it, double-click to
open it.

```
$ osxlandctl tray add ~/Desktop/report.pdf notes.txt
added 2 files to the tray
$ osxlandctl tray
/Users/you/Desktop/report.pdf
/Users/you/Projects/notes.txt
$ osxlandctl tray clear
tray cleared
```

The tray holds paths, not copies: a file you move or delete drops out of it.

### notch preview

`osxlandctl notch preview lock` plays the lock and unlock animation, and
`osxlandctl notch preview onboarding` replays the welcome tour shown on first run.

### restart

Quits OsXLand and opens the same app again. Like an update, it first saves where
every window is (the relaunch handoff, `docs/architecture.md`), so windows come back
on their workspaces. The reply comes before it quits.

## Exit codes and errors

| Code | Meaning |
|---|---|
| 0 | Done. Output, if any, is on stdout. |
| 1 | OsXLand refused or the command failed. The reason is on stderr. |
| 2 | Bad usage: an unknown option. The usage text follows on stderr. |
| 3 | OsXLand is not running (no socket). |

Mistakes are named precisely:

```
$ osxlandctl dispatch movefocus x
movefocus: direction must be l, r, u or d, not x
$ osxlandctl dispatch workspace 11
workspace: workspace must be 1–10, not 11
$ osxlandctl dispatch nope
unknown action nope. Run osxlandctl help
```

## Recipes

**Shell aliases for common moves.**

```sh
alias ws='osxlandctl dispatch workspace'
alias wsend='osxlandctl dispatch movetoworkspacesilent'
ws 3
wsend 5
```

**Jump to the workspace where an app lives.**

```sh
ws=$(osxlandctl -j clients | jq -r 'first(.[] | select(.bundleID == "com.spotify.client") | .workspace)')
[ "$ws" != "null" ] && osxlandctl dispatch workspace "$ws"
```

**Count windows on the current workspace.**

```sh
osxlandctl -j workspaces | jq '.[] | select(.visible) | .windows'
```

**Open an app and send it to a workspace.** `launchApp` opens it on the current
workspace; once its window exists, send it away:

```sh
osxlandctl dispatch launchApp com.apple.Notes
sleep 1
osxlandctl dispatch movetoworkspacesilent 8
```

For apps that should always open on one workspace, a `homes` rule in the config is
more reliable (`docs/config.md`).

**Fail early in a setup script.**

```sh
osxlandctl status >/dev/null || { osxlandctl status; exit 1; }
```

**Pause tiling around a screen recording.**

```sh
osxlandctl dispatch toggleTiling      # pause
# ... record ...
osxlandctl dispatch toggleTiling      # resume
```

**Launchers and hotkey tools.** Raycast script commands, LeaderKey, BetterTouchTool,
Karabiner-Elements and skhd can all run a shell command. Give them the full path,
since they may not read your shell profile:

```sh
~/.local/bin/osxlandctl dispatch workspace e+1
```

**Status bars.** A bar can call `osxlandctl -j workspaces` on demand, but for live
updates use OsXLand's state export and change hook (`docs/status-bar.md`), which
push changes instead of being polled. Click handlers can then call
`osxlandctl dispatch workspace N`.

## Talking to the socket directly

Anything that can open a Unix socket can drive OsXLand without the tool. Each
connection carries exactly one request and one reply:

1. Connect to `~/Library/Application Support/OsXLand/osxland.sock`.
2. Send a JSON object: `{"version": 1, "args": [...], "json": true|false}`. `args`
   are the words you would type after `osxlandctl`.
3. Close your write side (half-close) so OsXLand knows the request is complete.
4. Read until the connection closes. The reply is
   `{"ok": true|false, "output": "..."}`.

With `"json": true`, `output` is itself a JSON document in a string, so it is
decoded twice. In Python:

```python
import json, os, socket

def osxlandctl(*args, as_json=False):
    path = os.path.expanduser("~/Library/Application Support/OsXLand/osxland.sock")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect(path)
        s.sendall(json.dumps({"version": 1, "args": list(args), "json": as_json}).encode())
        s.shutdown(socket.SHUT_WR)
        reply = json.loads(s.makefile().read())
    if not reply["ok"]:
        raise RuntimeError(reply["output"])
    return json.loads(reply["output"]) if as_json else reply["output"]

print(osxlandctl("workspaces", as_json=True))
osxlandctl("dispatch", "workspace", "3")
```

OsXLand gives a client 2 seconds to send its request. A `reload` reply can take up to
a minute, while the config builds. A request whose `version` differs from the
app's is refused, so a client written for this protocol keeps working until the
protocol changes, and then says so instead of misbehaving.

## Troubleshooting

**`OsXLand is not running (no socket at …)`.** Start OsXLand. If it is running,
check its log for `control socket` lines (`docs/debugging.md`): the socket could not
be created, for example because the path is too long, which only happens with an
unusual home folder.

**`osxlandctl: command not found`.** Run `install` again from inside the app and
check that `~/.local/bin` is on your `PATH`.

**`tiling is paused; osxlandctl dispatch toggleTiling resumes it`.** Tiling is paused
(from the menu bar toggle or `toggleTiling`), and most actions do nothing while it
is.

**`OsXLand needs Accessibility …`.** Dispatches and queries need the window manager,
which starts once Accessibility is granted. `status` and `version` work before that.

**`osxlandctl speaks protocol N, OsXLand M`.** The `osxlandctl` you ran does not
match the running app, typically a copy left over from another build. Use the
linked one, which points into the app.

**A dispatch says `ok` but nothing happened.** `ok` means OsXLand accepted the
action, as if you had pressed its key. Some actions do nothing in some situations,
just as their keys do: for example a workspace switch while displays are still
settling after a monitor change, or `toggleMaximize` while the scratchpad is up.
OsXLand beeps in those cases.

## Differences from hyprctl

- **Ten workspaces, fixed.** `workspace` takes 1–10. There are no named or
  dynamically created workspaces; names come from the config.
- **Relative workspaces.** Only `e+1` and `e-1` are supported, meaning the next or
  previous occupied workspace on the current monitor. `+1` and `-1` (by number) are
  not.
- **`movewindow` swaps.** In OsXLand's BSP layout, moving a window in a direction
  swaps it with its neighbour.
- **`fullscreen` maximizes.** It fills the display within OsXLand; it is not macOS's
  separate full-screen space.
- **`exec` has no shell.** See [Running programs with exec](#running-programs-with-exec).
- **No titles, classes or addresses.** Windows are identified by macOS window
  number, app name and bundle id. Window titles are not reported.
- **No `keyword` or `setprop`.** Every setting comes from the config file; change it
  there and it reloads on save.
- **No event socket.** There is no stream of events to subscribe to. For live
  changes, use the state export and its hook (`docs/status-bar.md`).

The reference for maintainers, covering the source files, the wire format and how
the release signs the tool, is `docs/osxlandctl.md`.
