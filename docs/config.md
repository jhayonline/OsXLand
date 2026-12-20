# The Xenith config

OsXLand's config is a Xenith program. This file is the contract between OsXLand and the
`osxland` Xenith library (`xenith/osxland/`). Xenith's side is in
`~/software/personal/rs/xenith/OSXLAND.md`.

## Where things live

| What | Path |
| --- | --- |
| The config | `~/.config/osxland/` (`$XDG_CONFIG_HOME/osxland`, or `$OSXLAND_CONFIG_DIR`) |
| Its entry file | `~/.config/osxland/src/main.xen` |
| The library | `~/Library/Application Support/OsXLand/xenith/osxland`, copied from the app bundle at every load when it differs |
| The library's source | `xenith/osxland/` in this repo, bundled as the `osxland` folder resource |

The config's `xenith.toml` names the library with a path dependency. OsXLand never writes the
config: you write it yourself.

## Writing your config

[`examples/config/`](../examples/config/) is a whole working config. Copy it and edit it:

```sh
mkdir -p ~/.config/osxland
cp -R examples/config/. ~/.config/osxland/
```

`xenith.toml` points at the library OsXLand copies out at launch:

```toml
[dependencies]
osxland = { path = "~/Library/Application Support/OsXLand/xenith/osxland" }
```

`src/main.xen` returns `emit(Config { ... });`. Leave out any field to keep its default:

```xen
grab { Config, Bind, emit } from "osxland";

function main() -> i32 {
    return emit(Config {
        general: { gaps_in: 8, gaps_out: 8 },
        binds: [
            { mods: [Super], key: Return, action: App("Terminal") },
            { mods: [Super], key: H, action: MoveFocus(Left) },
        ],
    });
}
```

`launch_at_login` is left alone unless the config sets it: `general: { launch_at_login:
Some(true) }` turns it on, `Some(false)` turns it off, and leaving it out keeps whatever macOS has.

`beta_updates` works the same way: `general: { beta_updates: Some(true) }` gets beta releases,
`Some(false)` only stable ones, and leaving it out keeps the last choice (a beta build starts on
betas). OsXLand updates itself in the background; `osxlandctl update` checks now
(`OSXLANDCTL.md`).

Save it and OsXLand reloads within a second. With no config there are no keybinds, and a banner
under the notch says where to write one. SUPER + / lists the binds the config set.

## How a load works

`XenithConfigCoordinator` watches `~/.config` with FSEvents and reloads when a `.xen` or `.toml` file
under the config changes. It ignores `target/` and dotfiles (editor swap files). A load, in
`XenithConfigLoader`:

1. No `xenith.toml`: the config is absent. OsXLand binds no keys and shows a banner.
2. `xenith` not on the search path: a banner says to install it.
3. `xenith --version` below 0.5.0: a banner says to run `brew upgrade xenith`.
4. `xenith build --message-format json` in the config folder, with a 60 s limit. A compile error
   becomes a banner such as `main.xen:7:20: unknown field ... (did you mean gaps_out?)`.
5. The built program runs with `XENITH_MESSAGE_FORMAT=json` and a 5 s limit. Its stdout is the
   document below.
6. `XenithConfigDocument` decodes it and `XenithTranslation` turns it into `XenithSettings`. A bad
   bind, rule or colour is dropped and named in a yellow banner; the rest applies.

Any failure keeps the last good settings. A rebuild after an edit takes about 0.2 s; the first ever
build about 1 to 3 s.

`UserConfig.applyXenith` sets the settings without saving them, and `reloadFromDisk` applies them
again, so a `config.json` change can't undo the Xenith config. `config.json` no longer holds
keybinds. OsXLand still saves its own state there, such as the on/off switch from the menu bar
toggle.

## The document, schema 1

`encode` writes field names as keys, a `None` field is left out, a unit variant is `"Name"` and a
variant with a value is `{"Name": value}`. Every section is always present because the library
gives every field a default.

```json
{"schema":1,
 "input":{"super_key":"CapsLock","double_tap_super_toggles_caps_lock":false,"focus_follows_mouse":true,
          "hover_rate_hz":120,"swipe_between_workspaces":true,"natural_swipe":false},
 "general":{"gaps_in":8,"gaps_out":8,"keep_cursor_on_workspace_switch":false,
            "keep_floating_in_front":false,"restore_layout_on_launch":false},
 "decoration":{"focus":"Lens","focus_color":"#000000","floating_color":"#888888","rounding":12,
               "border":false,"border_color":"#ffffff","flash_on_focus":true,"animate":true,
               "dim_inactive":true,"dim_strength":0.135,"fade_seconds":0.13},
 "notch":{"enabled":true,"open_on_hover":true,"screenshots":true,"airdrop":true,"media":true,"calendar":true,"volume":true,"brightness":true,"battery":true,"recording":true,"calls":true,"camera":true,"microphone":true,"timer":true,"downloads":true,"tray":true,"lock":true,"haptics":true},
 "binds":[{"mods":["Super","Shift"],"key":"H","action":{"SwapWindow":"Left"}},
          {"mods":["Super"],"key":"Return","action":{"App":"Ghostty"}},
          {"mods":["Super"],"key":"F","action":"Maximize"},
          {"mods":["Super","Shift"],"key":"Return","action":{"Exec":{"run":"open -na Ghostty","label":"New terminal"}}}],
 "rules":{"homes":[{"app":"com.spotify.client","workspace":9}],
          "floating":[{"app":"com.apple.finder","float":true,"title_contains":"Info"}],
          "never_tile":["com.apple.FaceTime","com.apple.systempreferences"]},
 "workspace_names":{"1":"code"},
 "animations":{"workspace_switch":"Slide","workspace_switch_ms":220}}
```

