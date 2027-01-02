# CLI and MCP

`cargoctl` and `cargo-mcp` are Cargo's terminal and AI client interfaces. New capabilities land here first before or alongside the Mac, iPhone, and Apple TV apps.

## How they run

Installing Cargo with `./scripts/build-app.sh` places two thin wrapper scripts in `~/.local/bin`:

- `cargoctl` runs `Cargo --cli`
- `cargo-mcp` runs `Cargo --mcp`

Because both invoke the signed `Cargo.app` binary on your Mac, they inherit the app's macOS Keychain grants without storing tokens in plaintext files and never print credentials.

The Cargo Mac app must be running for resident commands. Only `local`, `putio`, and `logs` run without the resident open.

## `cargoctl`

All `cargoctl` commands output JSON (`cargoctl help` prints the full summary). List commands (`transfers`, `files`, `media`, `jobs`, `history`, `library`, `watchlist`, `subscriptions`, `ledger`, `theater`, `watched`, `devices`, `players`, `screens`, `disk`, `pairing`, `local`, `putio`) support `--grep <text>` and `--limit <n>`.

### Status, snapshots, activity, digest, and tonight

- `cargoctl status`: build version, Put.io and Chill status, disk space, item counts, and key-frame pre-scan progress
- `cargoctl state`: complete resident snapshot (large; prefer a specific list)
- `cargoctl library`, `watchlist`, `subscriptions`, `ledger`, `theater`, `transfers`, `files`, `media`, `jobs`, `history`, `pending-trash` (including Theater hold summaries), `personal-catalog`: inspect individual snapshot lists
- `cargoctl activity [--since <iso-date|12h|3d>] [--warnings]`: recent downloads, organizations, failures, and clean-up moves newest first (24 hours by default)
- `cargoctl digest [--days <n>]`: summary of recent days (7 by default): landed titles, followed episodes, Watchlist availability, and unwatched titles waiting on disk
- `cargoctl tonight --minutes <n> [--mood <light|tense|thoughtful|romantic|epic|scary>] [--limit <n>]`: picks unwatched titles on disk that fit your available time

### Discover, metadata, trivia, connections, Watchlist, and Import from Link

