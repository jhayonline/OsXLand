# OsXLand

### Bring Hyprland to macOS.

OsXLand turns your Mac into a keyboard-driven desktop environment: Hyprland-style tiling,
workspaces and scratchpads, with a dynamic notch on the way. It runs on macOS 13+ with System
Integrity Protection left on.

> [!NOTE]
> OsXLand is at the start of its road: tiling and the notch work today, a config language and
> more are next. There are no releases yet, so build it
> from source.

## The five keys to know

The SUPER key is Caps Lock out of the box. Hold it like a modifier.

| Keys | What happens |
|------|--------------|
| <kbd>SUPER</kbd> + <kbd>H</kbd> <kbd>J</kbd> <kbd>K</kbd> <kbd>L</kbd> or arrows | Move between windows |
| <kbd>SUPER</kbd> + <kbd>Shift</kbd> + <kbd>H</kbd> <kbd>J</kbd> <kbd>K</kbd> <kbd>L</kbd> or arrows | Swap windows around |
| <kbd>SUPER</kbd> + <kbd>1</kbd>–<kbd>9</kbd>, <kbd>0</kbd> | Jump to workspace 1–9, or 10 |
| <kbd>SUPER</kbd> + <kbd>Return</kbd> | Open Terminal |
| <kbd>SUPER</kbd> + <kbd>/</kbd> | Show every keybind |

Most people have these down in a few minutes. Forgot one? <kbd>SUPER</kbd> + <kbd>/</kbd> lists
every shortcut, and you can type to filter it. When you want more, every keybind is remappable
and you can point keys at your own scripts.

## Build from source

You need Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```sh
git clone git@github.com:jhayonline/OsXLand.git
cd OsXLand
./scripts/build-debug.sh
```

Grant Accessibility access when asked (System Settings → Privacy & Security → Accessibility).
Don't run it from the Xcode debugger, where Accessibility access is not granted.

> [!IMPORTANT]
> With Caps Lock as your SUPER key, leave Caps Lock set to **"⇪ Caps Lock"** in System Settings →
> Keyboard → Keyboard Shortcuts → Modifier Keys. Do not set it to "No Action". OsXLand remaps
> Caps Lock to F18 itself.

## For Hyprland folks

You'll feel at home. The differences are mostly macOS being macOS.

| In Hyprland | In OsXLand |
|-------------|------------|
| Dwindle&nbsp;layout | BSP dwindle. New windows split the focused one, and <kbd>SUPER</kbd> + <kbd>E</kbd> flips the split direction. |
| Workspaces | Ten virtual workspaces on keys 1–9 and 0. macOS has no public API for this, so OsXLand keeps its own and hides the other workspaces' windows when you switch. |
| Special&nbsp;workspace | The scratchpad, on <kbd>SUPER</kbd> + <kbd>S</kbd>. Named special workspaces are custom scratchpads: each holds its apps and has its own key. |
| Fullscreen | <kbd>SUPER</kbd> + <kbd>F</kbd> fills the display over the workspace. Native macOS fullscreen spawns its own Space and wrecks the layout, so OsXLand does not use it. |
| `follow_mouse` | Focus follows mouse, on by default, with an adjustable hover rate. |
| `SUPER` | The SUPER key. Caps Lock by default. |
| `hyprland.conf` | Settings, saved as JSON at `~/Library/Application Support/OsXLand/config.json`. The schema is in [Keybinds and actions](docs/keybinds-and-actions.md). |
| `exec`&nbsp;binds | Settings → Keys → Add → Command… binds a chord to any program or script. It runs directly, not through a shell, so keep pipes and redirects inside a script. |
| `superctl`&nbsp;`dispatch` | [`osxland://action/…` links](docs/external-control.md), once you turn on "Allow other apps to control OsXLand". |

Dragging works too. Drag a tiled window by its title bar onto another tile's edge to insert it
there, or hold SUPER while dragging to swap the two. The tile can be on another monitor, and an
empty workspace there takes the window whole.

## Docs

- [Architecture](docs/architecture.md): subsystems, ownership rules, threading
- [Tiling algorithm](docs/tiling-algorithm.md): BSP dwindle, smart insert, two-pass layout
- [Keybinds and actions](docs/keybinds-and-actions.md): the `Action` enum and its JSON schema
- [Status bars](docs/status-bar.md): `state.json`, the change hook and `osxland://` links for sketchybar, turned on by hand in `monitor-config.json`
- [Control from other apps](docs/external-control.md): `osxland://action/…` links for BetterTouchTool, Raycast and scripts
- [Debugging](docs/debugging.md): Console filters, verbose logging, common recipes

## Testing

```sh
./scripts/test-isolated.sh --debug-variant
```

## Credits

OsXLand takes after:

- [Hyprland](https://hyprland.org): the Wayland compositor it is modelled on
- [yabai](https://github.com/asmvik/yabai), [AeroSpace](https://github.com/nikitabobko/AeroSpace)
  and [Amethyst](https://github.com/ianyh/Amethyst): macOS tiling window managers
- [skhd](https://github.com/asmvik/skhd): hotkey daemon

## License

[MIT](LICENSE). If code from GPL-licensed projects is added later, the project's license will
change to match, and this section will say so.
