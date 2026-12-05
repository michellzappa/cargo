# Working on Cargo

Cargo moves media from Put.io to a local SSD library, with an IMDb watchlist,
TMDB metadata, subtitles and a remote API over Tailscale. AppKit, Swift 6,
macOS 14, bundle id `app.cargo.Cargo`. `PLAN.md` and `BUILD_ISSUES.md` hold
the design and the open risks.

## Build

XcodeGen owns the project. Edit `project.yml`, then run `xcodegen generate`.
`Cargo.xcodeproj` is not in git. Never hand-edit it.

- `./scripts/build-app.sh` regenerates the project and the icon, builds
  Release, signs with the stable Apple Development identity and installs to
  `~/Applications/Cargo.app` (`--system` for `/Applications`). `--debug`
  builds Debug. It also installs `cargoctl` and `cargo-mcp` to `~/.local/bin`.
  This is for mz's Mac.
- After making and verifying Cargo changes for mz, install the signed build on
  mz-mini with `./scripts/build-app.sh`. Relaunch Cargo and use `cargoctl status`
  to verify the running build.
- Use `./scripts/install-ios.sh Air` for signed installs on mz's iPhone. It
  reads the release version from `Resources/Info.plist` and advances the
  installed build number when the git count does not advance.
- The green gate is the CI build (`.github/workflows/build.yml`):

```bash
xcodegen generate && xcodebuild build -project Cargo.xcodeproj -scheme Cargo -configuration Debug -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO -quiet
```

Run it on mz-mini with `remote-build '<command>'` from inside the clone. Do
not build Swift on the laptop.

CI also runs `xcodebuild test` and a Release build. Release can fail where
Debug passes (`-O`, strict concurrency), so run both.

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
  mkdir -p build/icons
  swiftc -swift-version 6 Sources/CargoShared/CargoBrand.swift scripts/render-icons.swift -o build/icons/render-icons
  build/icons/render-icons
  ```
- EasySubsKit (`michellzappa/easysubs`) is still a path dependency
  (`../easysubs`). Clone it next to this repo. CI checks it out as a sibling.
- SwiftNIO is pinned by version in `project.yml` (the remote API server).

## Release

`.github/workflows/release.yml` runs on a `v*` tag. The tag must match
`CFBundleShortVersionString` in `Resources/Info.plist`. The workflow archives a
universal app, signs it with Developer ID, notarizes, staples and publishes a
zip plus `SHA256SUMS` to GitHub Releases.

- Add a `CHANGELOG.md` entry `## X.Y.Z - YYYY-MM-DD` before you tag. The app
  bundles the file for HouseKit's About pane.
- The workflow needs six secrets: `APPLE_TEAM_ID`,
  `APPLE_DEVELOPER_CERTIFICATE_P12_BASE64`, `APPLE_DEVELOPER_CERTIFICATE_PASSWORD`,
  `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_PRIVATE_KEY_BASE64`.

## Traps

- A paired client must never create a Theater link from a file path. `/v1/commands`
  refuses `filePath` in `createTheaterShare`. `cargoctl theater share <path>` uses
  `/v1/local/theater-share` (CLI token, loopback only), and
  `TheaterPathPolicy` keeps the resolved path inside the library folder.
- This repo has no Actions secrets. Every release run failed, so `v0.4.0`
  and `v0.8.0` are tags with no GitHub release.
- `scripts/build-number.sh` prints the build number (commit count) and the
  short SHA. The SHA ends in `-dirty` when the tree has changes.
- Debug builds load `Cargo.debug.dylib`. `build-app.sh` signs nested code
  first, else dyld rejects the dylib.
- The App Store Tailscale binary acts as a CLI only when `SHLVL` is set.
  Cargo sets it. Plain HTTP to a tailnet name needs the `ts.net` ATS
  exception in `Info.plist`.
- Emptying the Put.io trash cannot be undone. Keep Cargo's automatic remote
  deletion behind its setting.
- A delete the user starts has no confirmation dialog. `CargoUndoQueue` hides
  the item at once, shows an Undo toast, and runs the action after 6 seconds.
  A new delete action goes through the queue, and its list filters on
  `hides(_:)`. Revoke Link and Clear Activity keep their dialogs.