- `cargoctl discover`: run the same query as Discover (`--kind movie|tv`, `--source trending|new|top|my-services|free|for-you|premieres|ontheair|returning|chart:<name>|collection:<id>|streamer:<id>|genre:<id>|company:<id>|person:<id>|network:<id>|extension:<extension id>:<catalog id>`, `--genre`, `--keyword`, `--country`, `--language`, `--from`, `--to`, `--min-runtime`, `--max-runtime`, `--min-rating`, `--free`, `--sort popularity|rating|newest|oldest`, `--hide-library`, `--hide-watchlist`, `--show-watched`, `--search`, `--page`)
- `cargoctl film-lists`: the Criterion Collection, Letterboxd Top 500 and IMDb Top 250, with the films on each list, in your Library and watched. `film-lists refresh` fetches every list now and downloads nothing. Read one list with `cargoctl discover --source list:criterion|list:letterboxd500|list:imdbTop250`. A list takes `--sort`, `--genre`, `--year-from`, `--year-to`, `--min-rating`, `--search`, `--hide-library`, `--hide-watchlist` and `--hide-watched`. Without `--sort` it is in list order. It rejects the filters it cannot apply. MCP: `cargo_film_lists`, and `cargo_discover` to read one list
- `cargoctl discover streamers [--kind movie|tv]` and `cargoctl discover networks [--search <text-or-id>]`: full regional TMDB streaming services by regional priority and UK/BR/US + custom TV networks (`discover network add <id> [--name <name>] | remove <id>`)
- `cargoctl discover keywords <query>` and `cargoctl discover collections <query>`: search TMDB keywords and movie collections
- `cargoctl discover views`, `discover view save <name> [--id <id>] [--pin] [flags...]`, `discover view remove <id>`: list, save (optionally pinned to Apple TV Home), or remove saved Discover views
- `cargoctl discover recommendations [--kind movie|tv] [--show-watched]`: private on-resident recommendation sections from viewing history
- `cargoctl discover destinations` and `cargoctl discover destination <id> [--collection <cid>] [--facet <k=v>] [--sort <id>] [--query <text>] [--cursor <c>] [--surprise]`: list built-in and extension Discover destinations, open structured pages, drill into collections, filter, search, paginate, or pick a Surprise item
- `cargoctl imdb-lite ...`: inspect TMDB title details, seasons, search, genres, companies, people, recent, trending, and Cargo watchlist bookmarks (`bookmarks`, `save`, `remove`)
- `cargoctl title-state <key>` and `cargoctl trivia <imdb-id> [--refresh]`: inspect one title's full state or cached IMDb trivia
- `cargoctl connections <imdb-id> [--refresh]`: the IMDb movie connections of one title (follows, followed by, references, spoofs, edited into, and so on), grouped by category, each item with its IMDb ID. The resident caches them 7 days, like trivia
- `cargoctl not-interested [add|remove <typed-tmdb-key>]`: list, hide, or restore Discover titles
- `cargoctl watched [--since <iso-date|12h|3d>]`: list viewing history newest first with event IDs, keys, episodes, source, and whether each title is on the SSD (`cargoctl history` stays the activity feed)
- `cargoctl watched set <typed-tmdb-key> [S E] [--unwatched]`, `watched date <event-id> <iso-date>`, `watched remove <event-id>`: mark titles or episodes watched and edit viewing history dates
- `cargoctl diary [--year <yyyy>] [--limit <n>]`: the viewing diary from the viewing history, newest first, with watch dates, a rewatch flag and your one-line note per title
- `cargoctl diary year [<yyyy>]`: year in review: watches, distinct titles, rewatches, hours (counts only watches whose runtime Cargo knows from the SSD copy, and says how many it could not count), watches per month, most watched titles and documentary against other. It lists the stats the data cannot support: top directors (Cargo keeps no credits for watched titles) and together against solo (Cargo has no such mode)
- `cargoctl diary note <typed-tmdb-key> <text>` and `diary note <typed-tmdb-key> --clear`: set or clear your one-line note (280 characters) on a title. The resident stores it in the personal catalog, not in a second history
- `cargoctl diary export [--format json|letterboxd] [--year <yyyy>] [--out <file>]`: the diary as plain JSON or as a Letterboxd import CSV (`Title,Year,imdbID,tmdbID,WatchedDate,Rewatch,Review`). Letterboxd takes movies only, so episodes and downloaded videos are counted as skipped. `--out` writes a new file and refuses an existing one
- `cargoctl list-import extract <url>` and `cargoctl list-import confirm <url> <typed-tmdb-key>...`: extract titles from a public list URL and confirm selections within 30 minutes

### My services

- `cargoctl services`, `services set <provider-id>`, `services remove <provider-id>`: manage the streaming services you have in your resident's region
- `cargoctl availability <typed-tmdb-key>`: check where one title streams in your region
- `cargoctl watchlist-services`: group Watchlist titles by whether they stream on your services, on other services, or nowhere in your region

### YouTube

- `cargoctl youtube status`: check API key status plus `yt-dlp` (with version), `deno`, and `ffmpeg` availability
- `cargoctl youtube key set` and `youtube key clear`: save (from stdin, such as `pbpaste | cargoctl youtube key set`) or clear your YouTube Data API v3 key in Keychain
- `cargoctl youtube search <query>`, `youtube video <link or id>`, `youtube channel <id or @handle> [--page <token>]`: search YouTube, open video pages, or list 25 channel uploads per page
- `cargoctl youtube discover [--row <id>] [--refresh]` and `youtube feedback <video id> <not-interested|fewer-channel|more>`: read and tune Cargo's private YouTube Discover mix
- `cargoctl youtube seeds`, `youtube seed add <topic|@channel|playlist URL> [--boost] [--until <YYYY-MM-DD>]`, `youtube seed remove <id>`: manage Discover seeds
- `cargoctl youtube play <link or id> [--screen <name or id>]`: stream a video or live stream through the resident without downloading
- `cargoctl youtube get <link or id>` and `youtube jobs`: download a video to the `YouTube` shelf and monitor download progress
- `cargoctl youtube follow <id or @handle>`, `youtube unfollow <id or @handle>`, `youtube following`: follow channels for automatic new-upload downloads

