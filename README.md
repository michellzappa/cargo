# Cargo

Cargo is a local-first movie, TV, and YouTube library for Mac, iPhone, and Apple TV. Organize your own media folder on a Mac drive, browse Discover and your Watchlist, track where titles stream, follow YouTube channels or watch **Play now**, share expiring browser screenings with Theater, and optionally connect Put.io and Chill to bring new files home.

One Mac acts as the **resident**. It holds the library drive, Keychain credentials, conversion and download tools, and local server. Your other devices pair with it over your local network or Tailscale, with per-device tokens and no Cargo cloud account:

- **Mac** runs Cargo, manages your library and shelves, and holds every resident setting.
- **iPhone** is the remote and curation companion: Discover (Movies, TV, YouTube), Watchlist, Import from Link and Safari Share extension, title and video pages, Now Playing (defaulting to an open Apple TV), Handoff, and mobile playback.
- **Apple TV** is for watching: instant Home rows (Continue Watching, Recently Added, Leaving Soon, `For You` YouTube row, shelves with folder browsing and video shelf sections), Library, Search, Get, Play now, trailers, system player with Skip Intro and SponsorBlock, and Top Shelf.
- **`cargoctl` and `cargo-mcp`** expose Cargo's capabilities to scripts and AI clients.

See [michellzappa.com/cargo](https://www.michellzappa.com/cargo) (hosted at [centaur-labs.io/apps/cargo](https://centaur-labs.io/apps/cargo)) for the overview, and [FEATURES.md](FEATURES.md) for the exact status of every feature across all four surfaces.

## What you can do

- **Organize your library and shelves.** Point Cargo at an existing media folder or SSD without rearranging existing files. Route new imports into `Movies`, `TV Shows`, or custom **shelves** with their own icons, sort orders, `Show in All and Home` visibility, and `Keep Titles` clean-up exemption. Monitor disk usage, growth forecasts, background **File Health** checks (`ffprobe`), and background MKV key-frame pre-scans.
- **Discover and Search.** Browse Movies and TV across Trending, New, Top Rated, genres, regional streaming services, UK/BR/US TV networks, production companies, people, and movie charts (`IMDb MovieMeter`, `IMDb Top 250`, `Rotten Tomatoes`, `Trakt`, `YTS` on Mac, iPhone, and CLI; `IMDb Top 250`, services, and networks on Apple TV). Discover hides watched and Not Interested titles by default.
- **YouTube.** Search YouTube, browse Cargo's private on-resident **YouTube Discover** mix (`For You`, `New from Following`, `Because you watched`, `Trending`, `Picked for You` with seeds), stream videos and live streams with **Play now** (on Mac, iPhone, and Apple TV), download MP4s with captions to the `YouTube` shelf, **Follow** channels, and skip sponsor segments with **SponsorBlock** on iPhone and Apple TV.
- **Watchlist, Trivia, and Import from Link.** Keep a Cargo Watchlist, sync a read-only IMDb watchlist as intake (with local **Dismiss**), inspect IMDb trivia on title pages, or import titles straight from any public web article or Safari page using JSON-LD or Apple's on-device model.
- **My services.** Pick the streaming services you have in your region to highlight availability chips on title pages and group your Watchlist by where titles stream.
- **Play, Skip Intro, Resume, and Handoff.** Watch on iPhone and Apple TV with cross-screen resume, **Skip Intro and Skip Credits** (`TheIntroDB.org` / `IntroDB.app` / chapters), subtitle and audio track selection, sleep timer, FFmpeg remux/transcode for MKV files, remote control, Handoff between screens, and wake-on-play for paired Apple TVs. (Mac opens local files in your default video app and plays YouTube **Play now** streams in a player window.)
- **Theater and Calendar feed.** Create expiring, view-capped browser links to a single movie, episode, or folder over Tailscale Funnel or your own proxy, and subscribe in Apple Calendar for followed episodes and Watchlist digital releases.
- **Optional Put.io and Chill acquisition.** Use **Get** on any title page to pick a Chill release, send it to Put.io, follow it through Transfers and resumable `_Inbox` downloads with size, container-header, and CRC32 verification, organize with automatic EasySubs subtitles, or **Follow** TV series and RSS/Atom feeds.
- **Clean-up.** Automatically move finished titles to Trash after a configurable wait, with a 7-day **Leaving Soon** notice and **Keep Forever** protection. Viewing history stays intact after media leaves the SSD.

## Documentation

| Guide | What it covers |
|---|---|
| [How Cargo works](docs/how-it-works.md) | Resident and screens topology, three network layers, media pipeline, surface jobs, rules, and glossary |
| [Setup](docs/setup.md) | Core Mac setup, per-device pairing, Apple TV wake, Calendar feed, YouTube, Skip Intro, and optional services |
| [Library and automation](docs/library-and-automation.md) | Naming rules, shelves, local video shelves, `_Inbox` verification, automation toggles, clean-up, File Health, and disk forecast |
| [Discover, watching and Theater](docs/discover-and-watching.md) | Discover, YouTube Discover, title pages, Import from Link, My services, Skip Intro, SponsorBlock, Handoff, Top Shelf, Theater, and Diagnostics |
| [CLI and MCP](docs/cli-and-mcp.md) | `cargoctl` command reference and configuring `cargo-mcp` (76 MCP tools) |
| [Privacy and troubleshooting](docs/privacy.md) | Network connections, Keychain boundaries, revoking devices, and common fixes |
| [Features by surface](FEATURES.md) | Every feature and its state on Mac, iPhone, Apple TV, `cargoctl`, and `cargo-mcp` |
| [Build from source](docs/building.md) | XcodeGen, EasySubsKit, `scripts/verify`, Top Shelf App Groups, and signed device installs |

## Requirements

- **Mac resident:** macOS 14 or later (macOS 26 with Apple Intelligence for on-device Import from Link extraction on pages without JSON-LD) and a local folder or SSD for media.
- **iPhone app:** iOS 26.
- **Apple TV app:** tvOS 26.
- **Metadata:** A free TMDB v3 API key (optional OMDb key for IMDb/Rotten Tomatoes/Metacritic scores).
- **Optional upgrades:** `ffmpeg`/`ffprobe` (`brew install ffmpeg`) for MKV playback conversion, key-frame pre-scan, File Health, and local video thumbnails; `yt-dlp` and `deno` plus a YouTube Data API v3 key for YouTube; OpenSubtitles account for automatic subtitles; Put.io account + Chill token for **Get** and **Following**; public IMDb watchlist URL; Tailscale for away-from-home access and Theater Funnel.

## Quick setup

1. Open Cargo on your Mac and pick your library folder plus a TMDB v3 API key in **Settings → Library**.
2. Open **Settings → Network and access**, enable **Local network** if pairing other screens, then open **Settings → Devices** and use **Copy pairing link** for iPhone/Mac or approve the 6-digit code from your Apple TV.
3. Install FFmpeg (`brew install ffmpeg`) if your library includes MKV files or you want File Health checks (`brew install yt-dlp deno ffmpeg` for YouTube).
4. Optionally connect YouTube, Put.io, Chill, OpenSubtitles, My services, Calendar feed, and Theater in Settings.

For step-by-step setup and troubleshooting, read [Setup](docs/setup.md).

## Source layout

- [Mac app and resident](Sources/Cargo)
- [iPhone app](Sources/CargoIOS)
- [Apple TV app](Sources/CargoTVOS)
- [Shared UI and presentation logic](Sources/CargoShared)
- [Shared remote models and rules (`CargoRemoteKit`)](Packages/CargoRemoteKit)
- [Standalone IMDb Lite Python CLI](imdb-lite/README.md)

See [AGENTS.md](AGENTS.md) for development conventions, [docs/MILESTONES.md](docs/MILESTONES.md) for active milestones, [BUILD_ISSUES.md](BUILD_ISSUES.md) for open platform notes, and [CHANGELOG.md](CHANGELOG.md) for version history.

## License

[MIT](LICENSE)
