# OsXLand

A macOS desktop environment in the making: Hyprland-style tiling plus a dynamic notch.

Tiling window manager for macOS, inspired by Hyprland. It is an unsandboxed Swift/SwiftUI menu
bar app built on Accessibility plus private SkyLight APIs, so SIP stays on. The SUPER key is
Caps Lock by default (remapped to F18 through `hidutil`). It has BSP dwindle tiling, 10
workspaces with home monitors, scratchpad layers (a main one and custom ones with their own key),
and multi-monitor support.

## Hard rules

- `OsXLand.xcodeproj` is generated from `project.yml`. Run `xcodegen generate` after adding or
  removing files. Never hand-edit `project.pbxproj`. On a PR, regenerate and compare; stale
  hand-edited copies have dropped tests before.
- `TilingEngine` owns the BSP trees. Nothing else mutates a tree.
- Never compare a workspace number to 0. Use `ScratchpadID`: `isScratchpad(_:)` for "any
  scratchpad", an ID comparison for "this one". `ScratchpadIDUsageTests` scans for it.
- `Action` JSON wire keys are frozen, including legacy ones like `switchDesktop`. Never rename
  one. Config decoding drops only the bad keybind. Schema changes need a `ConfigMigration` step
  and `KeybindDecoderToleranceTests` updates.
- Ghost windows (closed while the app keeps running) keep their workspace. User-facing
  emptiness (menu bar, SUPER+F) ignores all hidden windows. Admission and move capacity ignore
  only hidden minus reserved. Suspect ghosts first on any occupancy bug.
- With Caps Lock as the SUPER key, macOS Modifier Keys settings must leave Caps Lock as
  "⇪ Caps Lock". Never advise "No Action"; it makes the key invisible to OsXLand.
- Keep the red shake error feedback (`FocusBorder.flashError`).
- No settings GUI. The one control is the menu bar on/off toggle (`App/StatusToggle.swift`).
  Every setting and every keybind comes from the Xenith config (`docs/config.md`); Swift ships no
  default keybinds, and OsXLand never writes the user's config.
- No comments in Swift code: no `//`, `///`, `/* */` or `// MARK:`. Put a reason the code can't
  show in `docs/` or the commit body.
- `Kino/` is a separate app with its own `project.yml`, macOS 26 and FFmpeg. Never link it into
  OsXLand or ship it in an OsXLand release: Homebrew's FFmpeg is GPL. It must also run without
  OsXLand, so it only talks to it through `osxlandctl`.
- Never launch through the Xcode debugger. Accessibility is not granted there.
- Intermittent bugs: no repro, no guess fix. Add `.notice` logs and confirm the cause first.
- Debug and release share `~/Library/Application Support/OsXLand/`. Back it up before any
  migration test.
- Only one OsXLand runs per user, Debug or release. Quit the running copy before launching
  another; a second copy waits 3 s and quits with one log line (`docs/debugging.md`).

## How to verify

```bash
git diff --check
plutil -lint OsXLand.xcodeproj/project.pbxproj
for s in scripts/*.sh; do bash -n "$s"; done
bash scripts/test-release-pipeline.sh
./scripts/test-isolated.sh --debug-variant                # full suite, ~2 min
./scripts/test-isolated.sh --debug-variant BSPTreeTests   # one class
Kino/scripts/test.sh                                      # only after a Kino change
```

The class argument must be a bare class name. A `OsXLandTests/` prefix runs 0 tests and exits
0, so check that `Executed N tests` is nonzero. Other traps, the Release universal build, and
the analyzer are in `docs/testing.md`. `swiftlint` is not installed; do not claim a lint pass.
Tests do not prove window behavior; say so if you did not check it live.

`xcodegen` (Homebrew) is required: `scripts/test-isolated.sh` regenerates the project from
`project.yml`.

Known failure, older than OsXLand's own changes (it fails on the first commit too):
`ForceInsertWindowFallbackTests.testARefusedSlotMovesTheWindowToTheNextOne` (2 assertions). Any
other failure is new.

## Doc map

- `docs/testing.md`: test harness traps, headless tests, Release build, analyzer, testing the
  update flow against a fake feed.
- `docs/laptop-debug-deployment.md`: `build-debug.sh` and the Debug app redeploy recipe.
- `docs/debugging.md`: log subsystems, `/usr/bin/log`, file log, debug recipes.
- `docs/release.md`: stable and beta channels, build numbers, What's New step,
  `scripts/release.sh`, failure recovery.
- `docs/architecture.md`: component map, ownership, threading, module layout.
- `docs/tiling-algorithm.md`: dwindle, smart insert, layout passes, drag classification.
- `docs/keybinds-and-actions.md`: Action wire format, frozen keys, decoder tolerance.
- `docs/coordinate-systems.md`: NSScreen vs CG origins. Read it before frame math.
- `docs/external-control.md`: `osxland://action/…` links for other apps; frozen link names.
- `OSXLANDCTL.md` (user guide) and `docs/osxlandctl.md` (reference): the `osxlandctl`
  command-line tool, its socket and dispatch names.
- `docs/status-bar.md`: `state.json`, the change hook and `osxland://` links for status bars.
- `docs/settings-polish.md`: hover rates, focus appearance defaults, window radius research.
- `docs/desktop-switching-notes.md`: why workspaces are virtual.
- `docs/notch.md`: the dynamic notch, its files, how it hooks into `WindowManager`.
- `Kino/README.md`: the Kino player: build, keys, how it works with OsXLand, window rules.
- `docs/config.md`: the Xenith config: writing one, how it loads, the JSON schema and actions.
  `examples/config/` is a whole working config.
- `plans/2026-11-01-architecture-assessment.md`: known problems, likely bugs, the refactor
  path, and what not to do. Read it before a refactor.
- Other `plans/`: dated plans. Their facts go stale.

Top-level layout: `OsXLand/` app source, `OsXLandTests/` unit tests, `scripts/` build, test and
release scripts, `Casks/` Homebrew cask, `osxlandctl/` the command-line client, `Kino/` the video and audio player (its own app), `tools/` standalone SkyLight probe, `examples/config/` an example Xenith
config.