### Library, shelves, health, and clean-up

- `cargoctl library find <text>`, `library show <library-id>`, `library files <library-id>`: search library titles, inspect details, or list exact media filenames. Each movie and episode file in `library files` has a `format` object (`width`, `height`, `videoCodec`, `bitDepth`, `dynamicRange`, `dolbyVisionProfile`, `audioCodec`, `audioChannels`) from the File Health probe. A video has no `format`, and a file has none until the probe has read it. MCP: `cargo_library` action `files`.
- `cargoctl library match <library-id> <tmdb-id|imdb-id|link>`, `library match <library-id> --reset`: Fix Match. Set the TMDB title of a library movie or series, or forget the pick. A bare number is a TMDB ID of the item's kind. MCP: `cargo_library` action `match` with `ref` or `reset`.
- `cargoctl disk`: volume free/total space, shelf sizes, growth forecast, largest titles, and the path and size of each cache folder in `<libraryRoot>/.cargo-cache`: `theaterCache` (`theater`), `vodIndexCache` (`vod-index`), `seekPreviewCache` (`seek-previews`) and `localVideoArtCache` (`local-video-art`)
- `cargoctl shelves`, `shelves add`, `shelves set` (`--symbol`, `--home on|off`, `--keep on|off`, `--sort added|oldest|title|year|default`), `shelves remove`, `shelves move <library-id> <shelf-id|default> [--yes]`: inspect and manage shelves (moves movies, shows, or downloaded YouTube videos to another video shelf; `default` is refused for videos)
- `cargoctl cleanup [status]`, `cleanup run [--dry-run]`, `cleanup keep <library-id>`, `cleanup unkeep <library-id>`: inspect or run watched clean-up and Keep Forever flags
- `cargoctl trash <library-id>`, `trash confirm <plan-id>`, `trash cancel <request-id>`: two-step library Trash plan and cancelation
- `cargoctl health [--title <id>]`, `health subtitles <library-id>`: inspect File Health findings and fetch missing subtitles

### Acquisition, Following, and Calendar feed

