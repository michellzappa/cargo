# 0004. Generalization and the cargo.ext.v1 extension boundary

Status: deferred 2026-12-07 (long-term plan; personal Cargo stays the priority).
Issues: #241 (RFC), #395 (step 1), #396 (step 2), #397 (step 3),
#398 (step 4), #399 (step 5), #400 (step 6). Discover and video sources:
#449, #450, #451, #453. Relates to ADR 0002 (sources and YouTube) and ADR 0003
(YouTube Discover).

## Problem

Cargo today ships built-in Put.io, Chill, release search, and torrent
subscription workflows alongside its local media library, adaptive streamer,
Theater browser screening host, and multi-screen remote. That coupling blocks
sharing or publishing Cargo as a clean general-purpose app.

On 2026-12-07, mz decided to keep near-term engineering focused on improving
personal Cargo and to defer splitting Cargo into a public core and a private
companion daemon. This ADR records the target architecture and the six-step
migration path in milestone `Later` (#395 through #400) so future work can
execute it cleanly.

## Product boundary

Generalized Cargo is a local-first media library, streamer, Theater screening
host, and multi-screen remote for Mac, iPhone, and Apple TV. Put.io, Chill,
and torrent acquisition do not belong in the public app. They move behind a
resident-only extension protocol so the shared apps stay general and App Store
compatible.

| Tier | What lives here | Scope and notes |
| --- | --- | --- |
| Core (always built in) | Local folder index (`Sources/Cargo/Services/LibraryIndex.swift`), `_Inbox` organizer (`Sources/Cargo/Services/LibraryOrganizer.swift`), direct and VOD HLS streaming (`Sources/Cargo/Services/CargoPlaybackService.swift`, `Sources/Cargo/Services/CargoVODHLS.swift`), resident HTTP API, Bonjour screen pairing, couch remote, Apple TV Top Shelf, personal catalog (Watchlist, Watched, Viewing History), `cargoctl`, `cargo-mcp`. | Forms the standalone local media server, player, and remote across Mac, iPhone, and Apple TV. |
| Optional built-ins (Settings toggles) | TMDB and OMDb metadata, OpenSubtitles (`EasySubsKit`), IMDb watchlist and web list import (`Sources/Cargo/Services/CargoListImport.swift`), Apple TV Companion wake (`Vendor/itsytv-core/`, Mac direct-download builds), and Theater screening links. | Off or optional by default. Requires no external extension daemon. |
| External extensions (Mac resident only) | Discover feeds (`catalogs`), title actions and option pickers (`titleActions`), background ingest and sync queues feeding `_Inbox` (`jobs`), and outbound lifecycle events (`hooks`). | Runs only on the Mac resident. Clients (Mac remote, iPhone, Apple TV) consume only generic capabilities. |

### Zero-extension rule

When the user registers no extensions on the resident, Cargo hides all
extension UI. Cargo shows no `Activity` view, no external Discover catalogs,
and no extension action buttons on titles outside the Library.

### YouTube (`yt-dlp`) boundary

ADR 0002 (`docs/adr/0002-sources-and-youtube.md`) notes that YouTube terms of
service forbid downloads outside official apps. On current `main`, built-in
YouTube search, downloads, feeds, and Play now sit behind an internal source
seam (`Sources/Cargo/Services/CargoSources.swift`) and gate on
`snapshot.isYouTubeReady` (the user supplies their own Data API key plus
`yt-dlp`, `ffmpeg`, and `deno` via Homebrew). Before completing Step 6 (#400),
mz decides whether opt-in bring-your-own-tools YouTube stays in public Cargo
or moves into an external extension alongside Put.io and Chill. If YouTube
moves out of core in Step 6 (#400), it targets the additive `videoSources`
capability specified below (#450), leaving only the generic Video Discover
ranker, HLS streamer, and Video Shelf in core.

## Theater metadata precedence

Theater stays in generalized Cargo as a local-first screening link host for
Library items and arbitrary personal videos or folders, bounded by
`Sources/Cargo/Services/TheaterPathPolicy.swift`. Theater uses existing
metadata in this order:

1. User-entered overrides. Title, subtitle, and notes edited when creating or updating the share.
2. Existing Library metadata. When sharing an item from an enriched Library, copy its existing poster URL, year, overview, and rating.
3. File and sidecar metadata. Read container tags (title, comment or description, creation date, and embedded cover art via `AVAsset` or `ffprobe`) and local sidecar artwork (`poster.jpg`, `cover.jpg`, or `<stem>.jpg` beside the video).
4. Extracted video frame. When no poster or sidecar image exists, extract a frame (via `ffmpeg` or `AVAssetImageGenerator`, in `Sources/Cargo/Services/CargoLocalVideoArt.swift`, at the frame time that local video art already uses: a quarter in, at most 90 seconds, so Theater and the Library share one thumbnail per file) and serve fallback artwork through a bot-exempt `/watch/<token>/artwork` route for `Sources/Cargo/Services/TheaterOGImage.swift` and `Sources/Cargo/Services/TheaterWebPlayer.swift`.
5. No automatic TMDB guessing for non-library files. Remove blind background TMDB lookup for arbitrary files in `Sources/Cargo/Services/CargoCoordinator+Theater.swift`. Offer an explicit "Match on TMDB" action instead so personal clips and client renders never get misidentified.

## Transport, lifecycle, security, and _Inbox handoff

### Transport

Extensions run as independent local HTTP and JSON services beside the Mac
resident. Developers can write an extension in any language (Swift, Python, Go,
or Node).

- Rationale over Swift `.bundle` or dylib loading: Swift has no stable ABI across app targets, Hardened Runtime and notarization reject unsigned bundles, and OS process isolation stops an extension crash from bringing down the resident.
- Client isolation: iPhone, Apple TV, and remote Mac clients never load external code and never contact extension URLs directly. Clients talk only to the resident's generic `/v1/*` routes.

### Lifecycle

- v1 (user-managed service): The user registers an extension in Settings > Extensions or via `cargoctl extensions add` with a `baseURL` (`http://127.0.0.1:<port>` by default) and an optional bearer token. Non-loopback URLs require explicit user confirmation. Tokens live in the macOS Keychain via `Sources/Cargo/Services/KeychainStore.swift`, never in `state.json`, snapshots, or logs.
- v2 (deferred, resident-managed executables): The resident launches signed or trusted executables from `~/Library/Application Support/Cargo/Extensions/` on an ephemeral loopback port and passes `CARGO_EXT_PORT` and `CARGO_EXT_TOKEN` in the environment.

### Isolation and bounds

- The resident never sends local SSD paths, security-scoped bookmarks, resident API tokens, or another extension's credentials to an extension.
- Connected clients never receive extension URLs or bearer tokens. They receive only sanitized `extensionID`, `name`, online state, and declared capabilities.
- Request timeouts: 5 s for `manifest`, `catalogs`, `jobs`, and `hooks`; 15 s for `titleActions`.
- HTTP redirects are blocked on extension requests.
- Maximum response body size: 2 MB per request.
- The resident trims and length-caps display strings (`title`, `subtitle`, `label`, `badges`) before storing or forwarding them to clients.

### _Inbox handoff contract

`_Inbox` is the single handoff boundary between external ingest jobs and Cargo
core:

1. An extension writes incoming video files into `_Inbox` using a temporary `.part` suffix (ignored by Cargo), then atomically renames the finished file to its final video filename.
2. Any matching subtitle files placed beside the video (`<same-stem>.<lang>.srt`, `<same-stem>.<lang>.vtt`, `<same-stem>.srt`, or `<same-stem>.vtt`) move and rename alongside the video during `organizeInboxFile` in `Sources/Cargo/Services/CargoCoordinator+Inbox.swift`. This general rule replaces Put.io-specific subtitle parking.
3. After writing a finished file, the extension may call `POST /v1/inbox/scan` (or run `cargoctl inbox scan`) to trigger immediate inspection and organization.

## Protocol contract (cargo.ext.v1)

### Common headers, error envelope, and TitleRef

Every request from the resident includes:

- `Authorization: Bearer <token>` (when a token is configured for that extension)
- `X-Cargo-Protocol: 1`
- `Content-Type: application/json` (for `POST` requests)

Errors from an extension use one JSON envelope:

```json
{
  "error": {
    "code": "unavailable",
    "message": "Upstream service did not respond.",
    "retryable": true
  }
}
```

Title references share one structure across `titleActions`, `jobs`, and `hooks`:

```json
{
  "mediaType": "movie",
  "tmdbID": 329865,
  "imdbID": "tt2543164",
  "title": "Arrival",
  "year": 2016,
  "season": null,
  "episode": null
}
```

`mediaType` is `"movie"` or `"tv"`. `season` and `episode` are optional positive
integers.

### GET /manifest (required)

The resident fetches `/manifest` when adding an extension, at startup, and on
manual refresh.

```json
{
  "protocolVersion": 1,
  "id": "org.example.archive",
  "name": "Internet Archive",
  "version": "1.0.0",
  "description": "Browse public-domain films and import them into Inbox.",
  "capabilities": {
    "catalogs": [
      {
        "id": "classic-scifi",
        "name": "Classic Sci-Fi",
        "kinds": ["movie"]
      }
    ],
    "titleActions": [
      {
        "id": "import",
        "label": "Sources",
        "symbol": "square.and.arrow.down",
        "kinds": ["movie", "tv"],
        "mode": "picker",
        "supportsSeasonScope": true,
        "supportsEpisodeScope": false
      }
    ],
    "jobs": {
      "enabled": true,
      "pollIntervalSeconds": 10
    },
    "hooks": [
      "library.imported",
      "playback.started",
      "playback.paused",
      "playback.stopped",
      "playback.completed",
      "watchlist.added",
      "watchlist.removed"
    ]
  }
}
```

`mode` is `"picker"` (two-step: fetch `/options`, let user choose, then call
`/run`) or `"immediate"` (one-tap action that calls `/run` directly). An
extension may omit any capability it does not implement.

### POST /catalogs/{catalogId}

Provides paginated Discover feeds. Replaces hardcoded values in
`CargoDiscoverChart` (`Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoDiscoverQuery.swift`)
with `.extensionCatalog(extensionID: String, catalogID: String, name: String)`.

Request:

```json
{
  "kind": "movie",
  "page": 1,
  "limit": 40
}
```

Response:

```json
{
  "items": [
    {
      "mediaType": "movie",
      "tmdbID": 329865,
      "imdbID": "tt2543164",
      "title": "Arrival",
      "year": 2016,
      "subtitle": "Public domain restoration"
    }
  ],
  "hasMore": true,
  "cacheSeconds": 3600
}
```

The resident enriches returned entries through its TMDB metadata cache and
applies standard Discover filters (genre, year, minimum rating, hide in
Library, hide on Watchlist).

### POST /actions/{actionId}/options

Called only when a declared action uses `mode: "picker"`. The extension owns
source-specific ranking, filtering, and formatting. Cargo renders one uniform
list across Mac, iPhone, and Apple TV.

Request:

```json
{
  "title": {
    "mediaType": "movie",
    "tmdbID": 329865,
    "imdbID": "tt2543164",
    "title": "Arrival",
    "year": 2016,
    "season": null,
    "episode": null
  }
}
```

Response:

```json
{
  "options": [
    {
      "id": "opt_1",
      "title": "Arrival (2016) - Master Copy",
      "subtitle": "2160p - MKV - 8.4 GB",
      "badges": ["2160p", "HDR"],
      "recommended": true
    }
  ],
  "emptyMessage": "No sources found."
}
```

### POST /actions/{actionId}/run

Runs a chosen option (`picker`) or immediate action (`immediate`). Extensions
treat `requestID` as an idempotency key so retries never create duplicate work.

Request:

```json
{
  "requestID": "8D4D8C1E-9B7A-4F65-9C64-4A86F5B12C33",
  "title": {
    "mediaType": "movie",
    "tmdbID": 329865,
    "imdbID": "tt2543164",
    "title": "Arrival",
    "year": 2016,
    "season": null,
    "episode": null
  },
  "optionID": "opt_1"
}
```

Response:

```json
{
  "outcome": "accepted",
  "message": "Queued for import.",
  "jobID": "job_42",
  "openURL": null
}
```

- `outcome`: `"accepted" | "completed" | "alreadyAvailable" | "unavailable" | "failed"`.
- `openURL` is optional (`https://` or approved custom scheme) for actions that open an external page or app on the client.

### GET /jobs and POST /jobs/{jobId}/action

Polled by the resident when an extension enables `jobs` (bounded by
`pollIntervalSeconds`, minimum 5 s).

`GET /jobs` response:

```json
{
  "jobs": [
    {
      "id": "job_42",
      "title": "Arrival (2016)",
      "subtitle": "Importing to Inbox - 4.2 / 8.4 GB",
      "state": "running",
      "progress": 0.5,
      "stageLabel": "Importing 50%",
      "titleRef": {
        "mediaType": "movie",
        "tmdbID": 329865,
        "imdbID": "tt2543164",
        "title": "Arrival",
        "year": 2016,
        "season": null,
        "episode": null
      },
      "actions": ["cancel"],
      "updatedAt": "2026-12-03T13:30:00Z",
      "errorMessage": null
    }
  ]
}
```

- `state`: `"queued" | "running" | "waiting" | "attention" | "completed" | "failed"`.
- `actions`: subset of `["retry", "cancel", "remove"]`.

`POST /jobs/{jobId}/action` request and response:

```json
{ "action": "cancel" }
```

```json
{ "ok": true }
```

### Generalized CargoTitleStage

Replacing release-name matching in
`Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoTitleStage.swift`, Cargo
resolves a title's live stage in strict priority order:

1. In `library`: `.ready(libraryItemID)` (primary button is Play or Resume).
2. In local `_Inbox`: `.inInbox` (shows Needs review or Organizing).
3. Matching `externalJob` (matched by `titleRef.tmdbID`, `titleRef.imdbID`, or `(mediaType, title, year)`): `.externalJob(label: job.stageLabel, progress: job.progress, state: job.state)`.
4. Otherwise: `.none` (shows Watchlist, Watched, and matching `titleActions`).

### POST /hooks

Sent by the resident for events declared in `manifest.capabilities.hooks`.
Delivery is fire-and-forget with a 5 s timeout and up to 3 short retries on
transient network or 5xx errors.

```json
{
  "eventID": "2F41B3E0-0E8D-43F4-A7D5-0C14A82C2E11",
  "event": "playback.completed",
  "occurredAt": "2026-12-03T13:30:00Z",
  "title": {
    "mediaType": "movie",
    "tmdbID": 329865,
    "imdbID": "tt2543164",
    "title": "Arrival",
    "year": 2016,
    "season": null,
    "episode": null
  },
  "episode": null,
  "libraryItemID": "movie:Arrival-2016"
}
```

Supported events: `library.imported`, `playback.started`, `playback.paused`,
`playback.stopped`, `playback.completed`, `watchlist.added`, `watchlist.removed`.

## Resident API, snapshot, navigation, CLI, and MCP

`CargoRemoteKit` (`Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoRemoteKit.swift`)
is the sole home of remote wire types (#149), mapped by the resident via
`Sources/Cargo/Core/CargoRemoteWireMapping.swift` and verified with JSON
fixtures in `Packages/CargoRemoteKit/Tests/CargoRemoteKitTests/CargoRemoteWireFormatTests.swift`.

### CargoRemoteSnapshot

- Add: `extensions` (`[CargoRemoteExtensionSummary]` with `id`, `name`, online status, `catalogs`, `titleActions`), `externalJobs` (`[CargoRemoteExternalJob]` tagged with `extensionID` and `extensionName`), and `inboxItems` (`[CargoRemoteInboxItem]`).
- Remove in Step 6 (#400): `putIO`, `chill`, `disk`, `remoteFolderID`, `remoteFolderName`, `canGoBackRemoteFolder`, `transfers`, `files`, `mediaFiles`, `syncJobs`, `chillSearch`, `subscriptions`, `subscriptionSchedule`, `episodeLedger`, `qualityProfile`.

### Resident routes (`Sources/Cargo/Services/CargoRemoteAPI.swift`)

- Add: `GET /v1/extensions`, `POST /v1/extensions/{extID}/actions/{actionID}/options`, `POST /v1/extensions/{extID}/actions/{actionID}/run`, `POST /v1/extensions/{extID}/jobs/{jobID}/action`, `POST /v1/inbox/scan`.
- Remove in Step 6 (#400): `/v1/transfers`, `/v1/files`, `/v1/subscriptions`, `/v1/ledger`, `/v1/discover/search`.

### Navigation (`Sources/CargoShared/CargoNavigationDestination.swift`)

- Catalog: `Discover`, `Watchlist`, `Library`.
- Secondary: `Activity` (shown only when a registered extension declares `jobs` or `externalJobs` is non-empty), `Inbox`, optional `Theater`, `History`.
- Remove in Step 6 (#400): `Transfers`, `Put.io Files`, `Subscriptions`.

### CLI and MCP (`Sources/Cargo/Core/CargoCLI.swift`, `Sources/Cargo/Core/CargoMCP.swift`)

Add commands to `cargoctl` first, then expose matching tools in `cargo-mcp`
(`cargo_extensions`, `cargo_jobs`, and extend `cargo_inbox` with `scan`; `cargoctl inbox`
and `cargo_inbox` already shipped in #294 and #348):

```sh
cargoctl extensions [list]
cargoctl extensions add http://127.0.0.1:41200 [--token] [--allow-remote]
cargoctl extensions remove <id>
cargoctl extensions refresh [id]
cargoctl extensions jobs
cargoctl extensions job <extID>:<jobID> cancel|retry|remove
cargoctl inbox scan
```

What step 2 (#396) shipped differs from the plan above in these points:

- `cargoctl jobs` already lists the Put.io download jobs, so the extension jobs are
  `cargoctl extensions jobs` and `cargoctl extensions job`.
- `--token` takes no value. It reads the token from a hidden prompt or stdin, so the
  token never shows in `ps` or the shell history.
- Add, remove and refresh go through the local-only route `/v1/local/extensions`
  (CLI token, loopback), like settings and devices. Paired clients only list, read
  catalogs, run title actions and send job actions.
- `cargo_extensions` (MCP) lists, refreshes and adds an extension on this Mac without a
  token. It cannot set a token, add a remote host or remove an extension.
- The resident sends `library.imported`, `watchlist.added`, `watchlist.removed`,
  `playback.completed` and, since #428, `playback.started`, `playback.paused` and
  `playback.stopped`. `started` goes once when the resident opens a playback session for a
  Library movie or episode (the "stream opened" point), not per range request. A new
  session on the same screen sends `stopped` for the old one first. `paused` and `stopped`
  come from the screen's player state and wait 3 s, and a player that plays again in that
  time sends nothing, so a seek sends no pause. A resume sends nothing. `stopped` also
  goes when the screen withdraws its state or disconnects, or after 60 s when a session
  never gets a state. All carry `title`, `episode` and `libraryItemID` like `completed`.
  A YouTube video and a Library video send none. The Mac plays Library files in its own
  player, so Mac playback sends none.
- The snapshot carries `extensions`, `externalJobs` and `inboxItems` as optional fields,
  so an older resident decodes unchanged.

What step 3 (#397) shipped:

- The reference extension is Watch Folder, `Extensions/watch-folder/cargo_ext_watch_folder.py`
  (Python, standard library only), not an Internet Archive client: it needs no network and no
  account, so anyone can run it. It declares the catalog `folder`, the picker action `import`,
  jobs (poll 5 s) and every hook. The import writes subtitles and then `<name>.part` into
  `_Inbox`, renames the film when it is complete and runs `cargoctl inbox scan`.
- `Extensions/watch-folder/selftest.py` is the contract test: every endpoint, the token and
  protocol headers, the error envelope, the request ID as an idempotency key, cancel, retry
  and remove, and the `_Inbox` handoff. `scripts/verify --only checks` runs it.
  `WatchFolderExtensionWire.json` holds its real answers, and a CargoRemoteKit test decodes
  them with the client decoder. An extension sends dates without fractional seconds
  (`2026-12-03T13:30:00Z`), because the `.iso8601` decoder refuses them.
- `cargoctl extensions catalog`, `extensions options` and `extensions run` (and the same
  actions of `cargo_extensions`) reach the catalog and title action routes, so
  `Extensions/watch-folder/e2e.sh` drives every endpoint against the live resident with
  `cargoctl` only.

## Extensible Discover and video sources (additive to cargo.ext.v1)

### Design goal

Cargo keeps broadcaster portals (PBS, ARTE, NHK, MediathekViewWeb,
Internet Archive, Vimeo), external lists and charts (Letterboxd, Trakt TV,
festivals, RSS feeds), and specialty TMDB feeds out of hardcoded Swift
lists. Extensions stay backwards-compatible: `protocolVersion` remains `1`,
and older extensions omit the new optional fields.

### Rich `catalogs` for lists and documentary anthologies (#450)

`CargoExtensionCatalog` adds two optional manifest fields:

- `group`: Display section in Discover, such as `"Charts"`, `"Lists"`,
  `"Documentaries"`, or `"Festivals"`.
- `presentation`: `"poster"` (default) or `"episode"`.

`CargoExtensionCatalogItem` adds optional episode fields so an extension can
surface individual anthology documentary episodes (such as PBS NOVA,
Frontline, Horizon, or Nature) alongside Movie and TV lists (Letterboxd,
IMDb lists, Trakt TV charts, IDFA and Sundance selections, and RSS list feeds
from #114 and #16):

- `season` (integer), `episode` (integer), `episodeTitle` (string),
  `stillURL` (string), `runtimeMinutes` (integer), and `airDate` (`YYYY-MM-DD`).

```json
{
  "mediaType": "tv",
  "tmdbID": 3562,
  "imdbID": "tt0206501",
  "title": "NOVA",
  "year": 1974,
  "season": 46,
  "episode": 2,
  "episodeTitle": "Einstein's Quantum Riddle",
  "stillURL": "https://image.tmdb.org/t/p/w780/example-still.jpg",
  "runtimeMinutes": 54,
  "airDate": "2019-01-09",
  "subtitle": "PBS NOVA"
}
```

### Pluggable `videoSources` capability (#450)

Extensions may declare `capabilities.videoSources` in `GET /manifest`:

```json
{
  "videoSources": [
    {
      "id": "arte",
      "name": "ARTE.tv Documentaries",
      "supportsSearch": true,
      "supportsChannels": true,
      "supportsStream": true,
      "supportsDownload": true,
      "supportsLive": false,
      "defaultMinDurationSeconds": 1200,
      "allowBackCatalog": true
    }
  ]
}
```

Endpoints for each declared `{sourceId}`:

- `POST /video/{sourceId}/feed` (required): Returns paginated video
  candidates for Video Discover (`id`, `title`, `channelID`, `channelName`,
  `publishedAt`, `durationSeconds`, `thumbnailURL`, `description`, `viewCount`,
  `isLive`, `sourceKind`, `evergreen`, `captionsLanguages`, `externalURL`).

```json
{
  "items": [
    {
      "id": "arte-105579-003-A",
      "title": "Does Quantum Physics Change Our Reality?",
      "channelID": "science",
      "channelName": "ARTE.tv Documentary",
      "publishedAt": "2026-11-18T18:00:00Z",
      "durationSeconds": 1800,
      "thumbnailURL": "https://static-cdn.arte.tv/example-thumb.jpg",
      "description": "How quantum mechanics challenges our view of reality.",
      "viewCount": 42000,
      "isLive": false,
      "sourceKind": "feed",
      "evergreen": true,
      "captionsLanguages": ["en", "fr", "de"],
      "externalURL": "https://www.arte.tv/en/videos/"
    }
  ],
  "nextCursor": "page_2",
  "hasMore": true,
  "cacheSeconds": 3600
}
```

- `POST /video/{sourceId}/search` (optional when `supportsSearch` is true):
  Takes `query` and pagination cursor; returns the same item shape.
- `POST /video/{sourceId}/channel` (optional when `supportsChannels` is
  true): Takes `channelID` and cursor; returns channel details and uploads.
- `POST /video/{sourceId}/resolve` (optional when `supportsStream` is true):
  Resolves a playable media stream for Play now on the resident.

```json
{
  "videoURL": "https://cdn.arte.tv/example/master.m3u8",
  "audioURL": null,
  "headers": {
    "User-Agent": "Cargo/1.0",
    "Referer": "https://www.arte.tv/"
  },
  "format": "hls",
  "isLive": false,
  "durationSeconds": 3180,
  "captions": [
    {
      "language": "en",
      "url": "https://cdn.arte.tv/example/en.vtt"
    }
  ],
  "skipSegments": []
}
```

Resident integration and security rules:

- Cargo core owns the generic Video Discover ranker (`CargoDiscoverRanker`),
  user signals (`Not Interested`, `Fewer from This Channel`, `More Like This`),
  HLS Play now relay and segmenter (`CargoPlaybackService` and `CargoHLSPlan`),
  and the Video Shelf.
- Items marked `evergreen: true`, or items from a source or seed with
  `allowBackCatalog: true`, bypass the 60-day `maxAgeDays` age limit.
  Sources and seeds may set `minDurationSeconds` (such as `1200` seconds)
  to drop trailers and short clips. A **Live Now** row surfaces `isLive`
  streams from enabled video sources.
- Clients never receive resolved `videoURL`, `audioURL`, caption URLs, or
  upstream headers. The resident accepts only public `https://` URLs for
  resolved streams and captions, blocks private, loopback, link-local,
  credential-bearing URLs and HTTP redirects, allowlists headers (`User-Agent`
  and `Referer` only), enforces request timeouts, and relays playback
  through `CargoPlaybackService`.
- Downloads run either through standard `jobs` (writing `.mp4`, caption
  sidecars, and `.cargo-video.json` into the video shelf or `_Inbox`) or by
  letting the resident fetch a resolved `videoURL` when `supportsDownload`
  is true without `jobs`.

### Data-driven TMDB Discover in core (#449)

Core TMDB Discover drops hardcoded lists in favor of live TMDB metadata and
resident-saved views:

- Replace the hardcoded `streamerAliases` allowlist in
  `Sources/Cargo/Services/CargoDiscoverPlan.swift` with the full regional
  TMDB `watch/providers` catalog, pinning `My Services` first and exposing
  combined **On My Services** and **Free to Watch** filters.
- Bring TMDB TV Networks to Mac and iPhone Discover alongside Apple TV and
  `cargoctl`, and let users search or add any TMDB network ID beyond the
  defaults in `Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoTVNetworks.swift`.
- Expose TMDB `with_keywords`, `with_origin_country`, `with_original_language`,
  `with_runtime.lte` / `with_runtime.gte`, and Movie Collections in
  `CargoDiscoverQuery` and `CargoDiscoverPlan`.
- Add resident-stored **Saved Discover Views** (pinnable filtered queries
  such as science documentaries or short features) so custom rows need no
  hardcoded Swift code.
- Build private on-resident Movie and TV recommendations (**Because you
  watched**, **From directors and actors you watch**, **From studios you
  like**) using local watch history and the TMDB `recommendations` payload
  already read in `Sources/Cargo/Services/TMDBClient.swift`.

### Declarative destination navigation (`destinations`, #453)

Every destination (broadcaster, documentary channel, archive, curator,
streaming service, TV network, anthology, or Saved Discover View) gets a
tailored, browsable native home instead of one flat grid. Cargo core keeps
full control of native UI rendering.

#### Manifest `capabilities.destinations`

Extensions may declare `capabilities.destinations` in `GET /manifest`:

```json
{
  "destinations": [
    {
      "id": "arte",
      "name": "ARTE.tv",
      "tagline": "European science, history, and cinema",
      "symbol": "tv.and.mediabox",
      "logoURL": "https://static-cdn.arte.tv/example-logo.png",
      "kind": "broadcaster",
      "supportsSearch": true,
      "supportsSurprise": true,
      "facets": [
        {
          "id": "topic",
          "label": "Topic",
          "options": [
            { "id": "science", "label": "Science" },
            { "id": "history", "label": "History" },
            { "id": "cinema", "label": "Cinema" },
            { "id": "society", "label": "Society" }
          ]
        },
        {
          "id": "duration",
          "label": "Duration",
          "options": [
            { "id": "under-30", "label": "Under 30 min" },
            { "id": "30-60", "label": "30 to 60 min" },
            { "id": "feature", "label": "60+ min" }
          ]
        }
      ],
      "sorts": [
        { "id": "featured", "label": "Featured" },
        { "id": "newest", "label": "Newest" },
        { "id": "shortest", "label": "Shortest" },
        { "id": "longest", "label": "Longest" },
        { "id": "random", "label": "Random" }
      ]
    }
  ]
}
```

`kind` is `"broadcaster"`, `"channel"`, `"curator"`, `"network"`,
`"collection"`, or `"archive"`.

#### `POST /destinations/{destId}`

The resident requests a destination home or a nested collection view:

```json
{
  "collectionID": null,
  "facets": {
    "topic": "science",
    "duration": "feature"
  },
  "sort": "featured",
  "query": "",
  "cursor": null
}
```

The extension returns structured, typed sections that Cargo maps onto native
controls (`CargoDestinationPage`):

```json
{
  "title": "ARTE.tv",
  "subtitle": "European science, history, and cinema",
  "breadcrumbs": [
    { "collectionID": null, "title": "ARTE.tv" }
  ],
  "sections": [
    {
      "type": "hero",
      "id": "spotlight",
      "title": "42: The Answer to Almost Everything",
      "subtitle": "Does Quantum Physics Change Our Reality?",
      "backdropURL": "https://static-cdn.arte.tv/example-backdrop.jpg",
      "target": { "kind": "video", "sourceID": "arte", "id": "arte-105579-003-A" }
    },
    {
      "type": "tiles",
      "id": "topics",
      "title": "Explore by Topic",
      "tiles": [
        { "title": "Science", "subtitle": "Physics, space, and biology", "symbol": "atom", "collectionID": "topic-science" },
        { "title": "History", "subtitle": "Civilizations and archives", "symbol": "clock.arrow.circlepath", "collectionID": "topic-history" },
        { "title": "Cinema", "subtitle": "Essay films and classics", "symbol": "film", "collectionID": "topic-cinema" },
        { "title": "Society", "subtitle": "Geopolitics and investigations", "symbol": "globe.europe.africa", "collectionID": "topic-society" }
      ]
    },
    {
      "type": "shelf",
      "id": "science-features",
      "title": "Feature Documentaries",
      "layout": "landscape",
      "seeAllCollectionID": "science-features-all",
      "items": []
    },
    {
      "type": "channels",
      "id": "collections",
      "title": "Series and Strands",
      "channels": []
    },
    {
      "type": "grid",
      "id": "all-matching",
      "title": "All Documentaries",
      "items": [],
      "nextCursor": "page_2",
      "hasMore": true
    }
  ]
}
```

Native section types:

- `hero`: Spotlight backdrop, editorial deck, and primary action button.
- `tiles`: Visual portal cards that drill into a nested `collectionID` with
  back-navigation `breadcrumbs`.
- `shelf`: Horizontal row with `layout` (`"poster"`, `"landscape"`, `"ranked"`,
  `"live"`, or `"editorial"`) and an optional `seeAllCollectionID`.
- `channels`: Sub-channel strip that opens channel pages.
- `grid`: Paginated browse, search, and filter grid (`nextCursor`, `hasMore`).

#### Shared renderer and default synthesis

Built-in destinations (TMDB Streaming Services, TV Networks such as PBS and
BBC Four, documentary anthologies such as PBS NOVA and Frontline, Saved
Discover Views, and YouTube or Video) and external extensions render through
one shared native `CargoDestinationPage`. Anthologies use this layout to
offer theme portals, recent episodes, runtime buckets, and year browsing with
16:9 episode stills rather than only raw season pickers.

When an extension declares only `catalogs` or `videoSources` without
`capabilities.destinations`, the resident synthesizes a default
`CargoDestinationPage` (featured spotlight, shelves, and scoped filters) so
every source gains rich navigation with zero extra boilerplate. When
`supportsSurprise` is true, clients offer a Surprise or Pick One action that
selects an unwatched item matching active facets.

#### Tailored surface ergonomics

| Surface | Navigation ergonomics |
| --- | --- |
| Apple TV | Hero spotlight, focusable facet and topic pill rail, horizontal shelves with focus memory and See All, and pinnable Destinations in the sidebar (`Sources/CargoTVOS/CargoTVOSHomeView.swift`). |
| iPhone | Visual Destinations hub cards in Discover (artwork and tagline instead of a buried dropdown), compact spotlight card, horizontal facet chips, scoped search inside the open destination, and shelf or list toggle. |
| Mac | Destinations index and keyboard-first browsing (`Cmd-F` searches inside the open destination), facet pills, sort picker, and shelf, grid, or list switching. |
| `cargoctl` and `cargo-mcp` | `cargoctl discover destinations` and `cargoctl discover destination <id> [--collection ...] [--facet k=v] [--sort ...] [--query ...]`. |

#### Protocol bounds and safety

- Caps: `maxDestinations = 12`, `maxSections = 12`, `maxFacets = 4`,
  `maxFacetOptions = 24`, and `maxSectionItems = 40`.
- All text fields (`title`, `subtitle`, `tagline`, `label`) are trimmed and
  length-capped on the resident.
- Image URLs (`logoURL`, `backdropURL`, `stillURL`, `thumbnailURL`) accept
  public `https://` URLs only.
- Extensions never supply HTML, JavaScript, CSS, or SwiftUI payloads.

## Mapping existing features and reference extensions

| Current Cargo code | Target home |
| --- | --- |
| `Sources/Cargo/Services/ChillClient.swift` movie charts | Private companion extension (`catalogs`) |
| `ChillClient` release search, `Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoReleaseRanking.swift`, Put.io handoff | Private companion extension (`titleActions` with `mode: "picker"`) |
| `Sources/Cargo/Services/PutIOClient.swift` transfers and `Sources/Cargo/Services/CargoCoordinator+LocalSync.swift` | Private companion extension (`jobs`), writing `.part` then atomic rename plus sidecar subtitles into `_Inbox`, then calling `POST /v1/inbox/scan` |
| `Sources/Cargo/Services/CargoCoordinator+Subscriptions.swift` | Private companion extension background poller pushing active items into `jobs` |
| `Put.io Files` remote folder browser | Removed from Cargo core UI (optional local view or CLI inside the private daemon) |

### Clean public reference extensions

1. Trakt or Letterboxd extension (`catalogs` plus `playback.completed` hook): adds curated lists to Discover and scrobbles watched movies and episodes from Cargo playback.
2. Internet Archive or Rclone watch-folder extension (`titleActions` plus `jobs` into `_Inbox`): searches public-domain films or syncs a local folder into `_Inbox` and reports progress in `Activity`.
3. Public-broadcaster documentary extension (`destinations`, `videoSources`, and `catalogs`, #451): serves ARTE.tv, NHK World-Japan, MediathekViewWeb, Internet Archive, Vimeo Staff Picks, and optional US-routed PBS.org (NOVA, Frontline, Nature) through topic portals, duration facets, anthology episode browsing, the generic Video Discover mix, and the Play now HLS relay, with zero broadcaster code in Cargo core.

## Phased implementation plan

Work proceeds in six small, verifiable steps so the resident and clients stay
working at every step.

1. #395 (Step 1): `_Inbox` `.srt` and `.vtt` sidecar handoff (`CargoCoordinator+Inbox.swift`), `POST /v1/inbox/scan` (`CargoRemoteAPI.swift`, `CargoCLI.swift`, `CargoMCP.swift`), and the 5-step Theater metadata and artwork precedence (`CargoCoordinator+Theater.swift`, `TheaterMediaEngine.swift`, `TheaterOGImage.swift`, `TheaterRouter.swift`, `TheaterWebPlayer.swift`, reusing `CargoLocalVideoArt.swift` and `TheaterPathPolicy.swift`). Standalone prerequisite, safe to pull forward for personal use anytime.
2. #396 (Step 2): `CargoExtension.swift` DTOs in `CargoRemoteKit`, `CargoExtensionClient.swift` and `CargoExtensionRegistry.swift` with Keychain tokens in `KeychainStore.swift`, snapshot fields mapped via `CargoRemoteWireMapping.swift` plus wire JSON fixtures, `/v1/extensions/*` routes, `cargoctl extensions`, `cargoctl jobs`, `cargo_extensions`, `cargo_jobs`, and local stub HTTP contract tests. Additive only, no UI changes.
3. #397 (Step 3): Build one clean ~150-line Python reference extension and validate all `cargo.ext.v1` endpoints, hooks, and `_Inbox` handoff end-to-end against the resident and `cargoctl`.
4. #398 (Step 4): Wire Settings > Extensions (`Sources/Cargo/UI/SettingsPages.swift`), `.extensionCatalog` in Discover (`CargoDiscoverQuery.swift`, `CargoDiscoverPlan.swift`, `CargoDiscoverBrowser.swift`), `titleActions` into shared `CargoTitleMenu` (`Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoTitleActions.swift`) plus option pickers and generalized `CargoTitleStage` across Mac (`DiscoverDetailViewController.swift`), iPhone (`CargoRootView.swift`, `CargoPosterViews.swift`), and Apple TV (replace `CargoTVOSGetView.swift`), and conditional `Activity` (`CargoNavigationDestination.swift`).
5. #399 (Step 5): Extract `PutIOClient.swift`, `ChillClient.swift`, `CargoCoordinator+LocalSync.swift`, `CargoCoordinator+Subscriptions.swift`, and `CargoReleaseRanking.swift` into a private daemon speaking `cargo.ext.v1`, and run it live on `mz-mini` until Mac, iPhone, and Apple TV reach parity.
6. #400 (Step 6): Delete legacy Put.io, Chill, Subscriptions, `ReleaseSearchWindowController.swift`, `ChillSearcher` and `PutIODownloader` in `CargoSources.swift`, legacy routes and snapshot fields; scrub release-group tokens in `CargoRemoteMediaTitle.clean` (`CargoRemoteKit.swift`) and magnet or torrent strings in `CargoCoordinator.swift`; resolve the YouTube (`yt-dlp`) boundary from ADR 0002; export the clean public repository from fresh git history.

Step 4 as shipped: the words and rules sit in `CargoExtensionPresentation.swift` (CargoRemoteKit): job state labels and tones, the zero-extension rule (`showsActivity`, `extensionCatalogSources`, `CargoTitleExtensionAction.matching`) and `CargoTitleStage.externalJob`. The menu section `extensions` lists an action only for a title outside the Library and not in progress. The shared screens are `CargoExtensionActionView` and `CargoExtensionActivityList` (`Sources/CargoShared/CargoExtensionViews.swift`). `CargoTVOSGetView.swift` stays until Step 5, because Put.io Get still runs through it. iPhone and Apple TV do not add or remove an extension: that is a resident setting (Mac Settings and `cargoctl`).

Dec 3 prototype commits implementing Steps 1 and 2 (`60151fc`, `fe635e3`, `4388a9c`, `026ac25`) stay preserved on local branch `backup/cargo-main-before-ui-20261204` (`026ac25`) and must be reconciled against `#149`, `#294`, `#348`, `CargoLocalVideoArt.swift`, and `TheaterPathPolicy.swift` before porting.

## Non-goals

- Custom UI rendering, HTML views, or extension-supplied SwiftUI screens (extensions supply only declarative JSON sections and facets rendered natively by Cargo).
- A generic remote filesystem browser in Cargo core.
- In-process dynamic library or Swift `.bundle` loading.
- Exposing local SSD paths, security-scoped bookmarks, or resident credentials to extensions.

## Consequences

- Near-term development focuses on personal Cargo features and reliability rather than breaking apart existing integrations prematurely.
- Every extension and extensible Discover prerequisite (`#395` through `#400`, plus `#449`, `#450`, `#451`, and `#453`) stays tracked in milestone `Later` without `ready-for-agent` or `needs-triage` labels so automation skips it until mz chooses to open it.
- Step 1 (`#395`) brings immediate standalone value to local Theater shares and `_Inbox` subtitle imports whenever needed.
