# Study notes: now playing and media plumbing

> **Provenance.** Clean-room study notes, made 2026-12-15. An agent read DynamicNotch's source
> (GPLv3, https://github.com/jackson-storm/DynamicNotch) and wrote these notes in prose only:
> no code, and none of DynamicNotch's own type or function names. OsXLand's implementation is
> written from these notes, without its authors having DynamicNotch's source open. Apple API
> names, third-party project names, public endpoints and numbers are facts and appear as such.
> Items marked "uncertain" were not verified.

## Summary

- All system-wide now-playing data comes from one third-party component, **mediaremote-adapter**
  by Jonas van den Berg (ungive), BSD-3-Clause, v0.7.3. The app runs the system `/usr/bin/perl`
  as a long-lived child process. Perl loads the adapter framework, and the framework talks to
  Apple's private MediaRemote framework. Because the MediaRemote client is then an Apple-signed
  platform binary, this gets around the macOS 15.4+ rule that blocks unentitled apps from
  reading now-playing info. Data comes back on stdout as one JSON object per line.
- Commands go through a chain: MediaRemote send-command functions called directly in-process,
  then a one-shot perl adapter process if that fails, then synthesized hardware media-key events.
  Separately, a per-app "bridge" uses AppleScript for Music and Spotify and a localhost HTTP API
  for the th-ch YouTube Music desktop app. The bridge handles seek, per-app volume and favorite,
  and also polls those apps for extra state.
- Elapsed time is extrapolated on the client from a base elapsed value, a reference timestamp
  and the playback rate. Optimistic local updates are protected by short grace windows so stale
  stream updates don't overwrite them.
- Audio output switching uses plain CoreAudio default-device properties. No AVRoutePickerView
  and no AirPlay-specific API.
- Lyrics come from LRCLIB: an exact lookup, then up to three search fallbacks with scoring.
  lyrics.ovh exists as a fallback provider but is not used in production. Lyrics are fetched
  only while a lock-screen lyrics view is visible.

## Getting now-playing data

**MediaRemote functions** (from the adapter binary's symbol strings):
- Reading: MRMediaRemoteRegisterForNowPlayingNotifications,
  MRMediaRemoteUnregisterForNowPlayingNotifications, MRMediaRemoteGetNowPlayingInfo,
  MRMediaRemoteGetNowPlayingApplicationIsPlaying, MRMediaRemoteGetNowPlayingApplicationPID,
  MRMediaRemoteGetNowPlayingClient.
- Control: MRMediaRemoteSendCommand, MRMediaRemoteSetElapsedTime, MRMediaRemoteSetShuffleMode,
  MRMediaRemoteSetRepeatMode, MRMediaRemoteSetPlaybackSpeed.

**Notifications the adapter listens to:**
- kMRMediaRemoteNowPlayingInfoDidChangeNotification
- kMRMediaRemoteNowPlayingApplicationDidChangeNotification
- kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification (user-info keys
  kMRMediaRemoteNowPlayingApplicationIsPlayingUserInfoKey,
  kMRMediaRemoteNowPlayingApplicationPIDUserInfoKey)
- kMRMediaRemoteNowPlayingPlaybackQueueDidChangeNotification
- Route notifications (kMRMediaRemotePickableRoutesDidChangeNotification,
  kMRMediaRemoteRouteStatusDidChangeNotification) are in the binary but unused by the app.
- Nearly every kMRMediaRemoteNowPlayingInfo… key is read: Title, Artist, Album, Duration,
  ElapsedTime, Timestamp, PlaybackRate, ArtworkData, ArtworkMIMEType, ShuffleMode, RepeatMode,
  MediaType, ContentItemIdentifier, IsLiked, IsBanned, IsAdvertisement, ProhibitsSkip,
  QueueIndex, TotalQueueCount, TrackNumber, Genre, Composer, RadioStation…, ServiceIdentifier.

**How the 15.4+ workaround runs:**
- The app is not sandboxed. It runs `/usr/bin/perl` with: the adapter's `.pl` script path, the
  absolute path of the adapter `.framework`, optionally the adapter's test-client path (only
  for `test`), then a subcommand and options.
- The perl script loads the framework with DynaLoader, finds an exported C symbol (stream, get,
  send, seek, shuffle, repeat, speed, test), installs it as a perl sub and calls it.
- Parameters reach the native code through environment variables with a fixed prefix.
- MediaRemote runs inside the perl process, so mediaremoted sees an Apple platform binary as the
  client and allows it. (Commonly reported explanation; uncertain.)
- Monitoring uses `stream --no-diff --debounce=35 --micros`: full payload every time, 35 ms
  coalescing in the adapter, times in microseconds (timestamp as epoch µs). Artwork is
  included as base64 in every update.
- Output: newline-delimited JSON. Each line is an envelope with a type ("data", or absent) and a
  payload object; empty or null payload means nothing is playing. Unparseable lines are dropped;
  stderr is forwarded.
- Other options: `get --now` (adds an estimated current elapsed time), `--no-artwork`,
  `--human-readable`, an experimental per-app debounce keyed to the TIDAL desktop app.
- The adapter's `test` function reports whether MediaRemote access works (exit 0). Unused.

**Process lifecycle:** a normal exit with non-zero status (e.g. framework failed to load)
publishes "nothing playing" and stops for good. Any other termination (signal, crash)
relaunches after 1 s. Stopping sends SIGTERM, which the adapter honours.

**Resources:** the framework is embedded and re-signed with the app's identity (it ships ad-hoc
signed, universal x86_64/arm64). The `.pl` script and test client are plain resources.

