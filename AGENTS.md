# Working on Cargo

Cargo moves media from Put.io to a local SSD library, with an IMDb watchlist,
TMDB metadata, subtitles and a remote API over Tailscale. AppKit, Swift 6,
macOS 14, bundle id `app.cargo.Cargo`. `PLAN.md` and `BUILD_ISSUES.md` hold
the design and the open risks.

## Build

XcodeGen owns the project. Edit `project.yml`, then run `xcodegen generate`.
`Cargo.xcodeproj` is not in git. Never hand-edit it.

One version for all five targets (Mac app, iPhone app, Share extension,
Apple TV app, Top Shelf), per the factory
[versioning standard](https://github.com/michellzappa/factory/blob/main/standards/versioning.md):

- `VERSION` holds the version. Only `scripts/cut-release.sh` changes it.
- The build number is the commit count, from `Vendor/factory/version.mjs`.
  It refuses a shallow clone.
- `scripts/build-number.sh` prints the build number and the short SHA, and
  writes the ignored `Config/Version.xcconfig` (`MARKETING_VERSION`,
  `CURRENT_PROJECT_VERSION`). `Config/Cargo.xcconfig` includes it for every
  target. Run `scripts/build-number.sh` before `xcodebuild`; a build without
  the file stops. Every `Info.plist` reads `$(MARKETING_VERSION)` and
  `$(CURRENT_PROJECT_VERSION)`. Never set the two keys in `project.yml` or
  write a literal in an `Info.plist`.

- `./scripts/build-app.sh` regenerates the project and the icon, builds
  Release, signs with the stable Apple Development identity and installs to
  `~/Applications/Cargo.app` (`--system` for `/Applications`). `--debug`
  builds Debug. It also installs `cargoctl` and `cargo-mcp` to `~/.local/bin`.
  This is for mz's Mac.
- `scripts/no-spotlight.sh <folder>...` puts a `.metadata_never_index` file in
  each build output folder, so mdworker and fseventsd do not index build
  files. `build-app.sh`, `install-ios.sh`, `install-tvos.sh` and the build
  part of `scripts/verify` call it for `build/` (verify also for
  `Packages/CargoRemoteKit/.build`). A script that writes a new output
  folder calls it too. Never put the file on the Library volume.
- The install quits Cargo, and that stops every stream. Before the build and
  again before the quit, `build-app.sh` reads `cargoctl players` and
  `cargoctl streams`. When a screen plays, it asks in a terminal and refuses
  without one. `--force` skips the check. After the install it opens Cargo
  again and waits up to 60 s until `cargoctl status` answers.
- After making and verifying Cargo changes for mz, install the signed build on
  mz-mini with `./scripts/build-app.sh`. Use `cargoctl status` to verify the
  running build.
- Use `./scripts/install-ios.sh Air` for signed installs on mz's iPhone
  (`install-tvos.sh` for the Apple TV). It takes the version from `VERSION`
  and advances the installed build number when the git count does not
  advance.

## Gate

`scripts/verify` is the one gate (factory
[gates standard](https://github.com/michellzappa/factory/blob/main/standards/gates.md)).
Hooks, agents and CI call it. Never copy its steps into a workflow.

- `scripts/verify --staged` (pre-commit): version file, the five `Info.plist`
  version keys, changelog format, feature map, copy lint, docs freshness
  (a staged change to owned code must move the doc's `verified`), gitleaks on
  the staged files, and a refusal of a `VERSION` change outside the release cut.
- The build part has three levels (factory
  [mac-builds standard](https://github.com/michellzappa/factory/pull/140), #389):

  | Command | Who | Builds and tests |
  |---|---|---|
  | `scripts/verify --changed` | pre-push, an agent | CargoRemoteKit tests; the Mac tests when the change reaches the Mac |
  | `scripts/verify --pr` | CI on a pull request | A Debug build of each platform that the change reaches, plus the tests |
  | `scripts/verify` | CI on `main` | Everything: the Mac Release build, iOS and tvOS |

  `platforms()` in `scripts/verify` maps paths to platforms. Shared code, `project.yml` and an
  unknown path reach every platform, and so does a change to the gate itself.
- So a compile error of the iPhone or Apple TV app shows on the pull request, not before the push.
- Never run the full gate on mz-mini by hand: CI runs it. To fix a compile error, build one
  scheme, Debug.
- The build part never runs on the laptop. Outside CI it goes to mz-mini with `remote-build`, and
  on mz-mini it builds in place under `build-lock`.
- Build caches live outside the checkout, in `~/Library/Caches/ci/<runner>/cargo/<xcode build>`
  (`local` for a run by hand or by a hook). `BUILD_JOBS` caps the parallel jobs (default 4).
- CI on mz-mini compiles the Mac tests (`build-for-testing`, `CARGO_VERIFY_COMPILE_ONLY_TESTS=1`) and
  does not run them: the runner is the `ci` user with no login session, and the test host cannot
  launch there (RunningBoard error 5). The pre-push gate runs the tests. A fork PR runs them on
  GitHub's Mac.
- Turn on the hooks once per clone: `git config core.hooksPath .githooks`.
  They need `gitleaks` (`brew install gitleaks`). A missing tool fails.
- CI: `checks.yml` runs `scripts/verify --only checks` on Linux for every PR
  and push to `main`. `build.yml` runs `scripts/verify --only build` on
  mz-mini (with `--pr` on a pull request), waits while a pull request is a
  draft, stops after 60 minutes, and skips a change to docs, the changelog or
  the feature map only.
- Copy lint: `scripts/copy-lint.mjs` scans the Swift string literals in
  `Sources/` and `Packages/CargoRemoteKit/Sources/` for an em dash and for the
  retired terms (subscribe, subscription: UI copy says Follow). Rules and the
  skipped wire files are in `scripts/copy-lint.json`. An exception is a
  `// cargo-lint:allow <rule>` comment on the same line, with the reason on
  the line above. An allow that matches nothing fails.
- Docs freshness: `scripts/docs-freshness.mjs`. A doc under `docs/` that
  describes code has front matter with `verified: YYYY-MM-DD` and an `owns:`
  list of paths. The gate fails when an owned path has a commit (author date)
  or an uncommitted change after `verified`. Read the doc against the code,
  then change the doc or move the date. Never move the date without the read.
  A doc with no front matter (ADR 0001, MILESTONES.md) is not checked.
- `SECURITY.md` says how to report a problem. `.gitleaks.toml` allows the
  invented values in `Tests/` and fixtures.

Opening a page, list, or title must preserve the Mac window frame. Wrap or
scroll content inside the pane. Change the window size only at the user's
request.

## Inspect and drive the app

Use `cargoctl` to see what Cargo sees. Run `cargoctl help` for the commands. Do
not read `state.json` by hand or ask for tokens. It runs inside the app binary
(`Cargo --cli`) and keeps the app's Keychain grants, so it needs no prompt and
no token file. Cargo must run for the resident commands. `local`, `putio` and
`logs` work without it.

MCP clients use `cargo-mcp` (`Cargo --mcp`), a stdio MCP server. Each tool runs
a `cargoctl` command through `CargoCLI.output(of:)`. Add a new capability to
the CLI first, then expose it as a tool in `CargoMCP.swift`.

The agent verbs: `get` (find, rank and send a release for a title, preview
unless `--confirm`), `library find|show`, `activity` (history since a time),
`playback check|errors`, `watched set`, `trash` (prepare, then confirm) and
`transfer retry|cancel|add`. A write that removes or sends something has a
preview step or needs a flag. `playback check` opens a real session through
`CargoPlaybackSessionStore`, so it tests the same path a screen uses.

Settings go through the local-only route `/v1/local/settings` (CLI token,
loopback). `CargoSettingKey` in `CargoSettingsControl.swift` holds the names and
the rules, and the Settings window uses the same Theater rules. A secret
(`CargoSecretName`) never prints: the reply says `set` or `not set`.
`cargo-mcp` cannot change a secret, because its stdin is the JSON-RPC stream.

## Shared package

HouseKit (`michellzappa/housekit`) supplies the menu bar plate, the status menu
tail, the settings window, launch at login and the changelog parser. `project.yml`
pins a HouseKit release tag by URL (`exactVersion`), so
CI, mz-mini and the laptop build the same code.

- To change HouseKit: merge in its repo, tag a new release, then move the pin
  here on purpose. Never go back to `path: ../housekit`.
- `Sources/CargoShared/CargoBrand.swift` defines the play mark and gold tint.
  After editing the mark, regenerate the checked-in Mac and iOS icons on
  mz-mini from the repository root. The same script also renders the tvOS
  brand assets (`Resources/TVAssets.xcassets`: the layered App Icon and the
  two Top Shelf images) and writes their `Contents.json` files.

  ```bash
  scripts/no-spotlight.sh build build/icons
  swiftc -swift-version 6 Sources/CargoShared/CargoBrand.swift scripts/render-icons.swift -o build/icons/render-icons
  build/icons/render-icons
  ```
- EasySubsKit (`michellzappa/easysubs`) is still a path dependency
  (`../easysubs`). Clone it next to this repo. CI checks it out as a sibling.
- SwiftNIO is pinned by version in `project.yml` (the remote API server).

## Changelog

Cargo follows the factory
[changelog standard](https://github.com/michellzappa/factory/blob/main/standards/changelog.md).
A visible change is one file in `changelog/updates/`, in the same PR.
`changelog/README.md` shows the format.

- Never edit `CHANGELOG.md` and never add an `Unreleased` section. The
  release cut writes each version's section from the updates.
- A change nobody sees has the line `Changelog: none` in the PR body or a
  commit message.
- CI runs `node Vendor/factory/changelog.mjs --check`, and on a PR
  `--require origin/main`: a PR that touches `appPaths` in
  `changelog/config.json` and adds no update fails.

## Release

mz runs the release cut. Agents never run it, never tag and never change
`VERSION`.

- `scripts/cut-release.sh` (`--dry-run` first) takes the next odometer step
  (`0.9.1` to `0.9.2`, `0.9.9` to `1.0.0`), writes `VERSION`, stamps the
  waiting updates, writes the `CHANGELOG.md` section, pushes
  `chore: release X.Y.Z`, waits until the checks in `release.json` are green,
  and starts `.github/workflows/release.yml`.
- `release.yml` calls the HouseKit Mac release workflow, pinned to a commit.
  It archives a universal app, signs it with Developer ID, notarizes, staples
  and publishes a zip, `SHA256SUMS` and the Sparkle appcast to GitHub
  Releases. The notes are the `CHANGELOG.md` section. It refuses a tag that
  differs from `VERSION`.
- The workflow needs these Actions secrets: `APPLE_TEAM_ID`,
  `APPLE_DEVELOPER_CERTIFICATE_P12_BASE64`, `APPLE_DEVELOPER_CERTIFICATE_PASSWORD`,
  `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_PRIVATE_KEY_BASE64`
  and `SPARKLE_PRIVATE_ED_KEY`. The cut checks them first and exits 3 when
  one is missing.
- The iPhone and Apple TV apps have no store upload yet. They carry the same
  version and build number as the Mac app.

## Traps

- The calendar feed (`GET /v1/calendar.ics?token=…`) has its own read-only
  token in the Keychain (`calendar-feed-token`), because Apple Calendar cannot
  send a bearer header. Only that token opens the feed, and it opens no other
  route. No device token opens the feed. `cargoctl calendar
  url|rotate|revoke` use `/v1/local/calendar` (CLI token, loopback only), and
  `cargo-mcp` never returns the feed URL. Never log the request URI of the feed.
- cargo.ext.v1 extensions (ADR 0004, #396): the resident keeps each URL in
  `state.registeredExtensions` and each token in the Keychain
  (`extension-token-<id>`). A snapshot, a route answer and a log never carry
  either: `CargoRemoteExtensionSummary` has no URL, and a client sees
  `CargoExtensionClientError.publicDescription`, which names no host. Add,
  remove and refresh go through `/v1/local/extensions` (CLI token, loopback).
  `cargoctl extensions add --token` reads the token from stdin, never argv.
  `cargo-mcp` adds only a loopback extension with no token and never removes
  one. `CargoExtensionClient` blocks redirects, caps an answer at 2 MB and
  allows a non-loopback host only with `--allow-remote`.
  `Extensions/watch-folder` is the reference extension (#397). A change to the
  cargo.ext.v1 types keeps `python3 Extensions/watch-folder/selftest.py` green;
  refresh `WatchFolderExtensionWire.json` with its `--write-fixture` (run it with
  `PYTHONDONTWRITEBYTECODE=1`). The playback hooks (#428) live in
  `CargoPlaybackHooks.swift`: `started` from `registerStream`, `paused` and `stopped` from
  `/v1/players/state`, with a 3 s debounce. An
  extension date has no fractional seconds: the `.iso8601` decoder drops it.
- A paired client must never create a Theater link from a file path. `/v1/commands`
  refuses `filePath` in `createTheaterShare`. `cargoctl theater share <path>` uses
  `/v1/local/theater-share` (CLI token, loopback only), and
  `TheaterPathPolicy` keeps the resolved path inside the library folder.
- This repo has only the `SPARKLE_PRIVATE_ED_KEY` Actions secret. Every
  release run failed, so `v0.4.0` and `v0.8.0` are tags with no GitHub
  release, and `0.9.1` was never released.
- `scripts/build-number.sh` prints the build number (commit count) and the
  short SHA. The SHA ends in `-dirty` when the tree has changes.
- Debug builds load `Cargo.debug.dylib`. `build-app.sh` signs nested code
  first, else dyld rejects the dylib.
- The App Store Tailscale binary acts as a CLI only when `SHLVL` is set.
  Cargo sets it. Plain HTTP to a tailnet name needs the `ts.net` ATS
  exception in `Info.plist`.
- A Trash request for a title that an active Theater link uses waits
  (`waitingForShares`). The hold rules are pure and live in `CargoTheaterHold`
  (CargoRemoteKit): a link holds while it is not revoked and has not ended, a
  link with no end date holds until revoked, and a used-up view cap does not
  release it. The resident checks again at start, on each link change and at
  the next end date. It never moves a target whose fingerprint changed. A link
  that ends never creates a Trash request.
- Emptying the Put.io trash cannot be undone. Keep Cargo's automatic remote
  deletion behind its setting.
- A delete the user starts has no confirmation dialog. `CargoUndoQueue` hides
  the item at once, shows an Undo toast, and runs the action after 6 seconds.
  A new delete action goes through the queue, and its list filters on
  `hides(_:)`. Revoke Link, Revoke Device and Clear Activity keep their dialogs.
- Connection and transient messages go through the shared toast model
  (`CargoToast` and `CargoConnectionToastRule` in CargoRemoteKit). Each app
  has one host. Do not add banners or one-off toasts. The undo queue feeds the
  same stack.
- The Put.io token and the OpenSubtitles password live in the Keychain.
  Never write them to the JSON state file or to logs.
- Each paired device has its own token (`CargoPairedDevices`). The resident
  issues it at pairing (screen code or QR, pairing link, Copy new token) and
  keeps only its SHA-256 in `state.json`. Never store, return or log a raw
  device token after the one response that hands it out. The shared resident
  token still opens the API for old clients until mz rotates it, and the
  resident records which clients still use it. The shared token cannot
  approve or deny a screen (`/v1/pairing/approve`, `/v1/pairing/deny`): only a
  device token or the CLI token can (`CargoRemoteAPIRouter.mayDecidePairing`,
  #358). `cargoctl` signs every call
  with the CLI token. Listing and Revoke are local only
  (`/v1/local/devices`, CLI token): `cargo-mcp` lists paired devices but never
  revokes one. Revoke also ends every playback session the
  device opened (`CargoPlaybackSessionStore.revoke(ownedBy:)`, through
  `CargoPairedDevices.onRevoke`), so its stream URLs answer 410 at once.
- Network scope Off (`CargoRemoteNetworkScope.off`, #410): the resident still
  binds loopback, because `cargoctl`, `cargo-mcp` and the Mac's own YouTube
  player call it there with the local CLI token. The router
  (`CargoRemoteAccessPolicy`) answers 403 `remote_access_off` to every other
  caller, public routes included, and Bonjour stays off. A 401 is a failed
  sign-in: `CargoPairedDevices.authFailures` (`CargoAuthFailureLog`) keeps the
  count and the latest 20 (time, peer address, route; never a token or query)
  in memory. Settings > Network and access, `cargoctl status` and `cargoctl devices
  paired` show them. A new scope needs an answer in `acceptsRemoteClients`.
- Apple TV launch: a paired TV opens Home at once from the last snapshot
  (`CargoTVOSSavedSnapshot`, app Caches, Theater links removed). Home shows the
  saved data in full colour: no dimming, because the usual connect takes under a
  second and a dim reads as a flicker. The connection toast takes `isRestoring`: it says
  "Connecting" after 1.5 s and "Can't reach" stays until the resident answers.
  Actions guard on `isConnected`, never on `snapshot`. Without a saved file
  (first pairing, tvOS purged Caches) the launch falls back to the reconnect
  screen. The launch screen and `CargoTVOSTheme.background` share the color
  asset `CargoTVBackground` in `Theme.xcassets` (`render-icons` rewrites
  `TVAssets.xcassets`, so the color cannot live there). The `sidebarAdaptable` sidebar is drawn open until the page has the focus, and tvOS gives the
  first focus of a launch to the sidebar list. `prefersDefaultFocus`, `focusScope` and taking the focus
  back afterwards do not stop the open-then-close at launch (traced on the device, 2026-12-19).
  `CargoTVOSPageFocus` hides the list and the SwiftUI layers under it (dim, shadow, glass, panel) from
  the first frame, with a run loop observer before the frame commit, moves the focus to the page, and
  shows them again once the sidebar has closed. A hidden list is the only thing that keeps the focus
  off it: `isUserInteractionEnabled = false` does not.
- The Mac Now Playing widget (`CargoMacWidget`, #125) is a sandboxed WidgetKit extension. It reads
  `now-playing.json` from the App Group `$(CARGO_APP_GROUP)` (`992N457T8D.app.cargo.shared`, set in `project.yml`) and holds no token and
  makes no request. The Mac app stays unsandboxed. The rows, the stale limit and the write rules are
  `CargoNowPlayingWidgetSnapshot` (CargoRemoteKit); `CargoNowPlayingWidgetWriter` writes the file. The group
  name lives in the `CargoAppGroup` key of both Info.plists: change it in the two plists and the two
  entitlements together. The file holds no path, URL or token. Never add one.
- The event feed is a long poll (#474): `GET /v1/events?since=&wait=` (whole seconds, at most 25,
  `CargoEventLongPoll.waitSeconds`; no `wait` answers at once). `CargoRemoteEventFeed.waitForChange`
  holds the request on the main actor and `publish()` ends it. The Mac client, the iPhone and the Apple TV
  run the events loop apart from the presence heartbeat, and pace it with `CargoEventLongPoll.pause`:
  a no-change answer in under 1 s means the resident ignored `wait`, so the loop sleeps its old interval.
  The request timeout is `wait + 10`. A new client loop must keep that rule, or it spins on an old resident.
- A playing title reports often, so the feed knows three changes (`CargoRemoteEventFeed.Change`): `content`, `playback` (a
  saved position moved) and `players` (a screen's live state). Only `content` needs a new snapshot. A client that holds a
  snapshot sends the `epoch` of its last event (one value per run of the resident, because revisions start at 0 in each run);
  it then gets `live` (`CargoRemoteLiveUpdate`) and no snapshot for the other two, and applies it with
  `CargoRemoteSnapshot.applying`. Without an epoch the answer is a whole snapshot, as older clients expect. A position save goes
  through `CargoCoordinator.applyPlaybackPosition`; a title that starts, ends or becomes resumable is a `content` change.
- The snapshot runs on the main actor, so its cost blocks every other route. Never read all files, jobs or titles for each
  title: use `CargoWatchlistIndex` (one per state), `CargoCoordinator.posterIndex()` (kept while the Library and its metadata
  stay equal), `CargoTitleRefLookup` and `CargoTitleStageLookup`. A rule that only depends on a name goes through `CargoNameMemo`.
  A field that changes without a coordinator notification goes in `refreshLiveFields`, or is up to 10 s old.
- A service that needs a key or a sign-in uses the service card (#206): `CargoServiceSetup` in
  CargoRemoteKit holds the steps (Get, Enter, Sign in, Test) and the rules, and the Mac draws it with
  `CargoServiceCardView`. The page owns the credential and the calls and gives the card the number of
  steps done. The header word comes from `CargoStatusLabel` (`notSetUp`, `needsAttention`, `connected`,
  `cantReach`). A secret field is cleared after a save and never filled again. A field that is not secret, such as
  the OpenSubtitles username, is filled from `Status.fieldValues`. Put.io, Chill, YouTube, OpenSubtitles,
  TMDB and OMDb all use it, in Accounts and sources. The Test step of YouTube, OpenSubtitles, TMDB and
  OMDb is `CargoCoordinator.checkService` (`CargoCoordinator+ServiceChecks.swift`): one real call, the result
  kept in memory in `serviceChecks`, run once per launch for a saved credential. The YouTube test costs 1 quota
  unit. The OpenSubtitles test is `OpenSubtitlesClient.verify` in EasySubsKit. In client mode these cards hide.
- A Mac Settings page keeps a visible `note` only when it says what to do next (paste this key, install
  that tool, approve this code). Background text goes through `info`, which puts it in a popover behind
  an info button on the section title (HouseKit `SettingsForm.info`, #206). A new page follows the rule.
- Settings still uses the deprecated AppKit `SettingsWindowController` and
  `AboutPage`. They do not show the changelog.
- The Theater and playback cache (MP4 copies, HLS and YouTube segments) lives
  in `<libraryRoot>/.cargo-cache/theater`, on the library volume
  (`TheaterMediaEngine.currentCacheRoot()`). With no library root or an
  unmounted volume it is nil and the copy or HLS step fails. Never fall back
  to the internal disk. Library walkers skip hidden folders; keep it so.
  `cargoctl disk` shows its path and size.
- Two more caches follow the same rule, each with `setLibraryRoot`, no
  fallback and the old internal folder deleted at start with the bytes freed
  in the log: the key-frame index (`<libraryRoot>/.cargo-cache/vod-index`,
  `CargoVODHLS`) and the local video art
  (`<libraryRoot>/.cargo-cache/local-video-art`, `CargoLocalVideoArt`). The
  coordinator pushes the library root to all three
  (`pushTheaterCacheRoot`). With no library root or an unmounted volume there
  is no index (playback uses the EVENT HLS path, the pre-scan counts the file
  as failed) and no thumbnail or length. `cargoctl disk` shows
  `vodIndexCache` and `localVideoArtCache` next to `theaterCache`. The seek
  previews (`<libraryRoot>/.cargo-cache/seek-previews`, `CargoSeekPreviews`)
  follow the same rule and show as `seekPreviewCache`.
  Posters (`Caches/Cargo/posters`, `theater-posters`), parked subtitles and
  the `$TMPDIR` files stay on the internal disk: they do not grow with the
  library (cargo#377).

## Diagnostics

`CargoStreamMetrics` tracks one stream per playback session (title, screen,
mode, source quality, rate over 5 s). The router registers the session at
creation, because media requests carry only the session ID. The screen name
comes from `X-Cargo-Client-ID` on that create call, else the remote address.
A stream ends 15 s after its last byte. `CargoProcessCPUSampler` reports
Cargo's CPU (own process plus child processes) as a share of the whole Mac.
Media from memory (live YouTube segments, HLS playlists) counts too, so a
live stream has a send rate. `cargoctl streams` and the `cargo_streams` MCP tool read
`/v1/diagnostics/streams`. Theater streams (`TheaterHTTPServer`) are not
tracked.

The iPhone and Apple TV players share one core, `CargoPlayerCore` (CargoShared): the AVPlayer, the
subtitle and audio tracks, the start seek, checkpoints, stall checks, recovery and the screen report. Each app keeps
only its screen (`CargoIOSMoviePlayerView`, `CargoTVOSPlayerView`). Put new playback logic in the core, never in a screen.

Both players save the position every 15 s from a timer held in `@State`. Never write
`.onReceive(Timer.publish(...))` inline: each redraw makes a new timer, so one longer than the redraw
interval never fires, and the position was saved only on close.

Every player failure on Apple TV and iPhone goes to the resident log. The
player posts a `CargoPlaybackErrorReport` (message, error domain and code,
underlying errors, the AVPlayer error log) to `/v1/playback/errors`. The
resident logs it with the file and stream mode of the session. A changed
`errorMessage` in a player state is logged too, and so is the reason of every
refused request. Read them with `cargoctl logs`.

Players also post a `CargoPlaybackHealthReport` to `/v1/playback/health`
(`CargoPlaybackHealthMonitor` in CargoShared): every 10 s while playing,
and at each stall start and end (`AVPlayerItem.playbackStalledNotification`).
It carries the buffer ahead, the access log observed rate and the stall count.
The resident stores it on the stream (a report keeps a stream alive past the
15 s idle limit) and logs stalls under category `playback-health` with
`CargoStallContext`: load average, send rate, seconds since the last byte and
a likely cause. The monitor sets `preferredForwardBufferDuration` to 300 s.

When a stream ends, `CargoStreamTracker` turns it into a
`CargoPlaybackRun` (CargoRemoteKit): screen, title, mode, start
time (session create to first media byte), stalls and stall seconds from the
health reports, and player errors from `/v1/playback/errors`. Only streams of
a known session get a record. `CargoStreamMetrics` keeps the last 1000 in
`Application Support/Cargo/playback-sessions.json` and serves them at
`GET /v1/playback/sessions/history`. `CargoPlaybackReport.make` sums them:
`cargoctl playback report [--since 7d]` and `cargo_playback` action `report`.
This is the number cargo#196 improves.

`cargoctl playback soak` (MCP `cargo_playback` action `soak`, cargo#196)
measures the playback path without a screen. It runs in the CLI process:
it opens each session through `/v1/playback/sessions` (as a screen does,
with the header `X-Cargo-Soak: 1`) and fetches the stream URLs over
loopback with no token, as AVPlayer does: the first segments, segments at
playback speed (`--paced`, 30 s), then seeks to 25, 50 and 90 %. It times
each request (answer headers and last byte) and flags a request over 2 s
and one past the 4 s AVPlayer limit. Without IDs it probes Library files in
the CLI process and takes one title per mode that `CargoStreamPlan` picks
for `--capabilities appletv|iphone|legacy`; the mode it reports comes from
the resident's stream list. It refuses while another stream plays and stops
when one starts. A soak stream shows in `cargoctl streams` and slows builds
like a screen, but `CargoStreamInfo.isSoak` keeps it out of the playback
history. The schedule, the playlist reader and the summary are pure and
live in `CargoPlaybackSoak` (CargoRemoteKit) with unit tests. A stream after
a pause longer than the idle limit is the same session: only the first
stream of a session has a start time, and the report joins the runs of
one session.
A soak session (`X-Cargo-Soak`) queues no seek previews and takes no progress writer, so a sweep of the
whole Library changes nothing.
The fetches do not decode, so they pass a stream that AVPlayer rejects. `--player`
(`CargoApplePlayerCheck`) also plays the session in AVPlayer on the Mac, muted,
at the start and after a seek. It rejects the chaptered fMP4 init segment with
-12862, as the Apple TV does (#549). The check takes the built-in speaker,
because a default output that stops answering stops AVPlayer too, and it stays
off the main actor, where `errorLog()` and `currentTime()` can deadlock. The
Mac is not the Apple TV: a pass does not prove that the TV plays the title.
A Mac with no HDR screen drops a variant with `VIDEO-RANGE=PQ` before it loads
a segment (-1002 or -12927). For such a title the check plays the media
playlist and says so: the master playlist stays unchecked.

`CargoBuildThrottle` puts build processes in `PRIO_DARWIN_BG` while a stream
plays: `Runner.Worker` under `~/actions-runners`, `xcodebuild`, `swift-build`,
JDK java under `~/opt`, and their descendants, own user only. Children inherit
the band. It restores normal priority 30 s after the last stream, at quit and
at launch. The switch is the `throttleBuildsDuringPlayback` default.
While a stream plays, Cargo also holds a `ProcessInfo` activity
(user initiated, latency critical, no idle sleep), so App Nap does not slow
the windowless resident.

Media requests (`GET` and `HEAD` under `/v1/playback/stream/`) never touch the
main actor. The HTTP server sends them to `CargoPlaybackStreamRoute`, which
reads only the session store (an actor) and the file system. Every other route
still goes through the `@MainActor` router. The server runs two event loops.
Do not add main-actor state to the stream route (cargo#329).

Playback sessions live in memory only. The resident answers a stream request
for an unknown or expired session with 410 `playback_session_gone`, never 503,
because a retry cannot work. `CargoPlaybackRecovery` (CargoRemoteKit) holds the
client rule. The Apple TV and iPhone players check the stream URL when the item
fails, the error log shows 410, or playback stalls for 8 s. A 410 gets a new
session for the same item at the same position, with a "Reconnecting" state and
no tap, at most 3 times per player. A resident that does not answer gets 90 s,
then the failure panel names it. The player covers swap the player view inside
one full screen cover, so a new session never closes the player. Apple TV
shows no connection toast over the video: a control outage does not stop a
stream, and any resident answer clears a stale warning.

Key frames come from the container index (`CargoContainerIndex`: MP4 `moov`
tables, Matroska `Cues`), and from an ffprobe packet scan only when that returns
nil. The reader must give what ffprobe gives, so two rules hold. A Matroska
`Cues` entry is a segment cut only after its block shows an IDR, an H.264
recovery point or an HEVC random access picture (`Cues` also lists open-GOP I
frames). `Cues` has no packet numbers, so `packetCount` counts the blocks of one
segment when ffmpeg makes it (`Segment.blocks`). A change to the reader needs a
comparison with ffprobe on the real library, not only on files that ffmpeg made.

`CargoKeyframePrescan` fills the key-frame index cache of `CargoVODHLS`
before the first play. The index lives in `<libraryRoot>/.cargo-cache/vod-index`
and is not there when the library volume is not mounted. After each library scan the coordinator sends every
video file to it, newest title first. It works one file at a time, skips a
file with a cached index and a file that plays directly or is transcoded
(`CargoVODPlanner.needsKeyframeIndex`; a sidecar subtitle turns a direct file into HLS, so it is scanned), and waits while a stream plays. A
stream that starts during a scan ends its ffprobe (`backgroundScan`), and the
file goes back to the front of the queue. The pre-scan never joins a scan
that playback started. A
file it settled is not tried again until Cargo restarts or the file changes.
`cargoctl status` shows its progress under `keyframeScan`
(`/v1/diagnostics/keyframes`).

Seek previews (cargo#497): `CargoSeekPreviews` (resident) makes, on demand,
one H.264 key frame every 10 s, 320 px wide (`-skip_frame nokey`, `fps`, `-g 1`),
in one MPEG-TS file per source in `<libraryRoot>/.cargo-cache/seek-previews/<key>`
(key as the key-frame index; `index.json` holds the byte range of each frame).
The first HLS play of a file queues it (`queueSeekPreviews` in the router), and
`cargoctl previews make|status` (MCP `cargo_playback` action `previews`) does it
by hand. Never a pass over the library. The job waits while a stream plays and
ends ffmpeg when one starts, like the pre-scan. `CargoPlaybackStreamRoute` adds
`#EXT-X-I-FRAME-STREAM-INF` to the master playlist of every HLS mode when the
file has previews, and serves `previews.m3u8` and `previews.ts` (byte ranges).
The frame times use `CargoVODPlanner.timestampOffsetSeconds`. The rules
(size, ffmpeg arguments, frame ranges, playlist text) are
`CargoSeekPreviewPlan` in CargoRemoteKit. `cargoctl disk` shows
`seekPreviewCache`.

A copied segment run never uses `-frames:v` (cargo#483). It turns on
ffmpeg's sync queue, which ends the output at the end of the last video frame
and drops each audio packet that crosses the next key frame: about every second
join lost one audio packet, and an open-GOP HEVC file lost up to 200 ms of audio
per join. `CargoSegmentCut` (CargoRemoteKit) sets `-ss` and `-t` so one segment
ends where the next starts, on a half millisecond, and limits the video with
`-bsf:v noise=drop=trunc(n/N)`.

A copied segment run drops the source chapters (`-map_chapters -1`, #549). In an MKV with chapters
the mp4 muxer writes a `text` track into `init.mp4` and links the video and audio tracks to it with
`tref`. AVPlayer rejects that init segment with CoreMediaErrorDomain -12862 right after it loads
`init.mp4`, before any segment request. To check an init segment, run the segment's ffmpeg arguments
on the file and count the `trak` boxes: a video and audio file has two.

H.264 copied into MPEG-TS always uses `-bsf:v h264_mp4toannexb`. Without it,
an MP4 sample that opens with a 1-byte NAL looks like Annex B, ffmpeg writes
raw length prefixes, and AVPlayer fails with CoreMediaErrorDomain -12971.

HEVC copy (cargo#433): iPhone and Apple TV send `CargoPlaybackCapabilities`
(HEVC, Main 10, Dolby Digital) on the playback session request. The rule is
pure: `CargoStreamPlan.decide` in CargoRemoteKit, with the matrix in
`CargoStreamPlanTests`. A request with no capabilities (older clients,
`cargoctl playback check --legacy`) keeps the old rules: only H.264 is copied.
AVPlayer does not play HEVC from MPEG-TS, so copied HEVC goes into fragmented
MP4 segments (`seg_NNNNN.m4s`, `init.mp4`, playlist version 7 with
`EXT-X-MAP`). Each segment is its own ffmpeg run with `-tag:v hvc1` and
`CargoVODPlanner.fmp4MovFlags`. `frag_discont` with `negative_cts_offsets`
keeps the source time in `tfdt` (ffprobe shows a shifted pts for these files:
read `tfdt` and the `trun` offsets, not ffprobe). `-use_editlist 0` and
`-fflags +bitexact` make every run write the same `moov`, so `CargoFMP4.split`
keeps the first one as the init segment. AC-3 and E-AC-3 audio that starts
after segment 0 (cargo#491): the muxer cannot write `moov` without an audio
packet, so each segment that ends before the first audio packet runs with `-an`
and never writes the init segment, and the first segment with audio writes it
(`CargoVODPlanner.runsWithoutAudio`, `initSegmentIndex`). H.264 stays in MPEG-TS. A failed
key-frame scan for HEVC falls back to the transcode.

Dolby Vision copy (cargo#441): the capabilities carry `dolbyVision`
(`VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC)`). For such a
client, profile 5 and profile 8.1, 8.2, 8.4 go to `copyDolbyVision`
(`vod-hls-dovi`): fragmented MP4 with `-strict unofficial`, the only way the
ffmpeg mp4 muxer writes the `dvcC`/`dvvC` record. Profile 5 is tagged `dvh1`,
profile 8 stays `hvc1`. The master playlist of every HLS mode carries
`CODECS` and `VIDEO-RANGE` from `CargoHLSVariant` (CargoRemoteKit), and
`SUPPLEMENTAL-CODECS` for profile 8. An unknown codec name drops `CODECS`
rather than guess. The resident logs the
mode of each new stream under `playback-health` ("stream opened"), and every
stall line names it.

Play now relays YouTube's own HLS for a video that is not live (cargo#495).
`CargoYouTubeFormats.selectRelay` takes the best video-only H.264 HLS playlist up to
1080p and the audio playlist; the session serves a master playlist and proxies
YouTube's media playlists and segments like a live stream (`livePlaylist`,
`liveSegment`), with no ffmpeg. The URLs are bound to the resident's IP address, so
a screen cannot fetch them itself. A finished playlist (`EXT-X-ENDLIST`) keeps every
segment name. The stream mode is `youtube-relay`. When YouTube offers no such HLS,
or its video playlist does not answer at the start, the session falls back to the
segmenter with the progressive formats (`segmentedFallback`), and a 403 refresh of
a segmenter session stays on the segmenter.

The segmenter (`CargoYouTubeSegmenter`) makes each HLS segment in its own ffmpeg run.
The audio is copied AAC (`-c:a copy`), never encoded per segment: a new AAC
encoder per segment adds a priming frame, and 4 s is not a whole number of AAC
frames, so each join clicks. `-ss`, `-t` and `-copypriorss:a 0` on the input keep
the frames with a time in `[start, start + length)`, so segments join with no
gap and no overlap. `-avoid_negative_ts disabled` stops the muxer from shifting
segment 0. Audio that is not AAC is still encoded per segment and can click. YouTube serves AAC, so this is a fallback.

A menu choice that can be selected uses `CargoMenuChoice` (CargoShared), which draws the system
checkmark. Never add a `checkmark` label to the selected button only: the rows then indent unevenly.

## Apple TV background

`CargoTVOSAmbient.swift` draws the moving background (every `cargoScreenBackground()`). The Metal
shader is a source string that compiles on the Apple TV, so no build needs the Metal toolchain: keep it
that way. A layer draws only while it is on screen, and never during playback. It follows the sun (its
height gives the colours, its direction its place on the screen), the season and the weather. The rules are
`CargoAmbientScenery` in CargoRemoteKit, with tests. The Apple TV reads the weather from Open-Meteo every
30 minutes. It asks for its location once per launch, rounds it to 0.1 degree (`CargoAmbientPlace`), and
uses Amsterdam while it has none. To see a scene at once, launch with `-ambientWeather rain` (`clear`, `cloudy`, `snow`, `fog`)
and `-ambientDate 2026-07-15T21:00`. Cargo has no screen saver
of its own: the person removed the idle clock. Leave the tvOS idle timer alone.

## Saved title pages

`CargoTitleCache` keeps title pages and seasons in `~/Library/Caches/Cargo/titles-v1` and `seasons-v1`, one JSON file per key
(a title under its TMDB key and its IMDb ID). `CargoAnswerCache` serves a saved answer at once and refreshes an old one in the
background: a title after 24 h (1 h when ratings or enrichment are missing), a season after 6 h. It waits for the source only
when nothing is saved or the answer is older than 30 days. A refresh that lost the ratings keeps the older ones. The files hold
source data only: `CargoRemoteController` adds the Library and ledger state each time. Code that writes what it reads (mark a
series watched) passes `mustBeFresh: true`. Raise the folder version when the shape changes. An injected `imdbLiteClient` (tests)
skips the cache.

`CargoCoordinator.startTitlePreload` runs after each background cycle on the resident: the Library, the Cargo saves, then the
Watchlists, one request at a time. `CargoTitlePreloadBudget` holds the limits (OMDb gives a free key about 1000 requests a day).
Trivia and connections load for a few titles per run, only when none are saved, and never while a screen plays. The first
failure ends the run. Logs: category `title-cache`.

## Title trivia

The title page Trivia row and its page (Mac, iPhone, Apple TV, `CargoTitleSubpage`) read `POST /v1/titles/trivia`
(`CargoTitleTriviaRequest`, answer `CargoTitleTrivia`). A plain HTTP GET of the IMDb
trivia page gets a JavaScript challenge (202, empty body), so `CargoIMDbTriviaService`
loads the page in one hidden `WKWebView` with the default user agent, one title at a
time, 25 s per title. IMDb renders only the first items of each category, so before it
reads, the reader clicks the page's "N more" buttons (`expand`, up to `itemCap` 500 items or the
timeout), for trivia and connections alike. It then reads the rendered trivia text and
`__NEXT_DATA__`; `CargoIMDbTriviaParser` (CargoRemoteKit, pure, unit tested) merges them: page order
from the text, ID, category and votes from the data, else from the text. IMDb keeps the spoilers of
each category in its `spoilerSection` (data) and behind a Spoilers button in the same page `section`
(page, `div[data-testid="sub-section-<category>--spoilers"]`); the see-more clicks open it. An item is
a spoiler when either side says so, and a page item in no `sub-section` is a spoiler (fail closed).
The read script takes the item ID from the empty `div id="tr..."` before each `[data-testid="item-id"]`
card, and the votes from the card's `.ipc-voting` counts when they are exact (IMDb rounds 1000 and up
to "4.4K": no votes then). The button selector
(`button.ipc-see-more__button`) is not checked against live IMDb: read `cargoctl trivia tt0111161
--refresh` after a change to IMDb. Never fetch
IMDb from a shell or spoof headers. The cache is one file per IMDb ID in
`~/Library/Caches/Cargo/imdb-trivia-v3` (Cargo has no sandbox): 7 days for a read with items, 1 hour for a failure. After 7 days the old answer still serves at once while the page loads again. A failure has no items
and a `reason`, and the resident logs it under category `imdb-trivia` (`cargoctl logs`).
`cargoctl trivia <imdb-id> [--refresh]` and MCP `cargo_title_trivia` read the same route.

Movie connections (#370) use the same reader. `CargoIMDbPageReader` owns the one hidden
`WKWebView` and the queue, so the resident loads one IMDb page at a time across kinds.
`CargoIMDbPageService<Answer>` caches one file per IMDb ID and shares a load per title. A kind is a
`CargoIMDbPageKind` value (page URL, read script, parser, failure answer): `CargoIMDbTriviaService`
and `CargoIMDbConnectionsService` are those two. A new IMDb page kind adds a kind value, not a
second web view. Connections read `POST /v1/titles/connections`
(`CargoTitleConnectionsRequest`, answer `CargoTitleConnections`: groups by category, each item with
its IMDb ID). `CargoIMDbConnectionsParser` (CargoRemoteKit, pure, unit tested) reads
`__NEXT_DATA__` and the rendered title links under a known category heading; the links win when they
hold more titles, with the data's notes. A kind sets `cacheVersion`; the cache folder name carries
it (`imdb-trivia-v3`), so a parser change that needs a new read raises it. The cache is
`~/Library/Caches/Cargo/imdb-connections-v2`, log category `imdb-connections`. A connected title opens by
`imdbLiteTitle(key: <imdb-id>)` and `CargoIMDbLiteTitle.searchHit`. `cargoctl connections <imdb-id>
[--refresh]` and MCP `cargo_title_connections` read the route. The page shapes in the parser are not
checked against live IMDb: read `cargoctl connections tt0080684 --refresh` and `cargoctl logs` after a
change to IMDb.

## Audio tracks

A Cargo HLS stream carries one audio track. The session request names it (`audioTrack`, the place among
the audio streams, from 0; nil is the first), and the session lists the tracks (`audioTracks`, labels by
`CargoAudioTracks`) only for an HLS stream of a file with more than one. A direct file has no list:
AVPlayer picks among the tracks itself, and the resident ignores `audioTrack`. A pick opens a new session
at the same position, like a new subtitle, and the player keeps it per title (`CargoSessionAudio`).
`TheaterMediaProbe.selectingAudio` moves the audio facts to the chosen stream, so the plan, the `CODECS`
and the `-map 0:a:N` of every HLS path follow it. Theater links stream the first track.
`cargoctl playback check <id> --audio <n>` checks another track.

## Subtitle search

The players search OpenSubtitles through the resident (#481): `POST /v1/subtitles/search` and
`/v1/subtitles/get` (`CargoSubtitleSearch.swift` in CargoRemoteKit, `CargoCoordinator+SubtitleSearch.swift`).
The target is a playback session or a Library ID with season and episode. The list call is
`searchSubtitles` in EasySubsKit (`../easysubs`), so a change there merges in that repo first. The pick
lands next to the media file (a result whose file is already there is `tried`: marked and listed last, `CargoSubtitleSearch.triedLast`) as `<name>.<code>[.sdh].<release>.srt` (`CargoSubtitleFiles.downloadName`; the resident
keeps the release names of the last searches in `subtitleCandidates`); the code must be in `SubtitleLanguage.common`. A
running HLS session cannot add a rendition, so the player saves the language as its subtitle choice and
opens a new session at the same position through the recovery path (`onReload`, not counted in
`maxRecoveries`). The sheet is `CargoSubtitleSearchView` (CargoShared). Apple TV puts All Subtitles in
the transport bar and hides the system Subtitles button with `allowedSubtitleOptionLanguages = ["zxx"]`
(a filter no track passes: tvOS has no switch for the button). The players set `appliesMediaSelectionCriteriaAutomatically = false`: with it on, AVPlayer
applied its criteria again about 1 s after play and cleared the subtitle the player had picked (traced 2026-12-20). `cargoctl subtitles search|get` and MCP
`cargo_subtitles` read the same routes. The iPhone remote searches by the Library ID, season and episode of
the screen's player state and sends the player command `useSubtitle(language)`; the screen saves the language
and reloads through the same path (#523, `cargoctl player <screen> use-subtitle <code>`).
`POST /v1/subtitles/best` (#525, `CargoSubtitleBestRequest`) searches and gets the first result in one call
(`CargoSubtitleSearch.best(in:)`: EasySubsKit orders hash matches first, then downloads). Only
`cargoctl subtitles best`, `cargo_subtitles` action `best` and old app builds call it. The players have no
one-tap button: its icon was the system Subtitles icon, and it picked a result without a list. The players
show the list (Search Subtitles) only. Do not add the button back.

Which files are subtitles of a video, their language and their order are `CargoSubtitleFiles` (CargoRemoteKit,
pure, unit tested). The master playlist names each rendition "<language> · <file name or in video>".
AVFoundation's `displayName` and the system Subtitles menu show the language only (plus SDH or Forced from
CHARACTERISTICS and FORCED), never NAME: checked on 2026-12-16. So the players read NAME from
`commonMetadata` (`CargoScreenTracks.names`) and show their own list, `CargoSubtitleSearchView`: Off and every
track, then the downloads. A new label rule needs no player change. The exact pick per title is
`CargoSubtitleChoiceMemory`; a download forgets it, and the newest file wins its language. Which track a new
player selects is one rule, `CargoSubtitlePick` (CargoShared, tested in `PlaybackSubtitlePreferenceTests`): closed
captions on in Accessibility or no saved language leave it to the system, then a saved Off, the exact pick, the first
full track of the saved language. Theater viewers get
`label` only, never `detail`, which holds a file name.

## Digest and tonight

`cargoctl digest` and `cargoctl tonight` (MCP `cargo_digest`, `cargo_tonight`)
read `POST /v1/digest` and `POST /v1/tonight`. The rules are pure and live in
`CargoDigestBuilder` and `CargoTonight` in CargoRemoteKit, with unit tests.
`CargoRemoteControl+Agent.swift` feeds them the resident state. Runtimes come
from the file health references (TMDB), genres and rating from the title
metadata. A title with no runtime stays in the list and ranks lower. There is
no audience input: Cargo has no solo or together mode.

`cargoctl watched` (MCP `cargo_history`) lists `personalCatalog.viewingHistory`,
newest first. `cargoctl history` is the activity feed, not the viewing history.
`cargoctl player <screen> play <text>` takes a Library ID, a key or a name
(`CargoCLI.lookUpPlayTitle`). More than one match returns the candidates and
sends nothing. Without S E, `CargoNextUp` picks the episode and the resume point.

## Viewing diary

`cargoctl diary` (MCP `cargo_diary`) reads `POST /v1/diary`, `/v1/diary/year` and
`/v1/diary/export` (#106). The rules are pure and live in `CargoViewingDiary`
in CargoRemoteKit, with unit tests and wire fixtures (`DiaryWire.json`). The
diary has no store of its own: it is `personalCatalog.viewingHistory`. A rewatch
is a watch of the same title and episode after an earlier one in the whole
history, even when the earlier one is outside the requested year. The one new
datum is the one-line note per title, `personalCatalog.viewingNotes` (under
every key of the title), set with the catalog change `setViewingNote`. The
Letterboxd CSV exports movies only. The year in review takes runtime and genres
from the SSD copy (`CargoRemoteController.diaryFacts`), so a title that left the
SSD counts as unknown, and the reply says how many. Top directors and together
against solo are not supported and the reply lists them under `unsupported`: do
not guess them. The apps have no diary page yet (cargo#405).

## Followed series

The background cycle fetches each aired episode of a followed series
(`fetchFollowedEpisodes` in `CargoCoordinator+EpisodeFetch.swift`, #407). The
rules are pure and live in `CargoEpisodeFetch` (CargoRemoteKit, unit tested):
which episodes the backfill wants, the 6 h wait after the air day ends (UTC),
the 6 h, 12 h, 24 h, then daily retries, `noRelease` after 7 days, and the
release pick (quality profile, never a season pack). The ledger is the
once-only guard: an episode is claimed with `claimEpisode` and sent only from
`wanted`. Chill: one request per second, 30 per run; a Chill error goes to the
series `lastError`. Check Now is the `checkSubscriptions` command. Feeds are
stored but not read (#16). Get season (`getSeason`, `getSeasonNow`) queues the
missing aired episodes of one season through the same ledger and fetch, using
`CargoEpisodeFetch.missingEpisodes`. Edit profile is `setSubscriptionQuality`
(a nil profile clears `Subscription.quality`). Both are #424.

Add Series (#27) is `CargoAddSeriesPicker` (CargoShared): a Discover TV query
(`CargoDiscoverBrowser`, its own remembered source) with a debounced search and
paging, drawn by `AddSeriesPickerViewController` (Mac, a title card of the
Following page, `PosterGridViewController`) and `CargoAddSeriesPickerView`
(iPhone). A text that is an IMDb ID or link finds that one title
(`TMDBClient.discoverPage` calls `imdbLiteSearch`). Follow is
`followSeries(hit:)` (Mac) and `subscribeSeries` (iPhone), both
`addSeriesSubscription` with the default backfill. The picker shows
`CargoTitleMark.following`.

## Remote volume

`volume(step:)` and `mute` are player commands (#521). The resident does not queue a volume step
for an Apple TV: `CargoCompanionWaker.pressVolume` sends one Companion button press through the
saved Apple TV link, and a TV with no link answers 404. An iPhone screen gets the command and
changes its own player level. `mute` always goes to the screen, which mutes its `AVPlayer`; the
state reports `muted` only when it is true. The iPhone side buttons are `CargoVolumeButtons`: iOS
gives no button event, so it reads the system volume and puts it back. The iPhone remote has no on-screen
volume buttons, and no app has a sleep timer button (`cargoctl` sets one).

## Title logic

One title logic serves every surface. It lives in `CargoRemoteKit`:

- `CargoTitleRef` is the one identity (IMDb and TMDB IDs reconcile). Build one
  from a hit, a library item, a bookmark, an imported row, a subscription, a
  viewing event or a release name (`resolveRef`).
- `CargoTitleState` is everything about a title: Library items, transfer stage,
  Watchlist, watched with date, Not Interested, series progress. The resident
  computes it and serves it in the snapshot (`titleStates`, keyed by TMDB key
  and IMDb ID). `snapshot.titleState(for:)` reads it. Do not add a second copy
  of these rules to an app.
- `CargoTitleVisibility` decides what a list shows. Discover hides watched and
  Not Interested titles, and `showWatched` brings watched ones back. A series
  counts as watched when it has ended and the person watched every episode
  TMDB lists (`CargoSeriesProgress.isWatchedToEnd`). The ended or returning
  state (`CargoSeriesProgress.status`) comes from TMDB `status` in the Mac
  metadata cache, which the resident passes to `CargoTitleStateIndex` as
  `seriesMetadata`. Search,
  Library and History show everything. The Watchlist hides what
  `CargoTitleState.isHiddenFromWatchlist` names (see below). The resident applies it in
  `/v1/discover/query`, trending, recent and genre or company lists, and fills
  the page again after it filters.
- `CargoTitleMenu` is the one title menu: names, order and groups for every
  platform. `CargoTitleMenu.sections(for:supported:)` returns the sections:
  primary (Play, Resume, Search), Open, Watch Status (a submenu with Watchlist,
  Watched, Not Interested and Log Another Watch for a watched movie) and more
  (Share in Theater, Follow, Keep Forever, Trash). Every platform renders
  the sections with a separator between them and lists only the actions it can
  run (`supported`). Mac builds it with `coordinator.titleMenu(for:supplied:)`
  (`RowAction.children` is the submenu), iPhone with `CargoTitleMenuView`,
  Apple TV with `CargoTVOSMenuSections` in `CargoTVOSTitleActions`,
  `CargoTVOSHitActions` and the title page More menu. The Apple TV title pages name their
  main button, the Watch Status button and Start Over from `CargoTitleMenu.pageRow`
  (`CargoTVOSTitleActionRow`). Series subscriptions match through `CargoTitleRef`
  (`series(matching:)`), on Mac and iPhone, so the Follow name and the tap agree.
  A Mac row names Follow through `titleMenu(named:)`. Apple TV has no Follow,
  because its client model has no subscription command. A page supplies only
  the actions it alone can run. Never name a title action in a page.
- A downloaded YouTube video has no `CargoTitleState` (no TMDB or IMDb ID). Its menu is
  `CargoTitleMenu.videoSections` with `CargoVideoMenuState`: Play or Resume, Mark Watched
  (YouTube videos only), Keep Forever and Trash. A YouTube search result is `CargoYouTubeResultRow` (CargoRemoteKit): the apps
  only render it. Get state is `snapshot.youtubeGetState(videoID:)`. The YouTube scope, Get
  and Play now show only while `snapshot.isYouTubeReady` (the key and every tool). A YouTube
  search runs on submit, never while the person types, because each search costs API quota.
  Discover has one query (#482): a switch between Movies, TV and YouTube keeps the text and
  searches it at once in the new pill. The switch to YouTube with text counts as a submit.
  A result, a downloaded video and a channel upload open the video page
  (`CargoYouTubeVideoDetail`), and its channel link opens the channel page
  (`CargoYouTubeChannelPage`). These pages use `videos.list`, `channels.list` and
  `playlistItems.list` only, never `search.list`, and the resident caches them 24 hours.
- A title page shows one action row from `CargoTitleMenu.pageRow` on every platform: the
  primary button, the Watch Status button, then one More menu. The primary button is Play or
  Resume for a title in the Library, named with what plays (`CargoNextUp.playTitle`, such as
  "Resume S2 E4"). Else it is Search (it opens the release search; a release row has Get), and after a send it shows the transfer stage until Play
  replaces it, while the page stays open (`snapshot.pageState(for:title:year:)` adds the
  stage). The Watch Status button is a bookmark (`bookmark.fill` when the title is on the
  Watchlist, watched or Not Interested, `CargoTitleMenu.watchStatusSymbol`) whose menu holds
  every watch action (`CargoTitlePageRow.watchStatus`). The More menu holds no watch action and
  lists the page extras (Start Over, Find Releases, Find Better Release) first. A page hides the More button when its
  menu has no item. Find Better Release (`CargoBetterRelease`, CargoRemoteKit) is a page extra that a page
  supplies only for a Library movie whose file format the resident has read (`CargoLibraryFiles`). The release
  list of each platform filters through `CargoBetterRelease.filter`: it never sends or removes anything. Never add a flat button or a "+" for
  a title action to a page. The one exception is the Keep button on the
  Leaving Soon line (see Watched clean-up).
  While another screen holds a Library title (`CargoScreenList.playingScreen`), the primary button reads
  "Playing on <screen>" or "Paused on <screen>" (`row.playingOn`): the tap opens that screen's controls on
  Mac and iPhone, and on Apple TV plays the same episode here from the screen's live point.
- The title artwork is the one trailer entry point on Mac, iPhone and Apple TV: a button with
  the Watch Trailer capsule (`CargoTrailerPlay.item`) and the label "Play trailer"
  (`CargoTrailerPlay.accessibilityLabel`). No menu lists the trailer. Apple TV has no web view:
  it streams the trailer through the resident like Play now (`CargoTrailerPlay`, only while
  `isYouTubeReady`), and focus returns to the artwork when the player closes. Play or Get keeps
  the default focus.
- Each platform has one title page per `CargoTitleRef`. Apple TV routes every poster through
  `CargoTVOSTitleRoute`, which shows the Library page while the Library has the title and the
  Get page otherwise. Mac and iPhone use one page view for every title
  (`DiscoverDetailViewController`, `CargoTitleDetailView`). Find Releases never closes it.
- A Library title page shows the media file name: one line for a movie or a video
  (`CargoLibraryFiles.titleFileName(of:)`, from `relativePath`), and one line under each
  episode row of a series. Episode names come from `POST /v1/library/files`
  (`CargoLibraryFiles`, `cargoctl library files`). Only the last path component leaves the
  resident, never a folder. Discover lists never show a file name. A YouTube video (an item with a
  `videoID`) shows none on any page. A local video on a video shelf keeps its file name. Under the
  file name, a movie and each episode show the format line `CargoMediaFormat.line` ("4K · HEVC ·
  Dolby Vision · Dolby Digital Plus 5.1", #531). It comes from the file health cache
  (`CargoFileProbe.format`, keyed by `fileHealthKey(of:root:)`), never from a probe on page open. A
  video has none. The web Theater uses the same `CargoMediaFormat.resolutionLabel`.
- `CargoTitleMark` reads `CargoTitleState` on every platform. A poster draws no icon and no "In Library"
  label on any platform: VoiceOver says the marks. Icons show only on video thumbnails, watched episode stills,
  the Add Series picker and the Mac filmography table. A title on its way keeps its step badge.
- iPhone and Apple TV load every image through `CargoArtworkImage` (CargoShared, #232): one decoded
  memory cache, one download and decode per URL, off the main thread. Do not use `AsyncImage` there.
- A poster view takes its first-load state from `CargoPosterPlaceholders.phase`: poster-shaped
  placeholders in the row or grid, the cards (a refresh keeps them), the empty state, or the
  error. Mac (`PosterGridViewController.placeholderCount`), iPhone
  (`CargoPosterPlaceholderGrid`) and Apple TV (`CargoTVOSPosterPlaceholderRow` and `Grid`)
  only render it. Never show a spinner in place of posters.
- Discover lists on the clients also filter the loaded rows through
  `CargoTitleVisibility`, so a title that changes state leaves at once.

Continue Watching has one rule set, `CargoContinueWatching` (cargo#291): at least 30 s of play, not in the last
tenth, and touched in the last 7 days. A title still in its first tenth leaves after 2 days, unless the show has a
watched episode. A new episode (`addedAt` of the show) restarts the time. Only the list and the video shelf row apply
the 30 s and idle rules: `nextUp` and Resume keep the position.

A title is on the Watchlist, watched, or neither, and watched wins. Not
Interested excludes both: marking it removes the Watchlist entry and clears
Watched, and marking Watched or adding to the Watchlist clears it. A row that
the imported IMDb list holds leaves the Watchlist too (`onWatchlist` and
`isHiddenFromWatchlist`), and Undo Not Interested brings it back. Every save
(title page, Import from Link) goes through `CargoPersonalCatalog.noteSaved`.
The resident enforces this in `CargoCoordinator+PersonalCatalog.swift` and
`setIMDbLiteBookmark`. There is no user rating.

The imported IMDb Watchlist is an intake source for Cargo's Watchlist. Cargo
never writes to the IMDb list. Dismiss from Watchlist (`CargoTitleAction.dismiss`,
`CargoPersonalCatalogChange.setDismissed`) stores `dismissedAt` on the personal
catalog entry. The imported row stays hidden on every list while IMDb holds
it, across refreshes and restarts. Search is the exception: it shows everything. IMDb adding the title after that date
imports it again (`CargoPersonalCatalog.isDismissed(addedAt:dismissedAt:)`).
`CargoTitleState.isImported` and `isDismissed` carry it. The menu offers
Dismiss for a title on the Watchlist only through the import. Remove from
Watchlist on a saved title also dismisses its imported row, and a new save
clears the dismissal. Dismiss never changes Watched, Not Interested, the trash
date or the Library.

Viewing history (`CargoPersonalCatalog.viewingHistory`) outlives the media.
Each `CargoViewingEvent` keeps the title, year, IDs, episode and source
(manual or playback). Trash, rescans and restarts never remove an event, and
`CargoViewingEvent.isAvailable(in:libraryAvailable:)` matches by ID, so a file
added again under another name reconnects. A rewatch is its own event. Only
the person changes an event: `setViewingEventDate` corrects one date and
`removeViewingEvent` removes one event (Mac, iPhone, `cargoctl watched date`
and `watched remove`).

The library trash queue also hides a title from the Watchlist and the Library.
A title whose library item waits in `pendingLibraryTrash` (any status, also
while an active Theater link holds it) sets `CargoTitleState.isTrashPending`.
`CargoTitleVisibility` (the `.watchlist` and `.library` contexts and
`isVisibleInLibrary`) and `CargoRemoteSnapshot.visibleLibrary` hide it from the
Watchlist, the Library lists, Continue Watching, Leaving Soon, the Top Shelf,
Cmd-K search, the digests and `cargoctl library` on Mac, iPhone and Apple TV.
Pending Trash still lists it. Cancel Trash Request shows it again. When the
trash completes, the resident stores `trashedAt` on the
personal catalog entry, removes the Cargo save, and the Watchlist keeps the
title hidden until the person saves it again or IMDb adds it after that date.
A new save clears `trashedAt`. Not Interested and Watched do not change. A
Watchlist list on any platform filters through `isVisibleOnWatchlist`, never
its own check. The Apple TV Watchlist lists Cargo saves only. Cargo has no
automatic fetch from the Watchlist: Get is a manual action.

Watched clean-up (`CargoLibraryCleanup` in CargoRemoteKit, `CargoCoordinator+Cleanup.swift`)
moves a done title to the Trash through the same queue. Keep Forever is
`keepForever` in the personal catalog, and `CargoTitleState.isKept` carries it.
A title leaves `waitDays` after the later of its done date and
`cleanupActiveSince` (set when clean-up first runs or is turned on again), never
sooner. Exposure: a daily Leaving Soon notice from the resident
(`noticeLeavingSoon`, each title named once), the Leaving Soon row on Apple
TV Home, the section on the iPhone Library, and a Keep button on each title
page. Text and rules for these live in `CargoLibraryCleanup`. A change to the rule changes its unit tests too. Never move a file by any other
path.

CargoRemoteKit owns every command, route and snapshot type. The Mac maps its
domain models to the wire types in `CargoRemoteWireMapping.swift`. A mapping
never copies a local path, bookmark or credential into a wire type. The test
`CargoRemoteWireFormatTests` compares every command and the snapshot with JSON
fixtures, so a wire change shows up as a failed test.

- The Apple TV Top Shelf extension must use XcodeGen type `app-extension`
  (links `_NSExtensionMain`). Type `tv-app-extension` links the legacy
  `_TVExtensionMain`; tvOS 26 never runs it and shows the static banner.
- On tvOS an app may write in the App Group container only under
  `Library/Caches`. A write to the container root fails.

## Registries

Shared words and rules live in one registry in CargoRemoteKit. The apps only render them.

- Status words and badge tones: `CargoStatusRegistry.swift`. `CargoPipelineStep` is the
  journey of a file (Wanted, Unconfirmed, Waiting, Transferring on Put.io, Seeding,
  Available, Downloading to the Mac, In Inbox, In Library, Completed for a transfer or job
  row, Failed, Cancelled, Library Offline). `CargoStatusLabel` is one word and one
  `CargoStatusTone`, and its static members hold the words outside the pipeline (On
  Watchlist, Incomplete, Paused, Views Used and others). Every source maps onto it with
  `badge` or `step`: `CargoTitleStage`, `CargoWatchlistProgress`, `CargoYouTubeGetState`,
  `CargoDownloadJob`, the transfer, sync, Theater link and schedule statuses, and
  `CargoEpisodeStatus`.
- An app never writes a status word and never picks a badge colour. Each app maps a tone
  to a colour in one place: Mac `CargoStatusTone.color` in `Theme.swift` (used by
  `StatusBadgeView`), iPhone in `CargoPosterViews.swift`, Apple TV in `CargoTVOSTheme.swift`.
- Never filter, sort or count by comparing a label string. Switch on the enum case
  (`CargoWatchlistProgress`, `journeyOrder`, `isOnItsWay`).
- The wire keeps its `statusLabel` strings for old clients. The resident fills them from
  the registry. A new client reads `status.badge`.
- A new status word goes into the registry and its unit tests (`CargoStatusRegistryTests`):
  every word non-empty, one word per step, one tone per word.
- Shared wording: `CargoCopyRegistry.swift`. The apps never write these strings:
  - Kind nouns: `CargoIMDbLiteMediaType.noun` and `CargoRemoteLibraryKind.noun` ("Movie",
    "TV Show", "Video"). "TV" is only the plural pill (`title`). "Series" stays the Following
    filter word (series against feeds).
  - The metadata line: `CargoTitleLine` (kind, year, then extras, " · "). A Discover hit uses
    `CargoTitleLine.hit`, with "Watched <date>" in one date format (`CargoTitleLine.date`).
    Mac and iPhone list rows read it through `CargoDiscoverRowPresentation`.
  - The episode code: `CargoEpisodeCode` ("S2 E4"). A file name, a release query, a stored
    key and the calendar UID keep `S02E04`: never use the code there.
  - The runtime: `CargoTitleFacts.runtime(minutes:)` ("1 hr 52 min").
  - Empty lists: `CargoEmptyState.make(_:_:)`, one entry per `CargoEmptyList`, in sentence
    case. Remote mode, a filter, the resident name or a query go in `CargoEmptyContext`. Mac
    renders `EmptyState(_:)`, iPhone and Apple TV `CargoEmptyStateView`.
  - Errors: `CargoErrorCopy` ("Can’t reach <name>", "Couldn’t load <thing>", the button
    "Try Again"). A failed transfer or job keeps its own action, Retry.
  - Disk lines: `CargoDiskText`, `CargoLibraryDiskSummary` and `CargoRemoteDiskUsage`
    (`freeLine`, `usedLine`, `freeShort`) for Put.io and the Library volume alike.
  - Action names outside the title menu come from `CargoTitleMenu`: `open` for every row that
    opens a title, `trash`, `get` (a release row too), `findReleases`, `follow(isFollowed:)`
    (a YouTube channel too). `get` names a button that sends one thing (a release row, a
    YouTube video); `search` names the title button that opens the release search.
- A new shared word goes into the registry and its unit tests (`CargoCopyRegistryTests`).
- List rows and list controls: `CargoRowRegistry.swift`. Each list has one pure
  presentation type, and Mac, iPhone and Apple TV only render it:
  - Following: `CargoFollowingList` (sections Upcoming, Following, Feeds),
    `CargoFollowingFilter` (All, Series, Feeds), `CargoScheduleRowPresentation` and
    `CargoSubscriptionRowPresentation`. Dates are relative (`CargoRelativeStamp`) with a
    stale flag.
  - Watchlist: `CargoWatchlistFilter` and `CargoWatchlistSort`. The filters are predicates
    over `CargoWatchlistProgress`. "On Put.io" is `isOnPutIO` (transferring, available or
    syncing). A saved title takes its progress from its title-state stage
    (`CargoWatchlistProgress.saved`).
  - Library: `CargoLibraryRowPresentation` (one detail line for a movie, show, video or
    local video, never a folder path; notes; one badge order: pending trash, Leaving Soon,
    file health, Unmatched or Not Looked Up, Incomplete, Complete), `CargoLibraryCheck` and
    `CargoLibraryFilter` (Hide Watched and Show Only).
  - Theater: `CargoTheaterFilter` (All, Active, Ended) and `CargoTheaterShareLine`.
  - Releases: `CargoReleaseDisplay` (chips, `sourceLine`, `numbersLine`) and
    `CargoReleaseSendState` (Get, Getting…, Sent, Unavailable).
  - Put.io Files (`CargoPutIOFileRowPresentation`), Inbox (`CargoInboxRowPresentation`), Activity
    (`CargoHistoryRowPresentation`), the Mac search window (`CargoSearchHitLine`) and the imported
    Watchlist line (`CargoWatchlistRowLine`). Their words are in `CargoRowText`.
  - A new list filter, sort or row line goes into this file and `CargoRowRegistryTests`.

## YouTube Discover

ADR 0003 (`docs/adr/0003-youtube-discovery.md`) is the spec. Every number sits in
`CargoYouTubeDiscoverPlan` (CargoRemoteKit). Do not copy one into an app.

- The ranker is a pure function in CargoRemoteKit (`CargoDiscoverRanker`). The resident job
  (`YouTubeDiscoverService`) reads the feeds, keeps the signals and saves everything in
  `Application Support/Cargo/youtube-discover.json` (no key, no path). Rows come from the saved
  candidates and the live signals, so feedback shows at once and costs no quota.
- The job runs every 3 hours and on demand. Every API call of the job counts against the daily
  budget (1,500 units) through the task-local `YouTubeClient.discoverSpend`. A search or a page that a
  person opens does not count. Never add a Discover call outside that task.
- Routes: `/v1/youtube/discover` and `/v1/youtube/feedback`. CLI: `youtube discover`,
  `youtube feedback`. A feedback name is `CargoYouTubeFeedbackAction`, one list for every screen.
- The Following source reads `state.youtubeFollows` (#248) through `inputs.followedChannelIDs`. Follow and
  Unfollow record a signal with `noteChannel` in `CargoCoordinator+YouTubeFollow.swift`.
- The screens draw `CargoYouTubeDiscoverState` and never rank. A hide goes through `CargoUndoQueue`
  (`.discoverVideo`, `.discoverChannel`) and the screen filters with `state.hiding(videoID:)` and
  `hiding(channelID:)`. The feedback goes to the resident after the undo delay. Add a new row in the
  ranker (`CargoDiscoverRanker.rows`), never in a screen.
- Seeds (`CargoYouTubeSeed`, route `/v1/youtube/seeds`) are in `youtube-discover.json`. A topic runs
  `search.list` (100 units) at most once a day and keeps its video IDs. The text rules (what is a topic,
  a channel or a playlist, the daily cost line) live in `CargoYouTubeSeeds.swift`. Removing a seed goes
  through `CargoUndoQueue` (`.discoverSeed`).

## Film lists

Criterion Collection, Letterboxd Top 500 and IMDb Top 250. The code says "film list", because "collection" is a TMDB franchise. The shared rules (ranks, matching, progress, refresh policy) are `CargoFilmLists.swift` in CargoRemoteKit, and the apps only render them. The resident's `CargoFilmListService` fetches once a week, keeps the last good copy in `Application Support/Cargo/film-lists.json` and puts the lists in the snapshot. A list never starts a search or a download.

- Sources: Wikidata P12279 for Criterion (criterion.com answers 403), the official Letterboxd list and film pages (one page per second, each film page once), and `chartTitles` on the IMDb GraphQL API (the imdb.com chart page is a JavaScript challenge). Do not fetch these pages from a shell.
- A fetch replaces the saved list only when `CargoFilmListRefreshPolicy.accepts` takes its length.
- `cargoctl film-lists [refresh]` and MCP `cargo_film_lists`. Failures are in the `film-lists` log category.
- A list page in Discover is filtered and sorted in the resident before paging (`CargoDiscoverPlan.filterLocal`
  and `sortFilmList`), from the TMDB facts in each saved match. `CargoDiscoverQuery.validated()` drops the
  filters a list cannot apply. A new filter must work here or be dropped there and hidden on every screen.
- In the Library a film list keeps the chosen sort. `CargoLibraryFilter.listOrder` is the list's own order,
  on until the person picks a sort.

## Shelves

A shelf is a folder under the library root with a stable ID, a media type and
optional TMDB genre IDs (`CargoShelf`, in CargoRemoteKit; stored in
`settings.shelves`). Movies and TV Shows are not shelves: a nil `shelfID` means
built-in. Routing happens only when Cargo organizes a new file
(`shelfForNewFile` in `CargoCoordinator+Shelves.swift`). A title already in the
library keeps its shelf. Cargo never moves existing files on its own. Move to
Shelf (`moveLocalLibraryItem`) never overwrites and refuses a title that a
Theater link uses. A downloaded video moves only to another video shelf (never
to Movies or TV Shows), and its `.cargo-video.json` sidecar moves with it. The shelf commands are cases of `CargoRemoteCommand` in
CargoRemoteKit.

A shelf has three options, all optional on the wire so older state and
clients decode: `showInHome` (nil means true), `keepTitles` (nil means false)
and `sort` (`CargoShelfSort`, nil means the app's own sort; an unknown value
decodes as nil). `CargoShelf.showsInHome(shelfID:shelves:)` decides the iPhone
All scope, the Apple TV Home rows On Your Watchlist and Recently Added, and the
Top Shelf. Continue Watching and Leaving Soon ignore it. `keepTitles` sets
`CargoCleanupLibraryItem.isOnKeptShelf`, and `CargoLibraryCleanup` never lists
such an item. Movies and TV Shows have no options.

iPhone and Apple TV browse a shelf's real folders (#210) with
`CargoShelfFolders`, built from each item's `relativePath` in the snapshot. No
request and no file move is involved. A folder with one title and no subfolder
shows as the title. The YouTube shelf does not browse (`browses(_:)`). The Mac
Library lists a shelf flat.

The Mac shows the built-ins as shelf rows: the Settings shelf list and the Library
shelf pills list Movies and TV Shows first. They are not in `settings.shelves`.
Their folders are `moviesDirectoryName` and `tvShowsDirectoryName`, and
`shelfID == nil` on the wire still means built-in. The Library has no All tab.
It lists Movies, TV Shows and each shelf as capsule pills (`CargoShelfPillButton`, the
selected yellow pill has black text and icon, as on the iPhone). Next to the pills, a filter menu has
Hide Watched and the Show Only checks (`CargoLibraryFilter`), the same as the iPhone.

### Routing order

`CargoShelf.route(kind:genreIDs:shelves:isPerformance:)` picks the shelf for a
new file. The rules, in order:

1. Collect every shelf whose media type takes the item and whose genre IDs
   meet the TMDB genres (`matches`). No match: the built-in Movies or TV Shows.
2. One match: that shelf.
3. More than one match and one of them has the Music genre (10402)
   (`needsPerformanceTest`): a performance goes to the first Music shelf. Any
   other title goes to the first shelf without the Music genre. TMDB gives
   concert films and music documentaries both Music and Documentary, so the
   genres alone cannot separate them.
4. Otherwise the first match in the order of `settings.shelves`.

`CargoShelf.isPerformance` tests the file name and the title for words such
as concert, live at, unplugged, opera, ballet and the big festival names.
When that finds nothing, `shelfForNewFile` asks TMDB for the title keywords
(`TMDBClient.keywordNames`) and tests them too. A failed keyword call counts
as "not a performance". Each file that needed the test gets an info line in
History: "Sent to <shelf>", with the reason. The Mac Settings shelf page has the same rules as a note. The
apps show no other routing control.

### Shelf symbols

`CargoShelf.symbol` is an optional SF Symbol name. `displaySymbol` falls back
to `rectangle.stack`. Movies is `film` and TV Shows is `tv`. The Mac Settings
shelf list offers `symbolChoices`. `cargoctl shelves set <id> --symbol <name>`
accepts any name that `NSImage(systemSymbolName:)` knows, and `--symbol ""`
clears it. The Mac shelf pills, the iPhone shelf bar and the Apple TV tabs use `displaySymbol`.

### iPhone Library scope

The iPhone Library has a pinned row of capsules: All, Movies, TV Shows, then
one per shelf (`CargoLibraryScope`, saved in `cargo.library.scope`). The
checks (Incomplete, Unmatched, Leaving Soon, Health) are not tabs. They are a
"Show Only" choice in the filter menu (`CargoLibraryCheck`). An orange capsule
shows the active check and clears it.

### Local videos on a video shelf

A shelf with media `video` holds local files that are not YouTube downloads
(no `videoID`), for example the Practice shelf. After each library scan,
`scheduleLocalVideoArtPass` sends these files to `CargoLocalVideoArt`:

- It probes the length and takes one frame with ffmpeg at 25% of the length,
  at most 90 seconds in, 640 pixels wide. AVAssetImageGenerator is the
  fallback. It does each file once, and again only when its size or date
  changes.
- It writes to `<libraryRoot>/.cargo-cache/local-video-art` on the library
  volume: the JPEGs and `index.json` (relative path, size, date, length,
  thumbnail name). Nothing goes on the internal disk. With the volume
  unmounted there are no thumbnails and no lengths until it is back.
- The thumbnail name is an HMAC-SHA1 of path, size and date, with a 32-byte
  key file (mode 0600) in the same folder. The name is the capability: the
  route `GET /v1/library/thumbnails/<name>.jpg` needs no token
  (`isLocalVideoArtRequest`). It serves only names of 40 hex characters that
  are in the index. Every other route still needs the token. The remote API
  port is never on Funnel.
- The wire item gets a relative `thumbnailURL` and `durationSeconds`. Clients
  resolve the relative URL with `CargoResidentAddress.resolve`, which each
  client model sets on connect.

`CargoVideoShelfLayout` (cargo#346) decides the sections of every video shelf
on Mac, iPhone and Apple TV. The channel is the item's `channel`: the YouTube
channel folder or the local folder. Up to `gridLimit` (24) videos give one
grid, newest first. More give rows: Continue Watching, New (unwatched, added in
the last 14 days), one row per channel with 3 or more videos (ordered by newest
upload), Other Channels, and All Videos with the sort bar
(`CargoVideoShelfSort`). The upload date and the channel ID come from the
sidecar (`uploadDate`, `channelID` on the wire). `snapshot.videoShelfDescriber()`
reads play positions and the watched log once per list. A channel row header
opens the Library channel page (name, count, sort bar, downloaded videos,
Follow). Change the numbers and the order only in `CargoVideoShelfLayout` and
its tests. The Apple TV Home YouTube row shows only items with a `videoID`.

Local videos have no watched state, no Continue Watching and no clean-up:
`personalTitle` needs a `videoID`. Folders inside a movie shelf (for
example Documentaries/Zappa) are not groups yet (cargo#210).

## My services

The resident stores `myServices` (TMDB provider IDs and names, no prices) in
its state file. `CargoRemoteController+Services` serves `/v1/services`,
`/v1/services/set`, `/v1/availability` and `/v1/services/watchlist`. Offers
come from one TMDB `watch/providers` call per title, cached 24 hours in
`titleOffersCache`. The Watchlist status math (on my services, not on them,
not streaming) is pure and lives in `CargoServices.swift` in CargoRemoteKit.
TMDB has no leaving-soon data. The status covers saved Watchlist titles only,
not the imported IMDb list. Cargo keeps no prices and gives no subscription
advice: mz removed both on 2026-12-05.

A title page shows availability as provider chips:
`CargoTitleAvailability.chips()` (order, the check badge for my services, "+N",
TMDB's watch page link) and `CargoProviderChipsView`, both in CargoRemoteKit.
Apple TV passes `opensLinks: false`. `showsOnTitlePage(state:)` hides the chips
on an owned Library title that Cargo can play. Ratings work the same way:
`CargoTitleRatings` (order, bands, vote counts, VoiceOver text) and
`CargoRatingChipsView`. The Mac hosts both views in an `NSHostingView`. No
surface formats, orders or colours a rating or a provider itself.

`CargoTitleEnrichment` (CargoRemoteKit) holds the IMDb vote histogram and the Bechdel test result of a
title. `CargoRatingChipsView` draws the histogram inside the IMDb chip and the Bechdel badge on every
platform. The resident fetches
them in `TitleEnrichmentService`: the votes from IMDb GraphQL (`IMDbGraphQLClient`, shared with the
Watchlist import, cached 7 days) and the tests from Wikidata P5021 (cached 30 days). A failed call shows
nothing and is not cached. Do not use the Wikidata label service (`SERVICE wikibase:label`): it timed out.
The bechdeltest.com API is gone (410). A new test is a new `CargoTitleAssessment.Kind` with its Wikidata ID.

## Surfaces

`PLAN.md` "Surfaces (app map)" gives each app one job and lists what it owns.
Read it before you add UI. Name the surfaces in the issue. A PR that adds UI
outside the map explains why and updates the map in the same PR.

## Feature map

`features.json` says what each surface does: `mac`, `ios`, `tv` and `cli`
(cargoctl and cargo-mcp). It holds one status per feature and surface:
`ships`, `partial`, `planned` or `no`. The surface jobs are in `PLAN.md`
"Surfaces (app map)". The standard is
[feature-map.md](https://github.com/michellzappa/factory/blob/main/standards/feature-map.md).

- A PR that adds, removes or changes a feature on a surface updates its row
  in the same PR.
- Run `node Vendor/factory/features.mjs --write` after each edit. It writes
  `FEATURES.md`. Never edit `FEATURES.md` by hand.
- `partial` and `planned` need a ref to an open issue, like `cargo#185`.
- CI (`.github/workflows/checks.yml`, Linux, through `scripts/verify`) runs
  `node Vendor/factory/features.mjs --check`.
  `node Vendor/factory/features.mjs --gaps` lists the open gaps.
- Each surface lists its code in `paths`. Shared code (`Sources/CargoShared`,
  `Packages/CargoRemoteKit`) is in no `paths`. A new folder for a surface goes
  into its `paths` in the same PR.
- The factory copy sits in `Vendor/factory/`, next to `Vendor/itsytv-core`. The
  sync tool writes `vendor/factory`, which is the same folder on a
  case-insensitive disk. Never edit the copy. Run `node
  ~/Dev/factory/tools/sync.mjs <this repo>` to update it. The sync copies
  `changelog.mjs`, `features.mjs`, `haptics.mjs`, `site-check.mjs` and `version.mjs`. In CI and scripts call
  them as `Vendor/factory/...`: Linux is case-sensitive.

## Factory

Cargo is the `cargo` target of the factory (`michellzappa/factory`). The
procedure is `RUN.md` there, the rules are `standards/factory.md`, and the
Cargo playbook is `targets/cargo.md`. `docs/MILESTONES.md` ranks the
milestones. The first milestone with open issues is the active one.

## Parity

Cargo follows the factory
[every-platform standard](https://github.com/michellzappa/factory/blob/main/standards/every-platform.md).
A change ships on every surface in one pass.

- One PR changes every surface that `features.json` marks `ships` or
  `partial` for the feature. When the change needs more than one repo, open
  linked PRs and merge them in order: the shared source first.
- A surface that cannot follow now is `partial` or `planned` in the same PR,
  with an open issue in `refs`. Never leave a `ships` cell that is not true.
- Shared rules live once, in CargoRemoteKit or in the resident's response. A
  surface only renders them. Name the module in the feature's `owner`.
- A PR body has the line `Parity: none` when no feature changes (a bug fix, a
  refactor, a dependency bump). CI runs
  `node Vendor/factory/features.mjs --pr origin/main` on each pull request,
  with the PR body in `PR_BODY`. It fails when the diff touches the `paths`
  of a surface, `features.json` is not in the diff, and the body has no
  `Parity: none` line. Editing the PR body runs the check again.
  `scripts/verify` runs it.
- A deliberate difference between surfaces is written down with its reason
  in `PLAN.md` "Deliberate differences". A difference that is not written
  down is a bug.

## User docs

User guides live in [README.md](README.md) and `docs/`:

- `docs/how-it-works.md` (resident topology, pipeline, surface jobs, which files play direct, remux or transcode, glossary)
- `docs/setup.md` (Mac setup, pairing, optional integrations)
- `docs/library-and-automation.md` (naming, shelves, `_Inbox`, automation, clean-up, File Health, disk)
- `docs/discover-and-watching.md` (Discover, YouTube, title pages, Import from Link, My services, playback, Theater, Diagnostics)
- `docs/cli-and-mcp.md` (`cargoctl` and `cargo-mcp`)
- `docs/privacy.md` (privacy policy and troubleshooting)
- `docs/haptics.md` (haptic vocabulary and the moments table; only `CargoHaptics.swift` calls a haptic API)
- `docs/building.md` (XcodeGen, build commands, Top Shelf, signed installs)

A PR that changes `features.json`, `SettingsPages.swift`, `CargoCLI.swift` or `CargoMCP.swift` updates the matching guide in `docs/` in the same PR.

## Writing

Docs, comments and commit messages use Simplified Technical English: active
voice, short sentences, one word for one thing. No em dashes in UI copy.

One word for following a series or a feed in UI copy: the action is Follow
and Unfollow, the list is Following, the history says Followed and
Unfollowed. A followed series gets each new episode when it airs; Unfollow
stops new downloads and keeps the files. Code, the wire (`subscriptions`,
`CargoRemoteSubscription`) and `cargoctl subscriptions` keep the old name.
Follow is not Watchlist: Watchlist saves one title to watch later.