- `cargoctl get <title-key> [--season <n> [--episode <n>]] [--pick <n>] [--confirm] [--force]`: preview ranked Chill releases or send one to Put.io
- `cargoctl search-releases <query>` and `cargoctl send-release <magnet or URL> [--title <text>] [--watchlist <imdb-id>]`: manual Chill search and release hand-off
- `cargoctl transfer retry|cancel <transfer-id>`, `transfer add <magnet-or-url>`, `transfer clean`: manage Put.io transfers
- `--key <text>` on `transfer add`, `send-release` and `command`: an idempotency key (1 to 128 letters, digits, `- _ . :`). The resident runs a command with one key once for 24 hours, so a retry starts no second transfer. The answer has a `result` with the `transferID` or `jobID` that the command started. MCP tools `cargo_command`, `cargo_transfer` and `cargo_send_release` take `idempotency_key`.
- `cargoctl inbox`, `inbox files`, `inbox scan`, `inbox organize <id>`, `inbox replace <id>`, `inbox skip <id>`, `inbox clear-failed`: manage `_Inbox` downloads. `inbox files` lists the files in `_Inbox` that no job covers. `replace` works only on an item that has a `replaces` field in the listing: a movie file that beats the Library file of the same title. It moves the old video and its subtitle files to the macOS Trash, then organizes the new file into the place. It refuses while a screen plays the old file, a Theater link holds it, or it waits in the Trash queue. `organize`, `replace` and `skip` take a job UUID, or the `id` of such a file (its path inside `_Inbox`). The resident accepts an `id` only when its current listing holds it and the file resolves inside `_Inbox`. `inbox scan` looks at `_Inbox` now, organizes what the settings allow, and lists what moved, what waits and what failed
- `cargoctl subscriptions add-series|add-feed|pause|resume|remove` and `cargoctl ledger set <imdb-id> <season> <episode> <state>`: manage followed series/feeds and episode states
- `cargoctl subscriptions check [<id>]`: Check now. The resident reads the schedule and the aired episodes of one followed series, or of all, and sends each episode that is due through Chill to Put.io. MCP: `cargo_subscriptions` with action `check`, or `cargo_command` with `checkSubscriptions {id?}`
- `cargoctl subscriptions get-season <id> <season>`: Get season. The resident adds each aired episode of that season that it does not know to the ledger and sends it through the same fetch as Check now: one release per episode, never a season pack. MCP: `cargo_subscriptions` with action `get_season` (`id`, `season`), or `cargo_command` with `getSeason {subscriptionID, season}`
- `cargoctl subscriptions profile <id> [--resolution <r>] [--max-gb <n>] [--codec <c>] [--pool <n>]` or `profile <id> --clear`: sets the quality profile of one series. An option left out takes the default (1080p, 4 GB, any codec, pool 3). `--max-gb 0` removes the cap. `--clear` uses the global profile. MCP: `cargo_subscriptions` with action `profile` (`id`, `resolution?`, `max_gb?`, `codec?`, `pool?`, `clear?`), or `cargo_command` with `setSubscriptionQuality {id, profile?}`
- `cargoctl quality [show]`, `quality set [--resolution <r>] [--dv on|off] [--hdr10 on|off] [--atmos on|off] [--original-audio on|off] [--max-mb-per-min <n>|off] [--ban <group,...>]`: the hardware quality profile. It ranks releases in `get`, the episode fetch and the iPhone and Apple TV release lists
- `cargoctl quality upgrades`: library movies whose probed format (from the file health cache) is below the profile resolution, or SDR when the profile asks for Dolby Vision or HDR10. A movie with no format read yet is not listed. A title that a Theater link holds is not listed. `cargoctl quality upgrade <library-id> [--pick <n>] [--confirm]` previews the releases that beat the current file on resolution or dynamic range and, with `--confirm`, sends one. Cargo keeps the old file: trash it with `cargoctl trash <id>` after the new file lands. MCP: `cargo_quality` with action `show`, `set`, `upgrades` or `upgrade` (`id`, `pick?`, `confirm?`)
- `cargoctl calendar [status|url|rotate|revoke|check]`: inspect or control the Apple Calendar feed and check Watchlist digital releases

### Extensions (cargo.ext.v1)

Extensions are local HTTP services that add Discover catalogs, title actions, jobs and hooks ([ADR 0004](adr/0004-generalization-and-extensions.md)). The resident keeps the URL in `state.json` and the token in the Keychain. Clients and `cargoctl extensions` never show either.