- `mods` is a list of `Super`, `Shift`, `Ctrl`, `Alt`, `Cmd`.
- `key` is a `Key` variant name: `A`–`Z`, `Digit0`–`Digit9`, `F1`–`F20`, `Return`, `Space`, `Tab`,
  `Escape`, `Backspace`, the `Arrow*` keys and the punctuation names in the library.
- An app (`App`, `homes`, `floating`, `never_tile`) is a bundle id, or a name looked up in
  `/Applications`, `/System/Applications` and `~/Applications`.
- `animations.workspace_switch` is `Cut` (the default) or `Slide`. A slide pictures the
  workspace you leave and slides it out as the next one comes in, over `workspace_switch_ms`
  (50–1000, default 220). It covers SUPER+number and `CycleWorkspace`; other switches cut. It
  needs macOS 14 and Screen Recording, and a config that asks for it without them names the
  missing piece as a problem. When a picture takes over 250 ms the switch happens without it.
  `docs/architecture.md` has how it works.
- `notch.media` and `notch.calendar` choose what the open notch shows; with both off it doesn't
  open. `notch.volume` and `notch.brightness` let the notch take those keys and show the level
  in place of macOS's HUD. `notch.battery` shows charging, charged and low battery.
  `notch.recording` shows a red dot and the elapsed time while the screen is recorded,
  `notch.calls` the calling app and the call's length, and `notch.camera` and
  `notch.microphone` a glyph while either is in use. `notch.timer` and `notch.tray` show the
  timer and the file tray in the open notch, `notch.downloads` shows downloads in progress,
  `notch.lock` animates locking and unlocking, and `notch.haptics` plays trackpad feedback.
  All default to `true`, and an older config without them gets them. `docs/notch.md` has
  the details.
- A schema newer than `XenithConfigDocument.supportedSchema` is refused, and the last good config stays.

### Actions

| Xenith | OsXLand `Action` |
| --- | --- |
| `MoveFocus(d)`, `SwapWindow(d)`, `Resize(d)`, `MoveToMonitor(d)` | `focusDirection`, `swapDirection`, `resizeDirection`, `moveWindowToMonitor` |
| `CycleFocus(n)`, `CycleWorkspace(n)` | `cycleWindowFocus`, `cycleWorkspace` |
| `Workspace(n)`, `MoveToWorkspace(n)`, `MoveToWorkspaceAndFollow(n)` | `switchWorkspace`, `moveToWorkspace`, `moveToWorkspaceAndFollow` (1–10) |
| `MoveToEmptyWorkspace` | `moveToNextEmptyWorkspace` |
| `ToggleFloating`, `ToggleSplit`, `Maximize`, `Close` | `toggleFloating`, `toggleSplit`, `toggleMaximize`, `closeWindow` |
| `FocusFloating`, `FocusMenuBar` | `focusFloating`, `focusMenuBar` |
| `Scratchpad`, `MoveToScratchpad`, `CustomScratchpad(n)` | `toggleScratchpad`, `moveToScratchpad`, `toggleCustomScratchpad` |
| `ShowKeybinds`, `Overview` | `showKeybinds`, `showWorkspaceOverview` |
| `ToggleNotch` | `toggleNotch`: opens the notch on the pointer's screen, or closes it |
| `PauseTiling`, `SaveLayout`, `RestoreLayout`, `RetileAll` | `toggleTiling`, `saveLayout`, `restoreLayout`, `retileAll` |
| `App(name)` | `launchApp(bundleID:)` |
| `Exec({ run, label })` | `runCommand(label:command:)`, no shell, as in `CommandRunner` |

## Changing the schema

Add a field with a default in `lib.xen`, decode it in `XenithConfigDocument`, map it in
`XenithTranslation` and `UserConfig.assignXenith`, and show it in `examples/config/` if people
will want it. A field that
removes or changes meaning needs `schema` raised and `supportedSchema` raised with it. The
`Action` JSON wire keys in `config.json` are a separate contract and stay frozen.