**OS versions:** no version branching. The adapter is used everywhere; if it's missing or dies,
the feature shows nothing. No in-process read path for older macOS, even though one would work
there.

**App-specific signals:** distributed notifications `com.apple.Music.playerInfo` and
`com.spotify.client.PlaybackStateChanged` are used only as triggers to re-query those apps,
although both carry track info in their user-info.

## Data model & timing

**Fields consumed from the adapter:** PID, bundle ID, parent application bundle ID; playing
flag; title, artist, album; duration and elapsed (s or µs); elapsed-now; timestamp (legacy or
epoch µs); playback rate; shuffle; repeat; a volume field (not in the adapter header, may never
appear); base64 artwork (MIME type ignored); media type; content item identifier.

**Normalisation rules:**
- Rate forced to 0 when not playing; missing rate is 1 when playing, else 0. "Playing" means
  rate > 0.001.
- Elapsed: first available of elapsed s, elapsed µs, elapsed-now s, elapsed-now µs.
- Reference time: the epoch timestamp if within 1 hour of now, else the legacy timestamp under
  the same check, else now. Guards against bogus timestamps from some players.
- Missing shuffle, repeat or volume keep their previous values. Volume > 1 is a percentage.
- A session is active if any of title, artist, album, artwork, duration or elapsed is present;
  it is shown only if title, artist, album, artwork or duration is present.
- Source kept only with a bundle ID or valid PID. Preferred ID: parent app's bundle ID, else the
  process's own (handles helper and web-content processes).

**Smooth progress:** current = base elapsed + (now − reference) × rate, clamped to
0…duration; frozen when paused. UI redraws every 0.25 s playing, 30 s paused. Equality ignores
the reference time, so timestamp-only updates are deduplicated away.

**Optimistic updates:**
- Play/pause: flip the rate immediately, rebasing elapsed to now. For 0.8 s, disagreeing
  snapshots have their rate overridden; the first agreeing one clears the guard.
- Seek: set elapsed immediately. For 1.5 s, a reported position more than 0.75 s off the
  expected one (target + time since seek, when playing) is replaced by the expected value.
