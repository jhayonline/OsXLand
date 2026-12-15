# Debug app deployment

How to build the signed Debug app and install it for live-behavior tests, on
this Mac or on a second test Mac.

## Quick local build, no Apple account

`./scripts/build-local.sh` builds the plain Debug `OsXLand.app` into
`build/local/Build/Products/Debug/`, signed with a self-signed "OsXLand Local"
certificate. The script makes that certificate in the login keychain the
first time. Because every build carries the same certificate, macOS keeps the
Accessibility permission across rebuilds; an ad hoc build (`CODE_SIGN_IDENTITY=-`)
looks like a new app each time and has to be granted again.

- The build runs only on the Mac that made it. Use the build below or
  `release.sh` for one to share.
- After switching an existing install from ad hoc to this certificate, grant
  Accessibility once more: `tccutil reset Accessibility com.jhayonline.OsXLand`,
  then open the app.
- If `build/local` still holds an ad hoc build, the first run can fail with
  "Embedded binary is not signed with the same certificate". Run it again.

## Build

`./scripts/build-debug.sh [Sparkle.xcframework]` builds the signed, universal
`OsXLand Debug.app` into `build/debug-canonical.noindex/Build/Products/Debug/`.

- Bundle id `com.jhayonline.OsXLand.debug`, product `OsXLand Debug`, no Sparkle.
- Info.plist `OsXLandSourceRevision` is `<sha12>+<content hash>` of the tree.
  The hash includes absolute paths, so a different worktree gives a different
  hash for the same source.
- It needs a cached Sparkle.xcframework, by default at
  `build/audit-harness/Sparkle.xcframework`. `build/` is ignored, so copy it
  into a fresh worktree. It also needs `rg`, plus `DEVELOPMENT_TEAM` and `OSXLAND_SIGN_ID` naming your
  Developer ID identity.

## Redeploy

The Debug app lives at `/Applications/OsXLand Debug.app`.

1. Build it. Note the executable sha256 and `OsXLandSourceRevision`.
2. Deploying to another Mac: tar only the one app, copy it over, extract into a
   staging directory, and run `codesign --verify --deep --strict` on it.
3. Stop every running OsXLand, Debug and release. Only one copy runs per
   user, so a copy left running makes the new one quit at launch. Find each
   exact pid with `pgrep -f` on the full executable path
   (`/Applications/OsXLand Debug.app/Contents/MacOS/OsXLand Debug` and
   `/Applications/OsXLand.app/Contents/MacOS/OsXLand`). Send `kill -TERM` to
   those pids only. Wait until `ps -p` shows each one gone. From the build
   that handles SIGTERM on, this is a normal quit: the copy puts hidden
   windows back and removes the Caps Lock remap before it exits. An older
   build dies at once and leaves the remap for the next launch.
4. Move the old bundle to `/Applications/.osxland-debug-previous` for rollback.
   Move the new one into place.
   Launch it with `/usr/bin/open`.
5. Verify the new pid's executable path, `OsXLandSourceRevision`, and the
   executable sha256. Check that the file log shows `AXIsProcessTrusted=true`
   and `started`. Both are `.debug` lines, so `log show` does not have them
   (see [debugging.md](debugging.md)). If there is no new pid, another copy
   was still running: the file log and `log show` have
   `OsXLand is already running (<bundle id>, pid <pid>)`
   ([debugging.md](debugging.md#osxland-quit-right-after-launch)).

Accessibility trust carries over because the signing identity and bundle id
do not change. Launch through Launch Services (`/usr/bin/open`); a binary
started directly from SSH reports untrusted.

Debug and release share `~/Library/Application Support/OsXLand/`, the
single-instance lock (`instance.lock`) included.
`config.json` there can be a symlink into iCloud Drive. Back up those files
before any migration test.

## Rollback

To the previous Debug build: stop it as in step 3, move
`/Applications/.osxland-debug-previous` back into place, and launch it with
`/usr/bin/open`.

To the release: stop the Debug app the same way, then run
`/usr/bin/open '/Applications/OsXLand.app'`. No preference reset, permission
change or reinstall is needed.

## Checking trust from SSH

The Debug app has `--check-accessibility` and `--request-accessibility`. Both
print a result and exit without starting the window manager. Run them through
Launch Services so the result is about the app and not the SSH session:

```sh
/usr/bin/open -n -W --stdout /tmp/osxland-ax.log --stderr /tmp/osxland-ax.err \
  '/Applications/OsXLand Debug.app' --args --check-accessibility
cat /tmp/osxland-ax.log
```

`--check-input-monitoring` works the same way and prints the keyboard
access check behind the physical Caps Lock read. It follows Accessibility;
see [debugging.md](debugging.md#super-ended-early-after-a-control-shortcut-81).

## Previewing the overlays

`--preview-overlays` shows every transient overlay with sample data in its
real panel: the switch HUD (a number and a custom name), the fullscreen HUD, a
saved and a failed status HUD, SUPER+K scrolled under a header, and the
workspace overview. It quits after 90 seconds. It starts no window manager,
event tap, AX or tiling, and it only reads the config. It is not shut out by
a running OsXLand. Quit the running OsXLand first anyway, or both menu bar
items show. `--glass-fallback` forces the
pre-macOS 26 blur on macOS 26 and later, with or without the preview. Both
flags exist only in builds that define `DEBUG`.

```sh
/usr/bin/open -n '/Applications/OsXLand Debug.app' --args --preview-overlays --glass-fallback
```
