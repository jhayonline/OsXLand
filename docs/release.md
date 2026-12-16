# Release pipeline

`scripts/release.sh` is the single entry point for a OsXLand release. It tests,
builds, signs, notarizes, publishes, updates Sparkle, and updates Homebrew. The
script stops on the first failed command; it does not offer a bypass for a
failed test, signature, notarization, or Gatekeeper check.

Releases run on the machine that holds the signing identity and the update
key (see Self-signed releases): today the MacBook in `~/software/personal/swift/OsXLand`.

## Self-signed releases

There is no Apple Developer ID yet, so releases use `--self-signed`:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
./scripts/release.sh --self-signed <version> [release-notes-file]
```

It runs every step below except Apple's: it signs with the "OsXLand
Self-Signed" certificate (override with `OSXLAND_SIGN_ID`), without a secure
timestamp, and skips notarizing, stapling, Gatekeeper and the Homebrew tap,
which doesn't exist yet. It needs no `DEVELOPMENT_TEAM`. It still checks that
the signature's designated requirement pins the certificate
(`certificate leaf = H"…"`): that is what lets macOS keep the Accessibility
grant from one version to the next.

What users see: the DMG downloads from the release page or the website, but
macOS blocks the first launch. They open it once, then System Settings →
Privacy & Security → Open Anyway (macOS 15 dropped Control-click → Open), or
run `xattr -dr com.apple.quarantine /Applications/OsXLand.app`. Updates come
through the updater, which checks the EdDSA signature and doesn't quarantine,
so only the first install has that step.

Two secrets live only in this Mac's login keychain. Back both up (a password
manager or an encrypted disk), never into the repository:

- The "OsXLand Self-Signed" certificate and private key (made 2026-12-16,
  valid to 2046). Keychain Access → My Certificates → export it as a .p12.
  Lose it and the next release has another signature: every user grants
  Accessibility again.
- The update key, made with Sparkle's `generate_keys` on 2026-12-16; its
  public half is `SUPublicEDKey` in `OsXLand/Info.plist`. Export it with
  `build/local/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x <file>`.
  Lose it and installed copies refuse every later update.

To restore on another Mac: import the .p12 into the login keychain with
`security import <file>.p12 -T /usr/bin/codesign`, and the update key with
`generate_keys -f <file>`.

Moving to a Developer ID later: drop `--self-signed` and set
`DEVELOPMENT_TEAM` and `OSXLAND_SIGN_ID`. The new certificate changes the
designated requirement, so users grant Accessibility once more.

## Channels

OsXLand has two update channels in one feed, `docs/appcast.xml` on `main`:

- **Stable**, the default. Released from `main`. Its appcast items have no
  channel, and each one rolls out over about 3.5 days.
- **Beta**, opt-in with `general: { beta_updates: Some(true) }` in the config.
  Released from `next` with `--beta`. Its items carry
  `<sparkle:channel>beta</sparkle:channel>`, and only an app whose
  `allowedChannels(for:)` returns `["beta"]` sees them. Its GitHub release is a
  prerelease, so `/releases/latest/download/OsXLand.dmg` always gives stable.

A beta version reads `0.30.0-beta.1` everywhere, the app included. Its final
is `0.30.0`.

The build number (`CFBundleVersion`, what Sparkle compares) is worked out from
the version, never counted:

```
major·1,000,000 + minor·10,000 + patch·100 + stage
stage = the beta number (1–98), or 99 for a final
```

| Version | Build |
| --- | --- |
| 0.29.1 | 290199 |
| 0.30.0-beta.1 | 300001 |
| 0.30.0-beta.2 | 300002 |
| 0.30.0 | 300099 |
| 0.30.1 | 300199 |
| 0.31.0-beta.1 | 310001 |

So a final outranks all its betas, and a stable hotfix never outranks the
next beta. `UpdateChannel.buildNumber(for:)` in the app does the same sum.

Fixes for stable go on `main` as a patch release, then get merged into `next`
the same day. Version bumps for betas stay on `next`: the Nix check compares
`main`'s cask with `main`'s `project.yml`.

## Experimental switches

A change to existing behavior (focus, placement, tiling) ships behind a
switch in Settings → Advanced → Experimental. Add an `ExperimentalFeature` to
`ExperimentalFeature.all` in `OsXLand/App/ExperimentalFeature.swift` with an
id, title, one-sentence summary, icon and `introducedIn` (`"0.30"`), and gate
the change on `ExperimentalSettings.shared.isOn(_:)`. The card and its search
entries appear once the list has one. The list is empty in 0.30.0: its beta
switches (`floatFilePanels`, `returnToLeftWindow`, `swapAcrossMonitors`)
became always on.

The default follows the build: on in any beta, off in the first stable of
`introducedIn` (0.30.x), and on from the next minor version (0.31.0-beta.1
and 0.31.0). A switch is stored in UserDefaults
(`OsXLandExperimental.<id>`) only once the user flips it, and that choice
then beats the default. Never rename a shipped id. Keep two or three at a
time; once a switch has been on for everyone for a cycle, drop it and keep
the behavior. A dropped switch's stored key is left alone and never read;
there is no cleanup step. Don't reuse its id.

## Before you release

Commit and push everything first: the script refuses a dirty checkout. There is
no What's New panel; after an update the notch says "OsXLand updated to X" once.

## Usage

A stable release starts from a clean `main` checkout at exactly `origin/main`.
A beta starts from a clean `next` checkout at exactly `origin/next`. Either
way there must be no local or remote `v<version>` tag and no GitHub Release
for that version.

Before a beta builds or pushes anything, `beta_preflight` checks what its
last step needs. `origin/next` must exist and match the checkout. `origin/main`
must have `docs/appcast.xml`, a channel-aware `Casks/osxland.rb` (with
`conflicts_with cask: "osxland@beta"`) and the beta channel code. The tap must
clone and accept a dry-run push. It lists every gap and stops. So the stable
release with the beta switch has to be on `main` before the first beta.

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export DEVELOPMENT_TEAM=<your Apple team ID>
export OSXLAND_SIGN_ID="Developer ID Application: <Your Name> (<team ID>)"
./scripts/release.sh <version> [release-notes-file]           # stable, from main
./scripts/release.sh --hotfix <version> [release-notes-file]  # stable, no phased rollout
./scripts/release.sh --beta <x.y.z-beta.N> [release-notes-file] # beta, from next
```

