# Cargo plan

## Product definition

Cargo is a quiet, local-first Put.io manager for a Mac that has a removable media SSD shared to Cargo on Apple TV.

The core promise is: **make it obvious what is happening in Put.io, and make bringing completed media home safe and repeatable.**

## Milestones

See [IMDb Lite and Cargo integration](IMDB_LITE_PLAN.md) for the iPhone watchlist and acquisition workflow, followed by metadata discovery and CLI work.

### 0. Native shell

- [x] Create a macOS Swift Package executable.
- [x] Add an AppKit status-item application.
- [x] Add a normal dashboard window opened from the menu bar with remote and local queues.
- [x] Add a durable local state model.
- [x] Add unit-test scaffolding.
- [x] Make Settings mirror the media workflow step by step.
- [x] Separate Transfers, Files, Inbox, History, and Settings into focused main-window views.
- [x] Use a native macOS sidebar navigation shell with live queue badges.
- [x] Add reproducible app version and build-number packaging.
- [x] Normalize page spacing, list containers, rows, forms, and controls through shared UI helpers.

### 1. Put.io read-only integration

- [x] Add browser-only OAuth sign-in using the registered Cargo app (`9732`).
- [x] Fetch account information and remote transfers.
- [x] Add browser OAuth sign-in with state validation.
- [x] Fetch remote files and navigate Put.io folders.
- [x] Limit Cargo tracking to video media files while retaining folders for navigation.
- [x] Map Put.io statuses into Cargo statuses.
- [x] Add refresh, retry, cancel, and clean-finished actions.
- [ ] Keep the app useful when Put.io is unavailable by showing cached state and a stale indicator.
- [x] Poll Put.io on a basic fixed interval and update the open dashboard.

### 2. Local sync pipeline

- [x] Let the user choose and authorize the SSD library root.
- [x] Persist a security-scoped bookmark for the selected volume.
- [x] Add the first local download job execution path.
- [x] Download selected remote files into a hidden staging directory.
- [x] Add progress, resume and retry (streamed `.part` files with `Range`); pause and cancellation are still open.
- [x] Verify the local byte size before remote cleanup/import.
- [x] Resume safely after app restart or network failure — interrupted jobs re-queue and continue from the partial. SSD removal mid-download still needs explicit handling.

### 3. Library organization

- [x] Store configurable staging, Movies, and TV Shows folder names.
- [x] Shelves: special-interest folders beside Movies and TV Shows (default: Documentaries, TMDB genre 99). New files route by TMDB genre. Existing files move only through the previewed Move to Shelf action.
- [ ] Treat the selected SSD folder as the existing library root; do not reorganize existing content automatically.
- [ ] Inspect the existing root and learn/confirm its current Movies and TV Shows folders.
- [x] Identify common movie and episode filename patterns, using the filename as the initial signal.
- [x] Show a proposed destination from the configured library layout before moving anything.
- [x] Recursively scan the physical `_Inbox` folder so nested, manually placed, or previously untracked files are visible.
- [x] Ignore non-video Inbox files and sidecars such as subtitles, artwork, metadata, and archives.
- [x] Remove ignored Inbox sidecars and empty nested folders after their final media is organized, while preserving `_Inbox` itself.
- [x] Apply conservative movie and TV episode rename rules during explicit Inbox organization.
- [ ] Confirm finer rename and reorganization rules with the existing library folder layout.
- [x] Move verified files from hidden `_Inbox` into the chosen existing destination after an explicit Organize action.
- [x] Leave ambiguous or unsupported files in `_Inbox` with an explanation instead of guessing.
- [x] Refuse to overwrite an existing destination; smarter duplicate detection (same title, better quality) is still open.
- [x] Delete a copied Put.io media file only after local verification, then remove only empty parent folders.
- [x] Show space on the Mac Library header (free space bar, forecast line, size per shelf in a menu, sort by size) and in iOS Settings. The snapshot carries `libraryDisk` with no path. `cargoctl disk` and the `cargo_disk` MCP tool read it.

### 4. Background operation