- `cargoctl extensions [list]`: each extension with its ID, name, version, online state, last error, catalogs, title actions, jobs and hooks
- `cargoctl extensions add <url> [--token] [--allow-remote]`: read the manifest at the URL and register the extension. `--token` reads the bearer token from a hidden prompt or from stdin, never from an argument. A host that is not this Mac needs `--allow-remote`. The same manifest ID again replaces the registration
- `cargoctl extensions remove <id>`: remove the extension and delete its token
- `cargoctl extensions refresh [id]`: read the manifest and the jobs again
- `cargoctl extensions setup-save <id> <stepID>`: send the field values of one setup step to the extension ([ADR 0005](adr/0005-extension-setup-steps.md)). The values are one JSON object of strings from a hidden prompt or from stdin, never from an argument. `cargo-mcp` cannot do this. The extension stores the values: Cargo keeps none
- `cargoctl extensions setup-test <id>`: ask the extension to run its setup check. `extensions` shows the progress as `setupStatus`
- `cargoctl extensions jobs`: the jobs the extensions report, active first. `cargoctl jobs` stays the Put.io download list
- `cargoctl extensions job <extID>:<jobID> retry|cancel|remove`: send one job action to its extension
- `cargoctl status` counts `extensions`, `externalJobs` and `inboxItems`
- `cargoctl extensions catalog <extID>:<catalogID> [movie|tv] [--page <n>] [--limit <n>]`: one page of an extension catalog. `--limit` is the page size (default 40)
- `cargoctl extensions destination <extID>:<destID> [--collection <cid>] [--facet <k=v>] [--sort <id>] [--query <text>] [--cursor <c>] [--surprise]`: open a structured destination page from an extension, drill into collections, or pick a Surprise item
- `cargoctl extensions video-feed <extID>:<sourceID> [--cursor <c>] [--limit <n>]`: fetch one page of candidates from a declared extension video source
- `cargoctl extensions video-search <extID>:<sourceID> <query> [--cursor <c>] [--limit <n>]`: search a declared extension video source
- `cargoctl extensions video-channel <extID>:<sourceID> <channelID> [--cursor <c>] [--limit <n>]`: read a channel page and uploads from an extension video source
- `cargoctl extensions options <extID>:<actionID> movie|tv <title flags>`: the options a picker title action offers for one title
- `cargoctl extensions run <extID>:<actionID> movie|tv <title flags> [--option <id>]`: run a title action for one title. A picker action needs `--option` from `extensions options`. The title flags are `--tmdb <id>`, `--imdb <tt…>`, `--title <text>`, `--year <yyyy>`, `--season <n>` and `--episode <n>`. Give `--tmdb`, `--imdb` or `--title`

The reference extensions are:

- `Extensions/watch-folder/cargo_ext_watch_folder.py` (Python, standard library only): offers the films in a folder as the catalog `folder` and the picker action `import`, copies a chosen film into the Inbox as `<name>.part`, renames it when it is complete, then runs `cargoctl inbox scan`. Start it with `python3 Extensions/watch-folder/cargo_ext_watch_folder.py --source <folder> --inbox <library>/_Inbox`, then `cargoctl extensions add http://127.0.0.1:41200`. `Extensions/watch-folder/selftest.py` checks every cargo.ext.v1 endpoint and the Inbox handoff without Cargo (`scripts/verify` runs it). `Extensions/watch-folder/e2e.sh --source <folder>` runs the same steps against the live resident through `cargoctl` only.
- `Extensions/documentaries/cargo_ext_documentaries.py` (Python, standard library only): exposes ARTE.tv, NHK World-Japan, Mediathek, Internet Archive, Open Lectures, and opt-in US-region PBS (`--enable-pbs`) as declarative `destinations`, playable `videoSources`, and episode anthology `catalogs`. Start it with `python3 Extensions/documentaries/cargo_ext_documentaries.py --port 41210`, then `cargoctl extensions add http://127.0.0.1:41210`. `Extensions/documentaries/selftest.py` verifies its contract in `--fixture-mode` offline (`scripts/verify` runs it).

### Playback, screens, pairing, devices, and Theater