- Connection and transient messages go through the shared toast model
  (`CargoToast` and `CargoConnectionToastRule` in CargoRemoteKit). Each app
  has one host. Do not add banners or one-off toasts. The undo queue feeds the
  same stack.
- The Put.io token and the OpenSubtitles password live in the Keychain.
  Never write them to the JSON state file or to logs.
- Settings still uses the deprecated AppKit `SettingsWindowController` and
  `AboutPage`. They do not show the changelog.

## Diagnostics

`CargoStreamMetrics` tracks one stream per playback session (title, screen,
mode, source quality, rate over 5 s). The router registers the session at
creation, because media requests carry only the session ID. The screen name
comes from `X-Cargo-Client-ID` on that create call, else the remote address.
A stream ends 15 s after its last byte. `CargoProcessCPUSampler` reports
Cargo's CPU (own process plus child processes) as a share of the whole Mac.
`cargoctl streams` and the `cargo_streams` MCP tool read
`/v1/diagnostics/streams`. Theater streams (`TheaterHTTPServer`) are not
tracked.

Every player failure on Apple TV and iPhone goes to the resident log. The
player posts a `CargoPlaybackErrorReport` (message, error domain and code,
underlying errors, the AVPlayer error log) to `/v1/playback/errors`. The
resident logs it with the file and stream mode of the session. A changed
`errorMessage` in a player state is logged too, and so is the reason of every
refused request. Read them with `cargoctl logs`.

H.264 copied into MPEG-TS always uses `-bsf:v h264_mp4toannexb`. Without it,
an MP4 sample that opens with a 1-byte NAL looks like Annex B, ffmpeg writes
raw length prefixes, and AVPlayer fails with CoreMediaErrorDomain -12971.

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
  Not Interested titles, and `showWatched` brings watched ones back. Search,
  Library, Watchlist and History show everything. The resident applies it in
  `/v1/discover/query`, trending, recent and genre or company lists, and fills
  the page again after it filters.
- `CargoTitleMenu` is the one title menu: names, order and groups for every
  platform. `CargoTitleMenu.sections(for:supported:)` returns the sections:
  primary (Play, Resume, Get), Open, Watch Status (a submenu with Watchlist,
  Watched, Not Interested and Log Another Watch for a watched movie) and more
  (Share in Theater, Follow, Keep Forever, Trash). Every platform renders
  the sections with a separator between them and lists only the actions it can
  run (`supported`). Mac builds it with `coordinator.titleMenu(for:supplied:)`
  (`RowAction.children` is the submenu), iPhone with `CargoTitleMenuView`,
  Apple TV with `CargoTVOSMenuSections` in `CargoTVOSTitleActions`,
  `CargoTVOSHitActions` and the title page More menu. Apple TV has no Follow,
  because its client model has no subscription command. A page supplies only
  the actions it alone can run. Never name a title action in a page.
- A downloaded YouTube video has no `CargoTitleState` (no TMDB or IMDb ID). Its menu is
  `CargoTitleMenu.videoSections` with `CargoVideoMenuState`: Play or Resume, Keep Forever
  and Trash. A YouTube search result is `CargoYouTubeResultRow` (CargoRemoteKit): the apps
  only render it. Get state is `snapshot.youtubeGetState(videoID:)`. The YouTube scope, Get
  and Play now show only while `snapshot.isYouTubeReady` (the key and every tool). A YouTube
  search runs on submit, never while the person types, because each search costs API quota.
  A result, a downloaded video and a channel upload open the video page
  (`CargoYouTubeVideoDetail`), and its channel link opens the channel page
  (`CargoYouTubeChannelPage`). These pages use `videos.list`, `channels.list` and
  `playlistItems.list` only, never `search.list`, and the resident caches them 24 hours.
- A title page shows the primary item and one More menu from `CargoTitleMenu.pageActions`
  on every platform. The More menu lists the page extras (Start Over, Find Releases, Watch
  Trailer) first. Never add a flat button for a title action to a page.
- `CargoTitleMark` (poster icons) reads `CargoTitleState` on every platform.
- Discover lists on the clients also filter the loaded rows through
  `CargoTitleVisibility`, so a title that changes state leaves at once.