- Next/previous: elapsed reset to 0 locally.
- Shuffle/repeat: applied locally first. Repeat cycles off → all → one → off.
- Track change (key: title + artist + album) clears all guards. Artwork swap is delayed by half
  a 0.45 s card-flip; metadata applies immediately.

**Stale data:** "nothing playing" clears the session only after 0.55 s, absorbing the transient
empties MediaRemote emits during track changes.

**Artwork:** base64 decoded tolerantly, then into an image on the main thread. Accent colour
via Core Image's CIAreaAverage. Re-decoded only when bytes differ. No other cache, no size
limit, no downscaling.

**Debouncing:** 35 ms in the adapter; publishing deduplicated by equality; nothing else.

**Detail polling** (only while the expanded player is visible, only for `com.apple.Music`,
`com.spotify.client`, `com.github.th-ch.youtube-music`): first after 1.5 s, then every 2.5 s,
by AppleScript (Music, Spotify) or HTTP (YouTube Music). Merged only if title/artist/album match
(blank = wildcard). The app's elapsed wins when MediaRemote reports 0 with a known duration or
they differ by more than 3 s. "Playing" forces rate ≥ 1. Shuffle, repeat and volume come from
the app. Not applied when the adapter says "not playing".

## Playback commands

**Commands:** play, pause, toggle, next, previous, seek (absolute), shuffle, repeat, volume,
favorite. "Skip ±N s" is a seek.

**Dispatch order** (background queue):
1. In-process MediaRemote, loaded from `/System/Library/PrivateFrameworks/MediaRemote.framework`
   with CFBundle, functions resolved by name.
   - MRMediaRemoteSendCommand IDs: play 0, pause 1, toggle 2, next 4, previous 5. Its boolean
     result decides whether to fall through.
   - MRMediaRemoteSetElapsedTime (seconds); MRMediaRemoteSetShuffleMode (3 on, 1 off);
     MRMediaRemoteSetRepeatMode (1 off, 2 one, 3 all). These return nothing, so they always
     "succeed" and their fallbacks never run.
   - Whether SendCommand works unentitled on 15.4+ is uncertain.
2. One-shot perl adapter (`send <id>`, `seek <µs>`, `shuffle <mode>`, `repeat <mode>`), blocking
   until exit; status 0 is success.
3. Synthesized media keys (toggle, next, previous only): an NSEvent of the system-defined type,
   subtype 8; key code in the high 16 bits of data1, key state (down 0xA, up 0xB) in bits 8–15;
   codes play 16, next 17, previous 18 (NX_KEYTYPE values). Key-down and key-up posted to the
   HID event tap. Needs post-event access (CGPreflightPostEventAccess, CGRequestPostEventAccess).

**App bridge**, used in addition to step 1 for seek, volume and favorite when the source is one
of the three apps and it's running:
- **Apple Music (AppleScript):** play, pause, playpause, next track, previous track, player
  position, shuffle enabled, song repeat (off/one/all), sound volume (0–100), favorite through
  the newer "favorited" track property with "loved" as fallback. One script reads player state,
  name, artist, album, position, duration, shuffle, repeat and volume.
- **Spotify (AppleScript):** same verbs, "shuffling", boolean "repeating" (no repeat-one), sound
  volume. Duration is in milliseconds. No favorite.
- **YouTube Music** (th-ch desktop app, API Server plugin) at `http://localhost:26538`:
  POST `/auth/<client-id>` returns a Bearer token (dropped on 401/403). Commands under
  `/api/v1`: `/play`, `/pause`, `/toggle-play`, `/next`, `/previous`, `/seek-to` (`seconds`),
  `/shuffle` (toggle), `/switch-repeat` (cycle), `/volume` (`volume` 0–100), `/like` (toggle).
  Queries: GET `/like-state` (LIKE, DISLIKE, INDIFFERENT); GET `/song` (isPaused, title, artist,
  album, elapsedSeconds, songDuration, repeatMode 1 all / 2 one, isShuffled, volume). Timeouts
  5 s per request, 10 s per resource. DynamicNotch borrows another project's client ID; we need
  our own.