- `cargoctl devices`, `devices paired`, `devices revoke <id>`: inspect devices and revoke per-device tokens (`devices paired` also shows the failed sign-ins)
- `cargoctl streams`, `playback check <library-id> [--season <n> --episode <n>] [--audio <n>] [--legacy]`, `playback errors`, `playback report [--since 7d]`: inspect live delivery, decode health, and session stall reports. `playback check` plays as a current iPhone or Apple TV, which decodes HEVC, Dolby Vision and Dolby Digital. `--legacy` plays as an older client that copies only H.264. `--audio` streams another audio track of the file, counted from 0; the answer lists the tracks.
- `cargoctl playback soak [<library-id> ...] [--capabilities appletv|iphone|legacy] [--paced <seconds>] [--season <n> --episode <n>] [--player]`: a soak test of the resident's playback path. For each title it opens a real playback session, as a screen does, then fetches the playlists and the media with no token, as AVPlayer does: the first three segments, then one segment per segment length for `--paced` seconds (30 by default), then three segments after a seek to 25, 50 and 90 percent. A direct file is read in byte ranges of about six seconds of media. Each request records the time to the answer and to the last byte. The answer lists every request, a summary per title (open time, start time, seek times, p50 and p95, slow requests over 2 s, requests past the 4 s AVPlayer limit, failures) and one line per title. Without IDs, the soak probes Library movies and videos, newest first, and takes one title per stream mode that the planner picks for the client. It refuses to start while a screen plays and stops when one starts. The resident keeps no playback record of a soak session. The requests go over loopback, so the numbers show the resident (ffmpeg, disk, load), not the network. With `--player` the soak also plays each title in Apple's own player on the Mac, muted and with no window, at the start and again after a seek to the middle. A title that this player rejects is failing, even when every request answered. A pass on the Mac does not prove that an Apple TV plays the title. A Mac with no HDR screen cannot play the master playlist of an HDR title, so the soak plays the media playlist and says so.
- `cargoctl previews make <library-id> [--season <n> --episode <n>]` and `previews status`: queue the seek previews of one movie or episode (one frame every 10 seconds for the iPhone and Apple TV scrubbers), and show the job: the waiting files, the file in the making, and the made and failed counts. The answer of `make` is `ready`, `queued`, `making` or `unavailable`. The job runs only when no stream plays. The first play of a file queues it too. `cargo_playback` with action `previews` does the same: with an `id` it queues, without one it shows the status
- `cargoctl markers <library-id> [--season <n> --episode <n>] [--fresh]`: inspect Skip Intro and Skip Credits segments
- `cargoctl subtitles search <library-id> [--season <n> --episode <n>] [--lang <code>]` and `subtitles get <library-id> <file-id> [...]`: search OpenSubtitles for one movie or episode file (release name, hash or name match, downloads, file ID), then get one result. The resident saves it next to the media file as `<name>.<code>.srt`. The language defaults to the subtitle setting
- `cargoctl subtitles best <library-id> [--season <n> --episode <n>] [--lang <code>]`: search and get the best result in one step, the first result (exact file matches first, then most downloads; a result you already saved comes last). The resident saves it as `subtitles get` does. `cargo_subtitles` takes the actions `search`, `get` and `best`
- `cargoctl players`, `players commands`, `player <screen-name-or-id> <action>`, `handoff <from> <to>`, `wake <screen-name-or-id>`: inspect screens, control playback (`play ITEM [S E] [AT]` using a Library ID, IMDb ID, typed TMDB key, or title name, defaulting to next unwatched episode or resume point and returning candidates when multiple match; plus `pause`, `resume`, `seek`, `skip`, `subtitle`, `off`, `audio`, `next`, `stop`, `volume up|down`, `mute`, `unmute`, `sleep`, and `use-subtitle <code>`, which makes the screen save an OpenSubtitles language code such as `en` or `pt-br` as its subtitle choice and open the title again at the same position, for example after `subtitles get`), view command receipts, and wake Apple TVs
- `cargoctl pairing`, `pairing approve <code>`, `pairing deny <code>`, `screens`: manage Apple TV pairing requests and wake links
- `cargoctl theater share|update|revoke|remove` and `theater funnel status|enable|disable`: manage expiring Theater links and Tailscale Funnel

### Settings, direct commands, and logs

- `cargoctl settings`, `settings keys`, `settings set <name> <value>`, `settings secret set|clear <name>`: inspect and change resident settings and Keychain secrets (secrets read from prompt or stdin only)
- `cargoctl refresh`, `command '<json>'`, `local [key]`, `putio files|transfers|events|trash`, `logs [minutes]`

### Examples

```sh
cargoctl status
cargoctl library find "Arrival"
cargoctl watched --since 30d
cargoctl tonight --minutes 110 --mood thoughtful
cargoctl discover --kind movie --source chart:top250 --min-rating 8
cargoctl get tmdb:movie:1064213 --confirm
cargoctl youtube search "Blender Open Movie"
cargoctl player "Living Room" play "Severance"
cargoctl handoff "Living Room" "iPhone"
cargoctl settings set cleanup.wait-days 14
pbpaste | cargoctl youtube key set
```