A title is on the Watchlist, watched, or neither, and watched wins. Not
Interested excludes both: marking it removes the Watchlist entry and clears
Watched, and marking Watched or adding to the Watchlist clears it. The resident
enforces this in `CargoCoordinator+PersonalCatalog.swift` and
`setIMDbLiteBookmark`. The imported IMDb list is read only. There is no user
rating.

The library trash queue also hides a title from the Watchlist. A title whose
library item waits in `pendingLibraryTrash` (any status) sets
`CargoTitleState.isTrashPending`, and `CargoTitleVisibility` in the `.watchlist`
context hides it on Mac, iPhone and Apple TV. Cancel Trash Request shows it
again. When the trash completes, the resident stores `trashedAt` on the
personal catalog entry, removes the Cargo save, and the Watchlist keeps the
title hidden until the person saves it again or IMDb adds it after that date.
A new save clears `trashedAt`. Not Interested and Watched do not change. A
Watchlist list on any platform filters through `isVisibleOnWatchlist`, never
its own check. Apple TV has no Watchlist list, only the menu. Cargo has no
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

## Shelves

A shelf is a folder under the library root with a stable ID, a media type and
optional TMDB genre IDs (`CargoShelf`, in CargoRemoteKit; stored in
`settings.shelves`). Movies and TV Shows are not shelves: a nil `shelfID` means
built-in. Routing happens only when Cargo organizes a new file
(`shelfForNewFile` in `CargoCoordinator+Shelves.swift`). A title already in the
library keeps its shelf. Cargo never moves existing files on its own. Move to
Shelf (`moveLocalLibraryItem`) never overwrites and refuses a title that a
Theater link uses. The shelf commands are cases of `CargoRemoteCommand` in
CargoRemoteKit.

The Mac shows the built-ins as shelf rows: the Settings shelf list and the Library
shelf pop-up list Movies and TV Shows first. They are not in `settings.shelves`.
Their folders are `moviesDirectoryName` and `tvShowsDirectoryName`, and
`shelfID == nil` on the wire still means built-in. The Library has no All tab.
It lists Movies, TV Shows, each shelf, and Unmatched while some title has no
TMDB match.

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
clears it. The iPhone shelf bar and the Apple TV tabs use `displaySymbol`.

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
- It writes to `~/Library/Caches/app.cargo.Cargo/LocalVideoArt`: the JPEGs and
  `index.json` (relative path, size, date, length, thumbnail name). Nothing
  goes on the media drive.
- The thumbnail name is an HMAC-SHA1 of path, size and date, with a 32-byte
  key file (mode 0600) in the same folder. The name is the capability: the
  route `GET /v1/library/thumbnails/<name>.jpg` needs no token
  (`isLocalVideoArtRequest`). It serves only names of 40 hex characters that
  are in the index. Every other route still needs the token. The remote API
  port is never on Funnel.
- The wire item gets a relative `thumbnailURL` and `durationSeconds`. Clients
  resolve the relative URL with `CargoResidentAddress.resolve`, which each
  client model sets on connect.

`CargoVideoFolders.group` groups a video shelf by folder (the item's
`channel`: the YouTube channel folder or the local folder). Each folder is one
group, in Finder order (`localizedStandardCompare`). A shelf with one folder or none
shows one group with no header. The Mac (local mode), iPhone and Apple TV
Library use it. The Apple TV Home YouTube row shows only items with a
`videoID`.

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
- CI runs `node Vendor/factory/features.mjs --check`.
  `node Vendor/factory/features.mjs --gaps` lists the open gaps.
- The factory copy sits in `Vendor/factory/`, next to `Vendor/itsytv-core`. The
  sync tool writes `vendor/factory`, which is the same folder on a
  case-insensitive disk. Never edit the copy. Run `node
  ~/Dev/factory/tools/sync.mjs <this repo>` to update it. Cargo has not
  adopted the changelog standard yet. The sync also copies its tool.

## Factory

Cargo is the `cargo` target of the factory (`michellzappa/factory`). The
procedure is `RUN.md` there, the rules are `standards/factory.md`, and the
Cargo playbook is `targets/cargo.md`. `docs/MILESTONES.md` ranks the
milestones. The first milestone with open issues is the active one.

## Writing

Docs, comments and commit messages use Simplified Technical English: active
voice, short sentences, one word for one thing. No em dashes in UI copy.