- [x] Add launch-at-login with the native macOS login-item service.
- [x] Add recursive background polling for newly discovered Put.io media in any folder.
- [ ] Watch the SSD mount/unmount state.
- [x] Send meaningful macOS notifications for workflow changes.
- [x] Measure free and total space of the library volume with each library scan (#105). Keep one used-bytes sample per day in the resident state, 180 days at most. Forecast "full in about N weeks" from the bytes added per day over the last 30 days. Deletes do not lower the rate. Under 1 GB per week reads "Not filling up". Send one notification when the forecast drops under 4 weeks or free space drops under 10 percent. It re-arms after the warning clears. The math lives in `CargoLibraryDisk.swift` in CargoRemoteKit.
- [x] Clean-up rules for watched titles (rest of #105). A title is done when every audience that started it has watched it to the end (a series: every episode on the SSD). After the wait (30 days by default, from the last finishing watch) the resident moves it to the Trash through the library trash queue. It runs once a day and after a library scan that changed the library, never while the library is offline, never for a title with no viewing events, and never for a kept title. Keep Forever is `keepForever` in the personal catalog. The rule is `CargoLibraryCleanup.swift` in CargoRemoteKit. The snapshot carries `libraryCleanup`. Settings: `CargoSettings.libraryCleanup` (off by default, 30 days).
- [x] Add a history view for completed, organized, and failed jobs.

### 5. EasySubs integration

- [x] Confirm the integration contract for EasySubs: EasySubsKit package, subtitles after organize.
- [x] EasySubsKit is a package dependency; subtitles run after organize and a subtitle failure never fails the import.

### 6. Optional metadata/watchlist features

- [x] Sync a public IMDb Watchlist dynamically as a read-only desired list.
- [x] Compare watchlist titles with recursive Put.io media and local Cargo jobs.
- [x] Give each connected client its own persistent, display-only IMDb
  watchlist without changing the resident's automation list.
- [x] Show Chill release/availability metadata without making Cargo an indexer manager.
- [x] My services, per-title availability (TMDB watch providers for the resident region, cached 24 hours) and a Watchlist status per title: Mac and iOS settings, title pages on Mac, iOS and tvOS, Watchlist filters, `cargoctl`, `cargo-mcp`. Prices and the subscription advisor were removed (mz, 2026-12-05). Follow-up: leaving-soon alerts (#110).
- [x] Show the Chill movie charts and TMDB streamer lists in Discover (Movies and TV), with "Find Releases" on each title. The Chill page is gone.
- [x] Send an explicitly selected Chill release URL to Put.io.
- [ ] Add other list providers only if they solve a real workflow gap.

### 7. Resident remote control

- [x] Define a remote-safe snapshot model that excludes local paths, bookmarks,
  and credentials.
- [x] Define a transport-neutral command interface for refresh, discovery,
  transfers, local sync, organization, and watchlist refresh.
- [x] Add an authenticated embedded read API bound to localhost on the resident Mac.
- [x] Add stable JSON envelopes, request IDs, bounded request bodies, and API
  contract tests.
- [x] Add explicit network scoping (loopback by default or local network) and
  Keychain-backed token rotation controls.
- [x] Expose the transport-neutral commands through an authenticated API route.
- [x] Add a revisioned HTTP event feed and reusable client transport foundation.
- [x] Make Cargo dual-role: the same app can be the resident server, a remote
  client, or both.
- [x] Add same-app client connection settings with a Keychain token, resident
  URL, presence registration, and heartbeat session.
- [x] Add low-information discovery and Tailscale peer auto-find; bearer-token
  pairing remains explicit so discovering a Cargo peer never grants access.
- [x] Add the authenticated presence contract and resident-side client lease
  registry; clients can register, heartbeat, query presence, and unregister.
- [x] Show resident/client connection status and connected-client presence in
  Remote Access settings.
- [x] One-string pairing (`cargo://pair?url=…&token=…`) from the resident, using its Tailscale MagicDNS name.
- [x] File health checks (#104): ffprobe probe per library file cached by size and date, TMDB runtime and original language, five findings, Mac row badge and detail lines, badge and title lines on iPhone, one warning on Apple TV, `cargoctl health`. Subtitle sync is #158.
- [ ] Add revoke/forget controls for individual client registrations.
- [x] Make the normal dashboard render the resident snapshot in client mode
  and route supported dashboard actions through the resident.
- [x] Reuse the same dashboard UI and command models for multiple client
  devices per resident.
- [x] Reconnect: the heartbeat re-registers after a resident restart. Streaming delivery is still open; the revisioned polling feed remains.
- [x] Validated across two Macs over Tailscale (pairing link, per-client search).
- [x] Scope personal watchlist snapshots and refreshes by stable client ID.

### 8. iOS SwiftUI companion

- [x] Add an iOS 17 target in the existing XcodeGen project.
- [x] Add `CargoRemoteKit` with the remote JSON models, commands, pairing
  parser, URLSession client, and contract fixtures.
- [x] Add Keychain-backed iOS pairing and resident presence registration.
- [x] Add foreground revision polling and cached last-known snapshots.
- [x] Add SwiftUI screens for Transfers, Files, Library, Discover, Watchlist,
  Inbox, History, and Settings.
- [x] Route folder navigation and long-running local sync through the resident.
- [x] Expose remote-safe TMDB metadata for Library and Watchlist titles.
- [x] Add cached iOS poster cards, poster grids, filters, and title detail sheets
  for Discover, Library, and Watchlist.
- [ ] Validate pairing and commands against a real resident from an iPhone.
- [ ] Replace long-lived bearer tokens in pairing URLs with one-time exchange
  codes before broad distribution.
- [ ] Add push notifications or opportunistic background refresh if needed.

## Non-goals for the first release

- indexer management (Chill is the provider)
- implementing torrent/magnet discovery inside Cargo
- replacing Chill or ShowRSS as a discovery service
- Plex/Jellyfin server management
- transcoding
- cloud accounts or multi-tenant permissions (multiple trusted companion
  devices are in scope)
- cloud backend or account system

## Design principles

1. Local-first: credentials, state, and history stay on the Mac.
2. Idempotent: polling the same Put.io data never creates duplicate local jobs.
3. Explainable: every job shows why it is waiting, blocked, skipped, or failed.
4. Conservative: ambiguous media is quarantined for review.
5. Recoverable: never delete remote or local content without an explicit policy and a verified prior step.
6. One viewer. A household model (people, audiences) was built and removed on 2026-12-03 as overkill.

## Local library sorting decision

Sorting is a workflow stage after download, not part of the Put.io transfer view. Cargo should use the selected SSD folder as the source of truth for the existing library:

1. Download the completed Put.io file into hidden `_Inbox` staging.
2. Inspect the filename and Put.io folder context.
3. Classify it as a movie, TV episode/season, or ambiguous item.
4. Preview the exact destination using the existing Movies and TV Shows folders.
5. Move only after the proposed destination is accepted or the rule is trusted.
6. Run EasySubs after a successful import.
7. Offer remote deletion only after local verification and explicit confirmation.

Cargo should not create a second library layout or reorganize files that were already on the SSD. Existing folder names and structure are therefore inputs to the organizer, while the Settings folder names remain the initial explicit destination configuration.

## Surfaces (app map)

Each app has one job. A feature appears only on the surfaces whose job needs
it. This map decides; an agent does not choose surfaces case by case.

| Surface | Job | Owns | Shows, read only | Does not get |
|---|---|---|---|---|
| `cargoctl` and cargo-mcp | Every capability | Every command, first | Every state | Nothing is left out |
| Mac resident (and Mac client) | Run Cargo | Settings for the resident: Put.io, Chill, shelves, services and prices, clean-up, Theater, subscriptions, pairing, extensions. Inbox, History, Health, disk. The Now Playing widget (`CargoMacWidget`). | Everything | Nothing is left out |
| iPhone | Remote and curate | Now Playing and the remote, Handoff, the watchlist, Import from Link and Share, Discover, the Search tab, title pages, Keep Forever | Library, services availability, Leaving Soon, disk summary, health badges | Resident settings that change automation (shelf rules, clean-up rules, service prices) move to the Mac when they are next touched |
| Apple TV | Watch | Home rows (Continue Watching, Leaving Soon, shelves), Library, Search, Get, the Streaming sidebar section (My services, all services, TV networks), the player, a sleep timer set with `cargoctl`, Keep on Leaving Soon titles, extension catalogs, title actions and the Activity tab (ADR 0004, only while an extension is added) | Provenance and availability lines on title pages, unreadable-file warnings | Settings beyond pairing, imports, Health lists, disk, Theater |

Rules:

- A new feature names its surfaces in its issue, from this table.
- A PR that adds UI outside the table explains why in its description, and
  updates this table in the same PR.
- Shared rules live in CargoRemoteKit. A surface only renders them.
- Connection and transient messages use the shared toast model on every
  surface. No new banners.
- `REMOTE_PLAYER_PLAN.md` "Surfaces" gives the player details. This table
  gives the boundaries.

### Deliberate differences

Each row is a difference between surfaces that Cargo keeps on purpose. A
difference that is not in this list, in a `no` cell of `features.json`, or in
an open issue is a bug. `features.json` holds the status per surface. This
list holds the reason.

| Difference | Surfaces | Reason |
|---|---|---|
| Resident settings (Put.io, shelves, clean-up rules, the quality profile, services and prices, Theater, YouTube key, pairing tokens, extensions) change only on the Mac and through `cargoctl`. | Mac, cli; not iPhone, Apple TV | The settings change what the resident does on its own. The Mac runs the resident. |
| Only the Apple TV has a moving background. | Apple TV | The TV stays on in the room all day. A phone or a Mac does not. |
| Only the Apple TV widens the focused tile of a row into its backdrop. | Apple TV | The effect needs a focus state. A phone or a Mac has none, and a tap or a click opens the title. |
| Apple TV Settings has no Devices list, no Refresh Library and no YouTube Discover Seeds editor. It holds Screen Name, Start On, Background, Skip Intro, Skip Credits, Subtitles, the resident name and Forget Resident. The Apple TV still adds a seed from a channel page or a search. | Apple TV | The first three change what the resident does or belong to every device, and a remote is slow for typing a topic. Changes arrive at once (cargo#474), and the connection toast has Try Again. Revoke is local to the Mac. Curation is the iPhone job. |
| The Apple TV title menu has no Follow, and the Apple TV has no Watchlist list, only the Watchlist menu action. | Apple TV | The Apple TV job is to watch. Curation is the iPhone job, and the Apple TV client model has no subscription command. |
| Discover on the Apple TV has no genre, year or rating filters, no company or people pages, and only the IMDb Top 250 chart. | Apple TV | Forms and long chart lists are slow with a remote. Curation is the iPhone job. |
| Fix Match (pick the TMDB title of a Library movie or series) is on the Mac, the iPhone and `cargoctl library match`, not the Apple TV. | Apple TV | The Apple TV job is to watch. A TMDB search with the remote keyboard is slow, and fixing the Library is curation. |
| Search has its own tab on iPhone and iPad (the iOS 26 search tab, at the bottom or in the sidebar). The Mac keeps the field in the Discover toolbar, and the Apple TV keeps its own Search tab. | iPhone, Mac, Apple TV | The search tab puts the field in thumb reach on the phone. The Mac has no tab bar, and the Apple TV Search tab already holds its search. |
| Recent searches show only on the Apple TV. | Apple TV | Typing with a remote is slow. On a keyboard the person types again. |
| The Apple TV transport bar has its own Subtitles menu, which replaces the system one, with Download opening a system sheet. The iPhone player has All Subtitles in its Subtitles menu, which opens one list. The iPhone remote has Search Subtitles. The Mac status menu remote has no search. | Apple TV, iPhone, Mac | The tvOS system Subtitles menu takes no custom items and names tracks by language only. The iPhone player draws its own menu. The remote lists the tracks of the screen already. The Mac has no search sheet; `cargoctl subtitles` and `use-subtitle` cover it. |
| No app has a sleep timer button. `cargoctl player <screen> sleep` sets it, and the iPhone and Apple TV screens run it. | Mac, iPhone, Apple TV | mz never uses the timer, so the controls hold only what people change while they watch. |
| The iPhone remote has no on-screen Volume Up and Down. The side buttons of the iPhone do it. The Mac menu has both. | iPhone | The phone has volume buttons, and the remote stays short. |
| Siri and Shortcuts (App Intents) exist on the iPhone only. | iPhone; not Mac, Apple TV | The Mac has `cargoctl` and `cargo-mcp` for automation, and tvOS has no Shortcuts app. Each intent maps to a CLI verb that exists. |
| Import from Link is not on the Apple TV. | Apple TV | The Apple TV has no browser to share a link from. |
| The Mac has no player for Library files. Play opens them in the default video app, so the Mac has no Continue Here position. | Mac | The Mac runs the resident; the iPhone and the Apple TV are for watching. A third player doubles the player code (#126). |
| Theater links, the Inbox, History, Health, disk and logs are not on the Apple TV. | Apple TV | They manage the library. The Apple TV job is to watch. |
| Clients never transcode, organize or verify files. | iPhone, Apple TV | The resident does the work. Clients only play. |
| The Top Shelf exists only on the Apple TV. | Apple TV | It is a tvOS system feature. |
| The Apple TV plays a trailer only while YouTube is set up on the Mac, because the resident streams it like Play now. The iPhone and the Mac play it in a web view with no setup. Every platform plays it from the artwork, which carries a Watch Trailer capsule. | Apple TV, iPhone, Mac | tvOS has no web view, so the resident streams the trailer. |
| The Mac poster view of a video shelf shows one sorted grid. The Mac list view shows the rows of the video shelf layout. | Mac | The Mac poster grid has no section headers. The list view and the channel pop-up give the rows and the channels. |
| `cargo-mcp` tools and `cargoctl logs` exist only in the command line. | cli | They serve scripts and AI clients. Each MCP tool runs one `cargoctl` command. |

## Settings information architecture

Settings is deliberately a workflow, not a flat list of unrelated preferences:

1. Connect Put.io in the browser.
2. Observe remote transfers.
3. Sync completed files to hidden SSD staging.
4. Classify, preview, and organize into the existing local library.
5. Run post-import automation such as EasySubs.
6. Notify on meaningful changes.