`--hotfix` skips the phased rollout, so every stable user is offered the fix
at their next daily check. Use it for a fix to real breakage in the stable
that just shipped. `--beta` refuses a version without `-beta.N`, and stable
refuses one with it.

If supplied, the release-notes file must exist and be nonempty. Set
`KEYCHAIN_PASSWORD` when the login keychain needs unlocking. Otherwise the
script requires the keychain to be unlocked already; it never prompts for a
secret. A locked keychain makes `codesign` fail with `errSecInternalComponent`.
Pick a `<version>` above the current `MARKETING_VERSION` in `project.yml`.

## Prerequisites

- `xcodegen`, `xcodebuild`, `xcrun`, `hdiutil`, `codesign`, `spctl`, `lipo`,
  `gh`, and `git` on `PATH`.
- Your Apple team (`DEVELOPMENT_TEAM`) and its Developer ID Application identity
  (`OSXLAND_SIGN_ID`) in the login keychain.
- A `notarytool` keychain profile named `OsXLand`.
- `gh` authenticated for `jhayonline/OsXLand`.
- Permission to push `main`, the final tag, and the Homebrew tap.

Commit all release content before starting. The pipeline intentionally refuses
a dirty checkout and verifies `origin/main` again immediately before it makes
the release commit.

## The eight steps

### 1. Bump the version

The script sets `MARKETING_VERSION` in `project.yml` and sets
`CURRENT_PROJECT_VERSION` to the build number worked out from the version
(see Channels). It stops if that number isn't above the current one.

### 2. Generate the project and resolve Sparkle

It regenerates the Xcode project, explicitly resolves packages into
`build/SourcePackages`, and requires both `Sparkle.xcframework` and
`generate_appcast`. Missing Sparkle artifacts are fatal.

### 3. Run isolated tests

The release gate calls `scripts/test-isolated.sh` with the resolved
`Sparkle.xcframework`. This builds a testable library instead of launching the
window-manager app host, and runs under an isolated home, cache, and temporary
directory. The script requires both a zero exit status and an XCTest summary
with zero failures.

### 4. Build, sign, package, and notarize

The Release build explicitly targets `arm64` and `x86_64`, uses the same
resolved package directory, and must report both architectures through `lipo`.
The pipeline re-signs Sparkle's nested code, signs the app last with the Release
entitlements, and verifies the signature. It then creates the DMG, submits it
to Apple, staples and validates the ticket, mounts the DMG read-only, and runs
both `codesign` and Gatekeeper verification against the packaged app. It then
copies the stapled `OsXLand-<version>.dmg` to
`build/appcast-staging/OsXLand.dmg` and validates that copy's ticket as well.
That copy is the only DMG the release uploads. The versioned file in `dist/` is
a local record only.

### 5. Generate and validate update metadata

Sparkle's `generate_appcast` runs on `build/appcast-staging/`, which holds only
`OsXLand.dmg` and a copy of `docs/appcast.xml` from `origin/main`, for both
channels. It adds a signed entry whose
download URL is `releases/download/v<version>/OsXLand.dmg`. It leaves older
entries alone because their archives are not in that folder. Do not point it at
`dist/`: with older DMGs beside the new one, it rewrites every old entry's URL
to the new tag, and those files do not exist there. It runs with
`--maximum-deltas 0` because the release uploads no delta files. A stable
release adds `--phased-rollout-interval 43200`: Sparkle splits users into seven
groups and offers the update to one more group every 12 hours. Only scheduled
checks wait; "Check for Updates" gets it at once. `--hotfix` leaves the
interval out. A beta adds `--channel beta` instead.

