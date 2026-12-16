# Terminal-first OsXLand

Date: 2026-12-15. Status: agreed, not started.

OsXLand drops its menu bar item, Settings window and onboarding screens and is
driven the way Hyprland is: a config file and a command-line tool. Decisions
made with the owner:

- Config language: **Xenith**, the owner's own language
  (`~/software/personal/rs/xenith`). OsXLand depends on it on purpose; it is
  Xenith's flagship user. Lua was the first pick and was dropped. What
  OsXLand needs from the language is in `OSXLAND.md` in the Xenith repo,
  which the Xenith session works through.
- The **notch stays**, configured from the file. It also shows config errors.
- First run: **no setup screens**. A terminal message, plus the one
  System Settings step macOS requires (Accessibility).
- The old UI is removed **last**, once the config covers every setting. Until
  then it stays as a hidden fallback.

## Phase 1: `osxlandctl` and the socket

Status: built 2026-12-16 (`docs/osxlandctl.md`). The "Allow other apps" switch below is now
`general.accept_links`; `restart` from Phase 3 came with it.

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

## Phase 2: the Xenith config

Xenith is compiled (Cranelift, linked with the system `cc`) and has no
interpreter, so the config is a small Xenith program, as xmonad's is a
Haskell one.

- `~/.config/osxland/` is a Xenith project (`xenith.toml`, `src/main.xen`).
- On save, OsXLand runs `xenith build` there, runs the program, and reads the
  one JSON document it prints to stdout: the whole config, with a
  `"schema": 1` field. That JSON is the only contract with Xenith; OsXLand
  never links Xenith or reads Xenith source.
- OsXLand ships a Xenith module `osxland` (`grab { bind, config, rule, emit }
  from "osxland"`) that builds the JSON, so configs never write it by hand.
  It lives in this repo and is installed to
  `~/Library/Application Support/OsXLand/xenith/osxland/`.
- A failed build never applies: the last good config stays, and Xenith's
  diagnostic (file, line, message, help) shows in the notch and in
  `osxlandctl reload`.
- Measured 2026-12-15 with xenith 0.1.0: the first ever build took about 3 s,
  a rebuild after an edit 0.17 s. Live reload is fine.
- Xenith must be installed (`brew install xenith`, which the cask depends on)
  and so must Xcode Command Line Tools, for `cc`. `osxlandctl status` checks
  both.
- The Xenith features this needs, in priority order, are in the Xenith repo's
  `OSXLAND.md`. The blocking ones: importing a library module from outside
  the project (with analyzer support), JSON diagnostics, interpolating any
  expression, integer literals that take their type from context, and
  struct field defaults. Read its checklist before starting this phase.
- The JSON schema becomes the single source of settings. `config.json` stops
  being written; `osxlandctl config export` writes a commented `main.xen`
  from today's settings once, so nothing is lost. Per-Mac display settings
  (`monitor-config.json`) move into the config, keyed by display name,
  with `OSXLAND_HOSTNAME` for per-Mac branches.
- The first launch with no config writes a commented starter project.
- `docs/config.md` documents the schema and the `osxland` module, like the
  Hyprland wiki.

## Phase 3: remove the UI

Status: done 2026-12-16. The menu bar logo toggle stays, by the owner's choice. Updates
have no windows: they install when idle, the notch reports them, `osxlandctl update`
checks now, and `general.beta_updates` picks the channel (`docs/architecture.md`).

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
