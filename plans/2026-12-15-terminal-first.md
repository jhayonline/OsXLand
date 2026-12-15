# Terminal-first OsXLand

Date: 2026-12-15. Status: agreed, not started.

OsXLand drops its menu bar item, Settings window and onboarding screens and is
driven the way Hyprland is: a config file and a command-line tool. Decisions
made with the owner:

- Config language: **Lua**, in `~/.config/osxland/osxland.lua`.
- The **notch stays**, configured from the file. It also shows config errors.
- First run: **no setup screens**. A terminal message, plus the one
  System Settings step macOS requires (Accessibility).
- The old UI is removed **last**, once the config covers every setting. Until
  then it stays as a hidden fallback.

## Phase 1: `osxlandctl` and the socket

A command-line tool, like `hyprctl`, talking to the running app.

- The app listens on a Unix socket,
  `~/Library/Application Support/OsXLand/osxland.sock`, mode 0600 so only the
  same user can connect. One JSON request and one JSON reply per connection.
- `osxlandctl` is a small Swift command-line target shipped inside the app at
  `Contents/MacOS/osxlandctl`. `osxlandctl install` links it into
  `~/.local/bin` (or `/usr/local/bin` when asked).
- Commands:
  - `dispatch <name> [args]`: any action. Names follow Hyprland where one
    exists (`movefocus l`, `swapwindow l`, `workspace 3`, `movetoworkspace 3`,
    `movetoworkspacesilent 3`, `togglefloating`, `togglesplit`, `fullscreen`,
    `exec <cmd>`), mapped onto the existing actions. The `osxland://` names
    keep working as aliases.
  - `workspaces`, `clients`, `activewindow`, `monitors`: text by default,
    `-j` for JSON. Built from the same snapshot as `state.json`.
  - `reload`, `version`, `status` (running, paused, Accessibility granted).
- The socket is always on. The "Allow other apps to control OsXLand" switch
  keeps governing `osxland://` links only.
- Tests: request parsing and the Hyprland-name mapping are pure and tested;
  the socket round trip gets one integration test.

## Phase 2: the Lua config

- Lua 5.4 (MIT) is vendored as C sources and built as a static library
  target from `project.yml`. Nothing to install.
- The file runs in a Lua state with only `string`, `table`, `math`, `utf8` and
  `os.getenv`: no `io`, no `os.execute`, no loading native code. `require`
  works for other files under `~/.config/osxland/`.
- Sketch of the API, final names settled while building it:

  ```lua
  osxland.config {
    super = "capslock",
    general = { gaps_in = 8, gaps_out = 8, focus_follows_mouse = true },
    decoration = { rounding = 10, border_color = "#00d5ff", dim_inactive = 0.2 },
    notch = { enabled = true, open_on_hover = true, screenshots = true },
  }

  osxland.bind("SUPER", "H", "movefocus", "l")
  osxland.bind("SUPER SHIFT", "H", "swapwindow", "l")
  for i = 1, 9 do
    osxland.bind("SUPER", tostring(i), "workspace", i)
    osxland.bind("SUPER SHIFT", tostring(i), "movetoworkspace", i)
  end

  osxland.rule({ app = "com.apple.finder" }, { float = true })
  osxland.workspace(3, { name = "chat", monitor = "DELL U2720Q" })
  osxland.exec_once("open -a Ghostty")
  ```

- Saving the file reloads it live. A bad file never applies: the last good
  config stays, the notch shows the error in red with the file and line, and
  `osxlandctl reload` prints it.
- The Lua file becomes the single source of settings. `config.json` stops
  being written; `osxlandctl config export` writes a commented `osxland.lua`
  from today's settings once, so nothing is lost. Per-Mac display settings
  (`monitor-config.json`) move into `osxland.monitor { … }` blocks keyed by
  display name.
- The first launch with no `osxland.lua` writes a commented starter file.
- `docs/config.md` becomes the reference for every option, like the Hyprland
  wiki.

## Phase 3: remove the UI

- Delete the menu bar item, the Settings window, the onboarding and tutorial
  screens, the practice helper app and Sparkle's update UI.
- OsXLand runs as a background agent with no Dock icon or menu bar item.
  Start at login comes from the config (`autostart = true`) through the
  existing login item code.
- Without Accessibility, OsXLand opens the right System Settings pane, shows a
  short note in the notch, logs it, and `osxlandctl status` explains the step.
- The Restart menu item becomes `osxlandctl restart`.

## Keep in mind

- `config.json` keys and `Action` wire keys stay readable for the one-time
  export; after Phase 2 nothing writes them.
- Ghost windows, `ScratchpadID` and the other rules in `CLAUDE.md` are
  untouched: this is a change of front end, not of the tiling engine.
- Each phase ships on its own and leaves OsXLand fully usable.
