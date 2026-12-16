# Control from other apps

From a terminal or a script, `osxlandctl` (`docs/osxlandctl.md`) runs the same actions
over a local socket without `accept_links`, and also reports state.

Other apps can run OsXLand actions by opening a `osxland://action/…` link.
Anything that can run a shell command works: BetterTouchTool, LeaderKey,
Raycast, Karabiner-Elements, a hotkey daemon, a script.

```sh
open -g 'osxland://action/cycleWorkspace?delta=1'
```

`-g` keeps the calling app in front.

## Turning it on

Set `general: { accept_links: true }` in the config. It is off by default. While it is off,
every action link is ignored.

## Links

A link runs exactly like the keybind for the same action. While tiling is
paused, only `toggleTiling`, `showKeybinds` and `showWorkspaceOverview` run.
While a display transition is pending, a workspace action, `restoreLayout` and
`retileAll` are dropped with a beep, as is `toggleMaximize`. A workspace action closes the scratchpad first, except
`moveToNextEmptyWorkspace` and `toggleMaximize`, which beep and do nothing while it is up.

| Link | Does |
|---|---|
| `focusDirection?dir=left` | focus the window to the left (`left`, `right`, `up`, `down`) |
| `swapDirection?dir=left` | swap with the window to the left |
| `resizeDirection?dir=left` | move the nearest split one step left |
| `moveWindowToMonitor?dir=left` | move the window to the monitor on the left |
| `switchWorkspace?n=3` | go to workspace 3 (1–10) |
| `moveToWorkspace?n=3` | send the window to workspace 3 |
| `moveToWorkspaceAndFollow?n=3` | send the window to workspace 3 and go there |
| `cycleWorkspace?delta=1` | next occupied workspace on this monitor (`-1` for previous) |
| `cycleWindowFocus?delta=1` | focus the next tile clockwise on this workspace, wrapping (`-1` for counterclockwise) |
| `toggleFloating` | float or tile the focused window |
| `toggleSplit` | flip the split direction |
| `showKeybinds` | open the keybind list (SUPER+/) |
| `showWorkspaceOverview` | open the workspace overview |
| `focusMenuBar` | move the pointer to the menu bar |
| `focusFloating` | cycle focus through floating windows |
| `moveToNextEmptyWorkspace` | move the window to the next empty workspace |
| `toggleMaximize` | fill the display with the window, or put it back |
| `closeWindow` | close the focused window |
| `toggleScratchpad` | show or hide the scratchpad |
| `moveToScratchpad` | send the window to the scratchpad |
| `toggleTiling` | pause or resume tiling |
| `restoreLayout` | restore the saved layout |
| `retileAll` | retile every workspace |

Each link starts with `osxland://action/`. Names and `dir` values ignore
case. Extra query keys are ignored, so a tool can tag its links. A wrong
name, a missing or repeated argument, or a value out of range does nothing
and logs `osxland:// link not understood: <link>` at `.notice`
(`docs/debugging.md` has the log commands).

The names are frozen once shipped, the same as the keybind JSON keys. They
are the action names, not the legacy JSON keys: use `switchWorkspace`, not
`switchDesktop`.

### Not available

`runCommand`, `launchApp`, `saveLayout` and `toggleCustomScratchpad` have no
link. A web page can open a `osxland://` link once the browser asks you, so
no link may run a program or overwrite saved state. A custom scratchpad's
key launches its apps when they are not running.

## Examples

**Trackpad swipes.** OsXLand has its own three-finger swipe, on by
default: `input: { swipe_between_workspaces: false }` turns it off. A quick flick
switches straight to the next or previous workspace on the focused
display, with no overview. A slower swipe, or one that stays down, opens
the workspace overview there: keep sliding to pick any of the ten, which
wrap, and lift to switch. Lifting on the current workspace, or Esc,
switches nothing. The direction is Inverted (the selection moves with your
fingers, the default) or Natural (the cards move with your fingers, so
left brings up the next workspace), set with `natural_swipe` in `input`. It needs no
permission beyond Accessibility. It does nothing while macOS three-finger
drag is on. macOS's own three-finger swipe between full-screen apps, or
between pages, still fires with it, and OsXLand shows a one-time
notice for each kind it finds. Move the macOS swipe to four fingers (or
two, for pages).

For a plain one-step cycle on another finger count or gesture, use a tool
such as BetterTouchTool with a "run terminal command" action on a swipe
left and right. A
BetterTouchTool three-finger swipe and the built-in one would both fire,
so use one or the other:

```sh
open -g 'osxland://action/cycleWorkspace?delta=1'    # swipe left
open -g 'osxland://action/cycleWorkspace?delta=-1'   # swipe right
```

These links step on the display under the cursor, as the SUPER keys do.

**A mouse wheel or side buttons.** Point a mouse tool's two actions at the
focus cycle. Scrolling up walks clockwise through the tiles and scrolling
down walks counterclockwise:

```sh
open -g 'osxland://action/cycleWindowFocus?delta=1'    # wheel up
open -g 'osxland://action/cycleWindowFocus?delta=-1'   # wheel down
```

A tool that sends keystrokes can send SUPER+] and SUPER+[ instead, the
default keys for Focus Next Window and Focus Previous Window.

**LeaderKey or Raycast.** Give a key sequence or a script command any line
from the table:

```sh
open -g 'osxland://action/switchWorkspace?n=4'
open -g 'osxland://action/toggleScratchpad'
```

## Status bar links

The two older links, `osxland://workspace?n=4` and
`osxland://focus?workspace=4`, run with either this setting or the status
bar export on. See `docs/status-bar.md`.