## MCP server (`cargo-mcp`)

`cargo-mcp` exposes Cargo's local CLI capabilities to local MCP clients (such as Claude Desktop, Claude Code, or other stdio MCP hosts) over newline-delimited JSON-RPC. Each tool maps directly to `cargoctl` through the same shared implementation.

For safety, `cargo_settings` cannot read or change Keychain secrets (use `cargoctl settings secret` in a terminal), and `cargo_paired_devices` lists paired devices without revoking them (use `cargoctl devices revoke`). `cargo_extensions` lists, refreshes and adds an extension without a token on this Mac only. It also opens a destination (`destination`), reads a catalog (`catalog`), reads video sources (`video_feed`, `video_search`, `video_channel`), lists the options of a title action (`options`) and runs one (`run`). It cannot set a token or remove an extension (use `cargoctl extensions add <url> --token` and `cargoctl extensions remove`).

Configure your MCP client to run `~/.local/bin/cargo-mcp`:

```json
{
  "mcpServers": {
    "cargo": {
      "command": "/Users/you/.local/bin/cargo-mcp"
    }
  }
}
```

Available tools:

- **Status, activity, and curation:** `cargo_status`, `cargo_list`, `cargo_state`, `cargo_activity`, `cargo_digest`, `cargo_tonight`
- **Discover, metadata, and Watchlist:** `cargo_discover`, `cargo_discover_destinations`, `cargo_discover_destination`, `cargo_discover_streamers`, `cargo_discover_networks`, `cargo_discover_views`, `cargo_discover_recommendations`, `cargo_discover_lookup`, `cargo_imdb_lite_title`, `cargo_imdb_lite_season`, `cargo_imdb_lite_search`, `cargo_imdb_lite_companies`, `cargo_imdb_lite_genres`, `cargo_imdb_lite_recent`, `cargo_imdb_lite_trending`, `cargo_imdb_lite_people`, `cargo_imdb_lite_bookmarks`, `cargo_title_state`, `cargo_title_trivia`, `cargo_title_connections`, `cargo_not_interested`, `cargo_history`, `cargo_watched`, `cargo_viewing_entry`, `cargo_diary`, `cargo_list_import`
- **My services:** `cargo_services`, `cargo_availability`, `cargo_watchlist_services`
- **YouTube:** `cargo_youtube_status`, `cargo_youtube_search`, `cargo_youtube_video`, `cargo_youtube_channel`, `cargo_youtube_discover`, `cargo_youtube_feedback`, `cargo_youtube_seeds`, `cargo_youtube_seed_add`, `cargo_youtube_seed_remove`, `cargo_youtube_play`, `cargo_youtube_get`, `cargo_youtube_jobs`, `cargo_youtube_follow`, `cargo_youtube_unfollow`, `cargo_youtube_following`
- **Library and clean-up:** `cargo_library`, `cargo_shelves`, `cargo_disk`, `cargo_cleanup`, `cargo_health`, `cargo_trash`
- **Acquisition, Following, and Calendar:** `cargo_get`, `cargo_search_releases`, `cargo_send_release`, `cargo_transfer`, `cargo_inbox`, `cargo_subscriptions`, `cargo_ledger`, `cargo_calendar`
- **Extensions:** `cargo_extensions`, `cargo_jobs`
- **Playback, screens, and pairing:** `cargo_streams`, `cargo_playback`, `cargo_markers`, `cargo_subtitles`, `cargo_players`, `cargo_player_commands`, `cargo_player`, `cargo_handoff`, `cargo_pairing`, `cargo_paired_devices`, `cargo_screens`, `cargo_wake`, `cargo_sleep`
- **Theater:** `cargo_theater`
- **Settings, direct commands, and logs:** `cargo_settings`, `cargo_refresh`, `cargo_command`, `cargo_local`, `cargo_putio`, `cargo_logs`

For standalone terminal lookups without launching Cargo, see the [IMDb Lite tool](../imdb-lite/README.md).
