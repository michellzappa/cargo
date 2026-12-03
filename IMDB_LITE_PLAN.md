# IMDb Lite and Cargo integration

Use the existing `CargoIOS` SwiftUI app and Cargo resident to deliver the first iPhone-to-library workflow. Start with a watchlist title, open its details, find a release on Chill, select it, and track it through Put.io and Cargo to the SSD library. Add richer metadata discovery and the `imdb-lite` CLI after validating this path. A separate iOS target is a later packaging decision.

## Implementation issues

- [ ] Step 1a · Align the Cargo watchlist and title status ([#22](https://github.com/michellzappa/cargo/issues/22))
- [ ] Step 1b · Reuse Chill → Put.io and track the chosen release ([#23](https://github.com/michellzappa/cargo/issues/23))
- [ ] Step 1c · Complete the flow in the existing Cargo iOS app ([#24](https://github.com/michellzappa/cargo/issues/24))
- [ ] Step 2 · IMDb Lite CLI, richer metadata, and API ([#21](https://github.com/michellzappa/cargo/issues/21))
- [ ] Optional · Trivia and connections provider ([#25](https://github.com/michellzappa/cargo/issues/25))
- [ ] Follow-up · iPhone TV subscriptions and upcoming episode schedule ([#26](https://github.com/michellzappa/cargo/issues/26))
- [ ] Follow-up · Browse and search for shows in Add Series ([#27](https://github.com/michellzappa/cargo/issues/27))
- [ ] Follow-up · Browse by production company ([#34](https://github.com/michellzappa/cargo/issues/34))
- [ ] Follow-up · Recent, genre, and actor discovery ([#37](https://github.com/michellzappa/cargo/issues/37))
- [ ] Product direction · Own watchlists, preferences, and viewing history ([#35](https://github.com/michellzappa/cargo/issues/35))
- [ ] Playback · Verify playback and scope a tvOS client if needed ([#36](https://github.com/michellzappa/cargo/issues/36))

## Ownership and integration

| Component | Owns |
| --- | --- |
| Cargo resident | SSD index, watchlist membership and title status, transfers, inbox, organization, and series subscriptions |
| Cargo iOS | Existing pairing, keychain, snapshots, Discover, Watchlist, Library, title details, and explicit acquisition |
| `imdb-lite` service, later | Richer provider metadata, SQLite cache, CLI, and an optional API facade that delegates state and actions to Cargo |

Cargo already serves `/v1/library`, `/v1/watchlist`, `/v1/state`, a revisioned `/v1/events` feed, and `/v1/commands`. Its library metadata includes typed TMDB IDs when available. Use the resident API as the integration boundary. Keep Cargo-specific operations in `CargoCoordinator`, and add a narrow command or DTO wherever the existing API cannot identify a title or track a request. See [Cargo remote API and iOS client](README.md#ios-companion), [remote DTOs and commands](Sources/Cargo/Core/CargoRemoteControl.swift), and [library matching](Sources/Cargo/Services/CargoCoordinator%2BLibrary.swift).

The resident's public IMDb watchlist is a read-only desired list, and Cargo also supports a separate, display-only IMDb watchlist per connected client. Keep both source scopes explicit. Cargo now stores its own editable title bookmarks on the resident, keyed by typed TMDB ID. The iPhone shows **Saved in Cargo** separately from imported IMDb entries. Add and remove through `POST /v1/imdb-lite/bookmark`. A bookmark can carry provenance (source URL, source name, import date, blurb) when it came from `POST /v1/list-import/confirm`. Bookmarking and refreshing a list leave acquisition to the existing release and subscription actions. See [Cargo watchlist behavior](Sources/Cargo/Services/CargoCoordinator%2BWatchlist.swift) and [the personal catalog plan](https://github.com/michellzappa/cargo/issues/35).

The existing iOS app already has a watchlist detail action that searches releases by title and year, a release results view with a Send to Put.io button, paired authentication, and a revisioned snapshot feed. Extend `Sources/CargoIOS/ClientModel.swift` and `Sources/CargoIOS/CargoRootView.swift` in place. Build the existing `CargoIOS` scheme with its current iOS 26 deployment target. If a separate IMDb Lite target is useful after the core flow works, reuse the client and shared views and evaluate its proposed iOS 18 minimum then. See [iPhone title and release UI](Sources/CargoIOS/CargoRootView.swift) and [project targets](project.yml).

## First iPhone-to-library workflow

1. Open a watchlist title in the paired Cargo iOS app and select Search Releases. Reuse `POST /v1/discover/search`, including the title's year. Show the release candidates and their existing quality metadata.
2. Explicitly select a release and reuse the resident `sendChillRelease` path, which calls Chill's transfer handoff and refreshes Put.io. Confirm Cargo's existing automatic sync setting on the test host, or use its existing Inbox actions. Carry the selected title identity into the acknowledgement where needed for reliable status.
3. Observe the accepted transfer, the available Put.io file, the Cargo sync job, any Inbox review, and final indexed library entry. Reopen the title from Watchlist and Library and verify the status agrees with the Mac.
4. Test with stubs first. For the private-network smoke test, use a fixture or explicitly selected media and confirm Cargo can see the organized file. See [Cargo search API](Sources/Cargo/Services/CargoRemoteAPI.swift) and [Chill transfer handoff](Sources/Cargo/Services/CargoCoordinator%2BChill.swift).

## Later · CLI, metadata, and HTTP API

Cargo's paired API serves read-only title details through
`POST /v1/imdb-lite/title` with `{"key":"tt14218830"}` or a typed TMDB
key. The iPhone title viewer and `cargoctl imdb-lite` use that route.
The standalone Python CLI can use it when its direct TMDB lookup fails.
The paired iPhone can also call `POST /v1/imdb-lite/search` for title text,
IMDb IDs or URLs, and company browsing. A company request uses a positive
`companyID` and an empty `query`. Fetch available company IDs by name through
`POST /v1/imdb-lite/companies`. This filter uses TMDB production credits.
**Titles** starts with the first weekly trending movie page from
`POST /v1/imdb-lite/trending`. The paired API also resolves people by
name through `POST /v1/imdb-lite/people` and provides their full available
movie and TV filmography through `POST /v1/imdb-lite/person`. These lookups
run when the user opens the view or submits a search.
The separate facade below remains a proposed API for standalone clients.

Start the CLI as an independent `imdb-lite/` workspace in this repository so the API and fixtures can be reviewed together. Use Python 3.12+, `sqlite3`, and a maintained ASGI stack as proposed defaults. Keep the CLI useful on its own. Add the HTTP facade when a client needs the richer provider API. Cargo iOS can ship the first workflow with its existing pairing and resident API.

- `imdb-lite search <query> [--type movie|tv|all] [--json]`
- `imdb-lite info <tt_id|tmdb:movie:<id>|tmdb:tv:<id>> [--trivia] [--connections] [--json]`
- `imdb-lite discover [--feed trending|recent|top] [--json]`
- `imdb-lite library sync [--path <ssd_library_path>] [--json]`
- `imdb-lite serve [--port 8787] [--token-file <path>]`

Use the same application functions and DTOs for CLI and HTTP. Use TMDB for search, typed IDs, external IDs, cast and crew, posters, and region-specific provider availability when configured. Use OMDb optionally for a source-labelled IMDb rating. Trending defaults to the weekly movie/TV feeds. Recent & Interesting combines recent releases and premieres with an explicit date window, vote-count floor, and score threshold. Put the choices in configuration and test ranking with fixture data. See [TMDB search and external IDs](https://developer.themoviedb.org/docs/finding-data), [TMDB attribution](https://developer.themoviedb.org/docs/faq), and [OMDb API](https://omdbapi.com/).

Store the cache at `~/.imdb-lite/cache.db` by default. Persist core metadata across restarts and allow refresh. Use a 12-hour default for discovery and seven days for trivia and connections where provider terms permit. Cache records carry source and retrieval time. Bound upstream timeouts, honor rate limits, and serve labelled stale results after transient upstream failures. Run migrations transactionally and use fixture-based tests with no live provider keys.

Use authenticated localhost HTTP as the common transport and defer an optional Unix socket until a caller needs it. Keep the listener on `127.0.0.1:8787` by default. Expose it to iOS over private Tailscale HTTPS on a listener separate from Theater's public Funnel. Keep the Cargo credential and provider keys on the Mac. Load the bridge bearer token from a restricted file or secret input and store it in iOS Keychain. Redact credentials and omit absolute SSD paths from remote DTOs. See [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve).

## Future IMDb Lite API contract

All routes under `/api/v1` use bearer authentication. Publish a versioned OpenAPI contract and shared JSON fixtures before the iOS pass. Use camelCase fields, ISO 8601 timestamps, cursor pagination for growing lists, and a stable `{ "error": { "code", "message", "retryable" } }` envelope.

| Route | Behavior |
| --- | --- |
| `GET /api/v1/discover` | `trending`, `recentInteresting`, and `inWatchlist`, with status on every title |
| `GET /api/v1/search?q=…&type=all` | Search by title or resolve an IMDb ID. Return movie and series results with poster, year, rating source, and Cargo status. |
| `GET /api/v1/title/{titleKey}` | Details, credits, provider availability, and enrichment status. Keys accept IMDb IDs and typed TMDB IDs. |
| `GET /api/v1/people/{tmdbId}/credits` | Filmography with the same Cargo status annotations |
| `GET /api/v1/library` | Paginated library view sorted by most recently added |
| `GET /api/v1/cargo/queue` | Queue and terminal request statuses with stable request IDs |
| `GET /api/v1/watchlist` | Paginated personal and imported entries with source markers |
| `POST` / `DELETE /api/v1/watchlist/{imdbId}` | Idempotent personal bookmark or removal |
| `POST /api/v1/cargo/save` | Validate the title, submit an explicit intent, and acknowledge Cargo's result |

Each summary carries `mediaType`, `tmdbId`, optional `imdbId`, and `cargoStatus`. `cargoStatus.state` is `in_library`, `queued`, `watchlisted`, `not_saved`, or `unknown`. Prefer confirmed library presence for the requested scope, then an acknowledged active request, then a bookmark. Include an independent `isWatchlisted` flag so bookmarking still works on queued or owned titles. Include available episode scope, `checkedAt`, optional `addedAt`, and an opaque library item ID. Keep last-known state with a stale marker during outages. Use `unknown` when the bridge lacks evidence to decide.

## Shared Cargo status and acquisition

### Read state and reconcile

macOS and iOS each compute watchlist badges today and disagree in edge cases. Put the shared resolution in Cargo and return a typed, backward-compatible result in the resident snapshot. Keep membership separate from progress. Represent Wanted, Queued or Transferring, Available on Put.io, In Inbox, and In Library, with the source and freshness needed to explain each status. Only current indexed ownership confirms In Library. Match IMDb ID first, then `(mediaType, tmdbId)`, then unique type/title/year when stable IDs are unavailable. Use the existing episode inventory for partial TV ownership. Preserve stale snapshots when the resident or SSD goes offline and suppress acquisition decisions that depend on missing state. See [macOS watchlist status](Sources/Cargo/UI/Pages.swift) and [iOS watchlist status](Sources/CargoIOS/CargoRootView.swift).

The later CLI can consume `/v1/state` plus `/v1/events` or bounded polling, with a full refresh after restart or a revision gap. If direct standalone scanning is needed, `library sync --path` is an explicit read-only fallback with separate provenance. Parse sidecars and filenames conservatively and replace the fallback snapshot only after a successful scan.

### Submit acquisition

Start with the existing explicit release picker for movies. Pass the selected result to the existing resident handoff. Add a narrow typed command or backwards-compatible command fields only where Cargo needs the canonical title identity, a correlation ID, or a confirmed acknowledgement. Keep automatic release selection behind a later policy decision. For TV, keep the existing explicit subscribe and episode intents. Use `addSeriesSubscription` with `.newOnly` and the existing episode lookup and ledger. See [Cargo's Chill adapter](Sources/Cargo/Services/CargoCoordinator%2BChill.swift) and [subscriptions](Sources/Cargo/Services/CargoCoordinator%2BSubscriptions.swift).

Use the existing transfer acknowledgement and ID where available. Record a durable request ID in Cargo when needed to deduplicate retries and correlate title progress. Reconcile timeouts against Put.io state before resubmitting. If reconciliation is inconclusive, surface an uncertain submission. The later HTTP facade can accept an `Idempotency-Key` and Cargo-issued selections, with HTTP 202 and `queued` only after acknowledgement. Keep `subscribed`, `already_in_library`, `selection_required`, `no_release`, and `cargo_unavailable` distinct. Keep Put.io access and SSD mutations inside Cargo.

## Existing iOS app and richer discovery

Use the existing Swift 6 client and pairing for the first workflow. Reuse its title detail, release list, transfers, Inbox, and Library. Add rich metadata and the following discovery refinements as the provider contract becomes available. A later separate client can pair with the private HTTPS facade using Keychain and the same fixtures.

- **Discover** shows Trending and Recent & Interesting with All, Movies, Series, and In Library filters.
- **Search** uses `.searchable`, debounce, cancellation, and recent searches stored on device.
- **Watchlist & Library** shows bookmarks, queued work, and recently added titles with stale or offline state when needed.
- **Title detail** shows artwork, synopsis, year, runtime or seasons, rating source, availability, and tappable cast credits. Use Info, Trivia, and Connections sections. Reveal spoilers per item on tap. Navigate to related titles using the same details and save flow.
- **Save to Cargo** shows the result confirmed by Cargo, supports release selection where required, and updates library status after foreground refresh. In Library details show safe resolution and episode metadata when available.

## Optional IMDb enrichment

Treat trivia and connections as a provider task that can run alongside the three passes. Verify access, supported fields, attribution, and caching terms before choosing a provider. IMDb offers a licensed GraphQL product through AWS Data Exchange, with schema access after subscription. Its listed non-commercial datasets offer a documented subset, including ratings, and do not list trivia or connections. If no suitable provider is available, return an explicit enrichment status and link to the corresponding IMDb pages. An enabled provider returns `{ text, isSpoiler }` trivia and categorized connections with stable linked-title IDs. Keep the core flows usable during provider failure. See [IMDb API access](https://data.imdb.com/documentation/api-documentation/getting-access/), [schema access](https://data.imdb.com/documentation/api-documentation/key-concepts/), and [IMDb non-commercial datasets](https://data.imdb.com/non-commercial-datasets/).

IMDb's licensed bulk data dictionary lists `movieConnections` under Essential
v2 and documents `isSpoiler` for trivia and goofs. The separate Trivia and
Goofs sample can validate those fields. Production display and caching need
the corresponding entitlement. Public GraphQL documentation leaves field
availability open until subscription, so leave the IMDb links in place until
the entitled schema and license are confirmed. See [IMDb title fields](https://data.imdb.com/documentation/bulk-data-documentation/data-dictionary/titles/)
and the [Trivia and Goofs sample](https://aws.amazon.com/marketplace/pp/prodview-z74mxddtzkszc).

## End-to-end acceptance

1. On a paired iPhone, find a known movie by title and a series by IMDb ID. Verify a known movie and partially owned series against the Cargo library, including after disconnect and reconnect.
2. Verify resident and personal IMDb watchlist source scoping. For editable bookmarks, test add/remove and persistence with no transfer side effect.
3. Submit a fixture movie from its watchlist details through the existing release picker. Verify one Cargo handoff, including after retries where supported, then observe Queued → In Inbox if required → In Library after normal Cargo organization.
4. Exercise no release, multiple results, new-only series subscribe, explicit episode, and offline resident scenarios. Verify the UI only claims a transfer was queued after acknowledgement.
5. Test with stub providers and a temporary database first. Run the Cargo test suite and iOS build on the designated build Mac. Run a private-network smoke test without modifying Theater routing or placing live acquisition requests during automated tests.
