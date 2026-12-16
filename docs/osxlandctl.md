# osxlandctl

`osxlandctl` drives the running OsXLand from a terminal, the way `hyprctl` drives
Hyprland. It ships inside the app at `OsXLand.app/Contents/MacOS/osxlandctl`.
This is the maintainer reference; the user guide is [`OSXLANDCTL.md`](../OSXLANDCTL.md).

```sh
/Applications/OsXLand.app/Contents/MacOS/osxlandctl install   # links ~/.local/bin/osxlandctl
osxlandctl dispatch workspace 3
osxlandctl -j clients | jq '.[] | select(.focused)'
```

`install --system` links `/usr/local/bin/osxlandctl` instead (may need `sudo`). The
link points into the app, so an update brings a matching `osxlandctl` with it.
`help` and `install` work without OsXLand running; every other command needs it.

## Commands

| Command | Does |
|---|---|
| `dispatch <action> [args]` | run an action, exactly as its keybind would |
| `workspaces` | workspaces with a window or on screen |
| `clients` | every window OsXLand manages: workspaces and scratchpads |
| `activewindow` | the focused window, or `no focused window` (`{}` with `-j`) |
| `monitors` | displays and the workspace each shows |
| `reload` | rebuild and apply the config; prints the result or the Xenith error |
| `status` | tiling on or paused, Accessibility, config, Xenith, Command Line Tools, how updates arrive |
| `version` | the running app's version, build, bundle id and source revision |
| `restart` | quit and reopen OsXLand |
| `update` | check for an update now and install it (`docs/architecture.md`, "Updates") |
| `timer [<duration>\|add <duration>\|cancel]` | start, extend or stop the notch timer; with no argument, show it. A bare number is minutes; `90s`, `25m`, `1h30m`, `2:30` and `1:00:00` work too, from 1 s to 24 h |
| `tray [list\|add <files>\|clear]` | list, fill or empty the notch's file tray. The client makes relative paths absolute before sending them |
| `notch preview lock\|onboarding` | play the lock and unlock animation, or the first-run tour |
| `help` | the usage text |

`-j` (or `--json`) before the command prints JSON for the four queries. Text output
is for people and may change; scripts should use `-j`, whose keys only grow.
Window titles are not reported, as in `state.json` (`docs/status-bar.md`).

Exit codes: 0 done, 1 refused or failed (the reason is on stderr), 2 bad usage,
3 OsXLand is not running. `status` exits 1 when something it checks is missing.

## Actions

Hyprland's dispatcher names work where OsXLand has the same action:

| `dispatch …` | OsXLand action |
|---|---|
| `movefocus l\|r\|u\|d` | `focusDirection` |
| `swapwindow l\|r\|u\|d`, `movewindow l\|r\|u\|d` | `swapDirection` |
| `movewindow mon:l\|r\|u\|d` | `moveWindowToMonitor` |
| `workspace 1-10` | `switchWorkspace` |
| `workspace e+1`, `workspace e-1` | `cycleWorkspace` (next or previous occupied, on this monitor) |
| `movetoworkspace 1-10` | `moveToWorkspaceAndFollow` |
| `movetoworkspacesilent 1-10` | `moveToWorkspace` |
| `movetoworkspace empty` | `moveToNextEmptyWorkspace` |
| `movetoworkspace special`, `movetoworkspacesilent special` | `moveToScratchpad` |
| `togglefloating`, `togglesplit` | `toggleFloating`, `toggleSplit` |
| `fullscreen` | `toggleMaximize` |
| `killactive` | `closeWindow` |
| `cyclenext`, `cyclenext prev` | `cycleWindowFocus 1`, `-1` |
| `togglespecialworkspace` | `toggleScratchpad` |
| `togglespecialworkspace <name>` | `toggleCustomScratchpad`, by config name or 1-based position |
| `exec <command>` | `runCommand` |

Every `osxland://action/` name (`docs/external-control.md`) is also accepted, with its
argument positional: `dispatch switchWorkspace 3`, `dispatch cycleWorkspace -1`,
`dispatch resizeDirection l`. So are the actions links leave out: `launchApp <bundle id>`,
`saveLayout`, `toggleCustomScratchpad <name>`, `showWindowRules`, `toggleNotch`. Names
ignore case; directions take `l`/`left` and so on.

`exec` runs without a shell, like a `runCommand` keybind
(`docs/keybinds-and-actions.md`). One argument is used as the command line, so
`exec 'open -a "Visual Studio Code"'` works; several arguments are quoted one by one,
so `exec open -a "Visual Studio Code"` works too. Point it at a script for pipes or
`$VAR`.

A dispatch follows the keybind's rules: while tiling is paused only `toggleTiling`,
`showKeybinds` and `showWorkspaceOverview` run, and anything else is refused with
exit 1. The `accept_links` setting governs `osxland://` links only; the socket is always on.

## The socket

`~/Library/Application Support/OsXLand/osxland.sock`, mode 0600, created at launch
(before Accessibility is granted, so `status` can explain it) and removed at quit.
The server also checks that the peer runs as the same user (`getpeereid`). Debug and
release share the path, as only one copy runs (`docs/debugging.md`).

One connection carries one request and one reply, each a JSON object, and the client
half-closes after its request:

```json
{"version": 1, "args": ["dispatch", "workspace", "3"], "json": false}
{"ok": true, "output": "ok"}
```

The app parses `args`, so the client stays thin and any language can speak it. A
`version` other than the app's is refused, which is why the linked `osxlandctl`
points into the app bundle. The client waits up to 75 s, since `reload` waits for
`xenith build` (60 s limit); the server gives a peer 2 s to send.

## Source

| File | Role |
|---|---|
| `OsXLand/Control/ControlProtocol.swift` | wire types, socket path, usage text; compiled into the app and the tool |
| `OsXLand/Control/ControlCommand.swift` | parses `args`; Hyprland names and aliases onto `Action` |
| `OsXLand/Control/ControlQueries.swift` | `workspaces`, `clients`, `activewindow`, `monitors` from `StatusSnapshot` |
| `OsXLand/Control/ControlReports.swift` | `version`, `status` and `reload` replies |
| `OsXLand/Control/ControlServer.swift` | the socket |
| `OsXLand/App/AppDelegate.swift` | `handleControl` runs a parsed command |
| `osxlandctl/main.swift` | the client and `install` |

The server is not started when the app runs as the XCTest host, so a test run never
takes the running app's socket. `scripts/release.sh` signs `osxlandctl` with the
hardened runtime and checks that it is universal. The Homebrew cask can link it with
`binary "#{appdir}/OsXLand.app/Contents/MacOS/osxlandctl"` from the first release that ships it.