- After a bridge command, a re-query follows 0.2 s later (0.8 s for seek). Seek is sent twice
  for these apps (MediaRemote and bridge).

**Favorites for other apps** are stored only locally (title|artist|album keys in defaults).
**Volume** is per-app for the three apps only.

## Source apps

- Source identity: bundle ID, parent bundle ID and PID from the adapter; parent preferred
  (browser helper → browser).
- Filter: "any" or one specific bundle ID. Matches parent or process bundle ID. When the source
  is filtered out, the last allowed snapshot keeps showing, else nothing. No browser handling.
- Opening the source: launch or activate by bundle ID, else find by PID and activate.
- "Close at focus": the activity hides while the source app is frontmost.
- Multiple players: not handled. MediaRemote exposes one "now playing" client and the app follows
  it.
- Optional timer hides the activity N seconds after pausing; deferred while expanded.

## Audio output routing

- **List (CoreAudio):** kAudioHardwarePropertyDevices; keep devices that are alive
  (kAudioDevicePropertyDeviceIsAlive), have output channels
  (kAudioDevicePropertyStreamConfiguration, output scope) and can be default
  (kAudioDevicePropertyDeviceCanBeDefaultDevice, output scope; missing = yes). Name from
  kAudioObjectPropertyName, transport from kAudioDevicePropertyTransportType. Current device:
  kAudioHardwarePropertyDefaultOutputDevice. Sorted current first, then by name.
- **Switch:** set kAudioHardwarePropertyDefaultOutputDevice, and
  kAudioHardwarePropertyDefaultSystemOutputDevice when
  kAudioDevicePropertyDeviceCanBeDefaultSystemDevice.
- **Icons:** by transport type (AirPlay, Bluetooth/BLE, built-in, HDMI/DisplayPort,
  USB/Thunderbolt), refined by name ("airpods max", "airpods pro", "speaker", "macbook"…).
- **Refresh:** only when the menu opens and after a switch. No property listeners, so hot-plug
  isn't seen live.

## Lyrics

- Production uses LRCLIB only, fetched only while the lyrics view is showing; cancelled when it
  closes or the track changes.
- **LRCLIB (`https://lrclib.net/api`):**
  1. GET `/get` with track_name, artist_name, album_name (if any), duration (rounded s, if > 0).
     404 = not found.
  2. Otherwise up to three GET `/search` tries: track + artist + duration; track + artist;
     `q` = "artist title".
  3. Drop results without synced or plain lyrics unless instrumental.
  4. Score on normalised text (trimmed, case- and diacritic-folded, curly apostrophe → straight):
     title +120, artist +90, album +35 (if the track has one), synced lyrics +20, duration
     within 2 s +24 or within 6 s +12. No minimum score.
  5. Instrumental → one "Instrumental" line. Else parse LRC tags ([m:ss], [mm:ss], with .x/.xx/
     .xxx fractions; multiple tags duplicate a line; empty lines dropped; sorted). Else split
     plain text into lines.
  6. User-Agent names the app, version and repo URL, as LRCLIB asks. Cache policy "return cache
     data, else load"; 30 s request, 45 s resource timeouts.
- **lyrics.ovh:** GET `https://api.lyrics.ovh/v1/<artist>/<title>`, plain text.
- **Cache:** in memory, keyed by normalised title|artist|album|duration; also caches misses. Not
  persisted. Retries after 1.5 s, 4 s and 8 s, then "failed".
- **Sync:** active line = last line starting at or before elapsed + 0.18 s.
- **Privacy:** every track's metadata goes to lrclib.net, i.e. listening history leaves the
  machine, with no separate consent.

## Third-party components & licenses