`generate_appcast` keeps three items per channel and drops older ones. The
pipeline verifies the short version, build number, stable download URL, and
EdDSA signature, and fails if the appcast lists any `.delta` file. It then
checks that the new item sits on the right channel with the right rollout, and
that every item of the other channel survived. One exception: a stable release
may drop beta builds below its own build number, except the newest beta. Beta
users see stable items too, so the new stable replaces them. The pipeline
prints the dropped builds. A stable release also updates
the in-repository Homebrew cask with the DMG SHA-256 and verifies the new
version, hash, and `v#{version}/OsXLand.dmg` URL.

### 6. Commit, push the branch, and publish the final tag

After fetching `origin` again and confirming it has not moved, the script
creates the `Released OsXLand v<version>` commit, pushes that exact commit to
`main` (stable) or `next` (beta), creates the annotated tag on that final
commit, and pushes the tag. A stable tag contains the final project version,
appcast, and cask metadata. A beta tag contains only the version: the feed
and the beta cask go to `main` in step 8.

### 7. Create the GitHub Release

The script creates the release from the already-pushed tag with `--verify-tag`
and uses either the supplied notes file or generated notes. A beta is created
with `--prerelease`, which keeps it out of GitHub's "latest". It uploads one
asset, `OsXLand.dmg`. The Sparkle appcast and the Homebrew cask point at it
under `releases/download/v<version>/`, and
`https://github.com/jhayonline/OsXLand/releases/latest/download/OsXLand.dmg`
stays a permanent download link. Releases up to v0.23.0 also carry
`OsXLand-<version>.dmg`, the same bytes. Leave those assets alone; the
v0.23.0 appcast entry and older casks still point at them.

### 8. Update the feed on `main` and the Homebrew tap

A stable release clones `jhayonline/homebrew-osxland` into a temporary
directory, copies the validated cask, commits `Updated OsXLand to v<version>`,
and pushes that commit to the tap's `main` branch.

A beta first checks out `origin/main` in a temporary worktree. It stops if
`main`'s appcast or casks changed since step 5. It copies the new appcast,
writes `Casks/osxland@beta.rb` from `main`'s `Casks/osxland.rb` (new name,
version and hash, `conflicts_with cask: "osxland"`), commits `Published OsXLand
v<version> to the beta channel`, and pushes it to `main`. This runs after the
GitHub release exists, so the feed never points at a missing DMG. It then
copies both casks to the tap, so `conflicts_with` holds both ways there, and
commits `Updated OsXLand Beta to v<version>`.

The official `Homebrew/homebrew-cask` `osxland` cask is bumped by Homebrew's
bot from the appcast. Its `livecheck` must skip items with a channel, or the
bot would ship a beta to every Homebrew user. That filter has to be merged
there before the first beta.

## Failure and recovery

Do not blindly rerun the script after a failure. It has no resume mode, and a
failure after step 1 leaves a deliberately dirty checkout. Inspect the exact
state first.

- **Before the step 6 push:** no public repository state has changed. Preserve
  useful logs or artifacts, then restore or replace the release checkout and
  restart from a clean `main` at `origin/main`.
- **After `main` was pushed but before the tag:** the release commit is public
  but untagged. Inspect `main` and finish the missing operation deliberately;
  do not rebuild different bytes under the same version.
- **After the tag was pushed but before the GitHub Release:** verify that the
  tag points to the release commit, then create the GitHub Release from that
  existing tag and upload `build/appcast-staging/OsXLand.dmg`, the stable copy of the exact
  notarized DMG. Do not upload the versioned file.
- **After the GitHub Release but before the tap push:** verify the published
  DMG hash, then update the tap with the already-validated cask.
- **A beta stopped in step 8 because `main`'s feed changed:** the beta is
  tagged and released but not in the feed. Merge the new item from
  `build/appcast-staging/appcast.xml` into `main`'s `docs/appcast.xml` by hand,
  write the beta cask, push, then update the tap.

Published tags and releases are immutable release history. Do not delete or
replace them to make a rerun pass. If published artifacts are wrong, fix the
cause and ship a new patch version.

Useful diagnostics include the tail printed from the test or build log and
`xcrun notarytool log <submission-id> --keychain-profile OsXLand` for a failed
notarization.

## Manual acceptance

As a separate acceptance gate before running this publishing script, install a
signed candidate built from the same commit on the target macOS version. Check
normal drag insertion, SUPER-held drag swapping,
directional focus and swap, workspace switching and moves, SUPER+T float
toggling, app quit/reopen, `osxlandctl update`, and the notch's
"OsXLand updated to X" after an update.