- **mediaremote-adapter** (`com.vandenbe.MediaRemoteAdapter`, v0.7.3), © 2025 Jonas van den
  Berg and contributors, BSD-3-Clause. Upstream: https://github.com/ungive/mediaremote-adapter.
  Compatible with MIT. Take it from upstream (build from source or use an upstream release),
  not from DynamicNotch's copy. Keep its copyright notice and license text in source and in the
  binary's docs or about box; don't use the authors' names for endorsement.
- **Perl:** relies on Apple's `/usr/bin/perl` staying present. Apple has long marked bundled
  scripting runtimes as deprecated, so this is a long-term risk.
- YouTube Music: a protocol (th-ch app's API server plugin), not bundled code.
- LRCLIB and lyrics.ovh: external services under their own terms.

## Permissions & requirements

- Not sandboxed (needed to run `/usr/bin/perl` with an arbitrary framework path); hardened
  runtime on. OsXLand is already unsandboxed.
- No `com.apple.security.automation.apple-events` entitlement despite the hardened runtime, so
  AppleScript to Music/Spotify probably fails in signed releases (untested inference). We need
  that entitlement if we use AppleScript.
- NSAppleEventsUsageDescription is set; the first script to each app triggers the Automation
  prompt.
- Media-key fallback needs post-event (Accessibility) access. OsXLand already has Accessibility.
- Network: HTTPS to lrclib.net; HTTP to localhost:26538.
- MediaRemote reading needs no prompt via the perl route.

## Weaknesses & improvement ideas

**Problems seen:**
- A non-zero adapter exit stops monitoring forever, with no retry or diagnosis. The `test`
  self-check is never used.
- `--no-diff` sends full base64 artwork (often hundreds of KB) on every update, decoded and
  compared on the main thread.
- One perl process per command, waited on synchronously, adds latency.
- The shuffle/repeat/seek fallbacks are dead code (the setters always "succeed").
- Seek is sent twice for bridged apps: possible double jumps or races.
- Music/Spotify notifications trigger AppleScript re-queries and ignore the state already in
  their user-info.
- NSAppleScript calls have no timeout; a hung app stalls them.
- The source filter keeps extrapolating a stale "playing" snapshot.
- Timestamp-only updates are dropped by equality.
- Spotify repeat-one is lost; YouTube Music toggle/cycle endpoints can drift from absolute UI
  state.
- Track identity ignores the content item identifier, so a repeated track isn't a change.
- Lyrics: no minimum score; lyrics.ovh lets "/" through in path encoding; an error from the first
  provider hides later ones; unbounded cache.
- Audio routes: no listeners; set errors not surfaced.
- No multi-session handling, no browser-specific logic.

**Ideas for OsXLand:**
- Use upstream mediaremote-adapter (BSD-3) with attribution. Self-test with `test` at start,
  restart with exponential backoff, keep one persistent helper for streaming and commands.
- Stream with `--no-artwork`; fetch artwork with `get` only when the content item ID changes.
  Decode and downscale off the main thread; cache by content ID or hash.
- Keep: the 1-hour timestamp sanity window, rate-based extrapolation, a ~0.5 s empty-session
  grace period, optimistic updates with short reconciliation windows.
- Track identity: content item identifier plus bundle ID, falling back to title/artist/album.
- Parse the Music/Spotify notification user-info instead of re-querying by AppleScript; give any
  AppleScript a timeout and run it off the main thread; send each command through one path only.
- CoreAudio listeners for the device list and default output device; consider AVRoutePickerView
  for AirPlay.
- Lyrics opt-in with a privacy note; persistent cache with a TTL; minimum match score.

## Open questions

- Does adapter 0.7.3 ever emit the payload's volume field?
- Does in-process MRMediaRemoteSendCommand still work unentitled on 15.4+ and 26?
- How does the adapter resolve the parent application bundle ID?
- Does diff mode mark diffs with a separate flag? Schema beyond type/payload unconfirmed.
- Does AppleScript work in hardened release builds without the Apple Events entitlement?
- How long will `/usr/bin/perl` stay shipped, and keep its platform-binary status?
