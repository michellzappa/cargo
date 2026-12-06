# Cargo

Cargo is a movie and TV library for Mac, iPhone and Apple TV. Find a title, fetch it through Put.io, keep it on an SSD at home, and watch it on any of your screens.

One Mac holds the library. Cargo calls it the **resident**. It downloads, organizes and streams the files. The other devices pair with it over your home network or Tailscale:

- **Mac** runs Cargo and holds every setting.
- **iPhone** is the remote and the place to curate: Discover, the Watchlist, title pages, Now Playing, and Import from Link from the Share sheet.
- **Apple TV** is for watching: Home rows, Library, Search, Get, and the player.

[FEATURES.md](FEATURES.md) lists every feature and its state on the Mac, iPhone, Apple TV and `cargoctl`.

## What you can do

- **Discover.** Pick Movies or TV, then a source: Trending, New, Top rated, a chart (IMDb MovieMeter, IMDb Top 250, Rotten Tomatoes, Trakt, YTS), or a streaming service such as Netflix. Filter by genre, year and rating. Search titles, people and production companies. Discover hides titles you have watched or marked Not Interested.
- **Watchlist.** Save titles in Cargo, or import an IMDb watchlist or a list from any web page. A title page shows credits, seasons, ratings from TMDB, IMDb, Rotten Tomatoes and Metacritic, and where it streams.
- **Get.** One button on every title page, on every device. It searches Chill for releases, sends the one you pick to Put.io, and follows it through Transfers and the Inbox until it lands in the Library. Then the button turns into **Play**.
- **Library.** Movies, TV Shows and your own shelves, such as Documentaries. A shelf can take new files by genre. Play on this device or on an Apple TV, with subtitles and resume from where you stopped on any screen.
- **Clean-up.** When you finish a title, Cargo can move it to the Trash after a wait you set. Titles leave only after a Leaving Soon notice, and **Keep Forever** holds a title on the SSD.
- **Following.** Follow a series or a feed. See upcoming episodes and track each release in the episode ledger.
- **My services.** Tell Cargo which streaming services you have. Title pages show where a title streams, and the Watchlist marks the titles on your services.
- **Theater.** Share an expiring link to one title from your library. It plays in a browser.
- **Diagnostics.** See each stream, the device that plays it, its bitrate, and how much CPU Cargo uses.

## On Apple TV

Home shows Continue Watching, Recently Added, Leaving Soon and your shelves. Discover and Search find titles you do not have yet: **Get** lists the releases, sends one to Put.io, and shows its progress. Playback uses the system player, with resume, subtitles and audio tracks. Each title page has one main button (Play, Resume or Get) and a More menu with the same actions as the iPhone and the Mac.

When Cargo sits in the top row of the Home Screen, the Top Shelf shows what you are watching and what is new. Select a poster to open the title, or press play to start it.

To pair, open Cargo on the Apple TV and scan the code with Cargo on your iPhone, or enter the code on the Mac. The resident can wake the Apple TV and start a title on it from the iPhone or from `cargoctl`.

## Set up Cargo

1. On a Mac with macOS 14 or later, open Cargo and choose a library folder in **Settings → Library**.
2. Add a TMDB API key in **Settings → Library** for Discover and title details. An OMDb key there adds IMDb, Rotten Tomatoes and Metacritic ratings.
3. Connect Put.io and add a Chill token in **Settings → Sources**. **Settings → Automation** chooses which transfer and import steps run by themselves.
4. To pair an iPhone or another Mac, choose **Settings → Devices → Copy pairing link** and open the link on that device. The iPhone app needs iOS 26, the Apple TV app tvOS 26.

An IMDb watchlist URL (**Settings → Sources**) and an OpenSubtitles account (**Settings → Playback**) are optional. FFmpeg on the resident lets Cargo play formats such as MKV on iPhone, Apple TV and Theater.

A pairing link holds a credential for the resident. Share it only with your own devices.

## From release to library

Open a title and select **Get**. After you confirm a release with **Send to Put.io**, you can follow it in Transfers. Cargo downloads completed videos to the library’s staging folder, `_Inbox`. Inbox shows the proposed destination and lets you organize files that need a decision.

Cargo can organize identified files into paths such as these.

```text
Movies/Movie Title (2026).mkv
TV Shows/Series Title (2026)/Season 01/Series Title (2026) - S01E02.mkv
```

When automatic cleanup is enabled, Cargo checks the local copy before moving the Put.io original to trash. It checks the file size and video header, and checks CRC32 when Put.io supplies it.

## Build from source

Build on a Mac with Xcode and XcodeGen. Check out [EasySubsKit](https://github.com/michellzappa/easysubs) as a sibling directory named `easysubs`. XcodeGen reads [project.yml](project.yml), which pins HouseKit and points to the local packages.

```sh
xcodegen generate
swift test --package-path Packages/CargoRemoteKit
xcodebuild test -project Cargo.xcodeproj -scheme Cargo -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Cargo.xcodeproj -scheme CargoIOS -sdk iphonesimulator -derivedDataPath build/DerivedDataIOS CODE_SIGNING_ALLOWED=NO
```

The `CargoTVOS` scheme builds the Apple TV client. It needs tvOS 26: install the tvOS component in Xcode and choose an Apple TV simulator or a device paired with Xcode. The title page reads backdrop, runtime and genres from the resident title endpoint (`v1/imdb-lite/title`), so the Library snapshot does not change.

### Apple TV Top Shelf

The Top Shelf shows one row of up to 20 posters: titles playing or paused on any Cargo screen, then Continue Watching, then Recently Added. It uses `cargo://title?id=` and `cargo://play?id=` links.

The `CargoTVOS` app writes the poster list (`topshelf.json`) into the App Group container `group.app.cargo.CargoTVOS` each time its snapshot refreshes. It then asks tvOS to reload the Top Shelf. The `CargoTVOSTopShelf` extension reads only that file. It makes no network call and holds no token. With an empty cache, tvOS shows the static Top Shelf image. A signed device build needs the App Groups capability on both App IDs (`app.cargo.CargoTVOS` and `app.cargo.CargoTVOS.TopShelf`). Automatic signing registers it. The app still keeps the resident credentials in the shared Keychain group (`$(AppIdentifierPrefix)app.cargo.CargoTVOS.shared`).

For a signed Mac install at `~/Applications/Cargo.app`, set your Apple Development team in `project.yml` and run `./scripts/build-app.sh`. Keep the signing identity and install path stable so the app retains its Keychain and folder permissions. The script also installs `cargoctl` and `cargo-mcp` to `~/.local/bin`.

See [AGENTS.md](AGENTS.md) for development and release instructions and [CHANGELOG.md](CHANGELOG.md) for version history.

## CLI and developer interface

Run these commands against the resident. `cargoctl help` lists the full command set.

```sh
cargoctl status
cargoctl library
cargoctl subscriptions
cargoctl discover --kind tv --source streamer:8
cargoctl discover --kind movie --source chart:top250 --min-rating 8
cargoctl discover streamers --kind movie
cargoctl discover networks
cargoctl discover --kind tv --source network:4
cargoctl imdb-lite search "The Matrix" --type movie
cargoctl imdb-lite season 125935 1
cargoctl list-import extract https://example.com/best-films-of-2026
cargoctl list-import confirm https://example.com/best-films-of-2026 tmdb:movie:1064213
cargoctl players
cargoctl player "Living Room" play movie:Arrival-2016 1:12:04
cargoctl player "Living Room" pause
cargoctl screens
cargoctl streams
cargoctl wake "Living Room"
cargoctl transfer clean
cargoctl send-release "magnet:?xt=urn:btih:..." --watchlist tt0133093
cargoctl inbox organize <id>
cargoctl settings set cleanup.wait-days 14
pbpaste | cargoctl settings secret set chill-token
```

`cargoctl settings` shows every resident setting and, for each token, key and password, only `set` or `not set`. `cargoctl settings keys` lists the names and the values each takes. A secret comes from a hidden prompt or from stdin, never from an argument. `cargo-mcp` offers `cargo_settings`, which reads and changes settings but cannot read or change a secret.

`cargoctl players` lists the player state of each connected screen. `cargoctl player <screen-name-or-id> <command>` sends one command: `play ITEM [S E] [AT]`, `pause`, `resume`, `seek S`, `skip S`, `subtitle ID`, `off`, `audio ID`, `next` or `stop`. A screen that does not take the command within 60 seconds drops it. `cargo-mcp` offers both as `cargo_players` and `cargo_player`.

The resident remembers every Apple TV screen that registered with it. `cargoctl screens` lists them with their online state and the Apple TV that wakes each. A `play` command for an offline or suspended screen is accepted when an Apple TV is linked: the resident wakes that Apple TV, opens Cargo (`app.cargo.CargoTVOS`) over Companion, and the screen takes the queued command. Pair the Apple TV in Settings > Apple TV. The link matches the screen name to the Apple TV name by default. Settings > Apple TV > Screens lets you pick another Apple TV or none. `cargoctl wake <screen>` wakes a screen on request. `cargo-mcp` offers `cargo_screens` and `cargo_wake`. Other commands to an offline screen still fail.

`cargoctl list-import extract <url>` fetches a page (http or https, public hosts, 2 MB, 20 seconds), reads the titles and matches them to TMDB. Cargo reads JSON-LD `ItemList`, `Movie` and `TVSeries` data first. A page without it goes to Apple's on-device model in 2,500-character chunks. The model needs macOS 26 and Apple Intelligence. Without it, extract returns an error. The command changes nothing. `cargoctl list-import confirm <url> <typed TMDB key>...` adds the chosen titles from that review to Cargo's own watchlist, with the source URL, source name, import date and blurb stored on the bookmark. Confirm within 30 minutes of extract. The paired API serves both steps at `POST /v1/list-import/extract` and `/v1/list-import/confirm`. `cargo-mcp` offers `cargo_list_import`.

Cargo reads only page content. It drops scripts, styles, navigation, hidden elements, ad slots, cookie and sign-in overlays, error boxes and lines that are script errors or identifiers. When a page has `<main>` or `<article>`, only that part counts. The review ticks a match only when it is sure: an exact title from JSON-LD, or a title and year that agree for a title the model read. When the read finds a sign-in page, no list, or mostly lines that match nothing, the review says so in a notice and ticks nothing. Nothing is added before you confirm.

The iPhone Share extension captures the page in Safari (`Resources/CargoIOSShare/CargoShareCapture.js`) and sends it with the link as `pageHTML` (150 KB at most), so a list you see signed in imports without a sign-in on the Mac. A client can send a `progressID` with extract and ask `POST /v1/list-import/progress` for the milestone (loading, finding titles part by part, matching) while it waits. `POST /v1/list-import/cancel` stops the read at its next milestone. A finished review marks a partial list: a page longer than Cargo reads, or parts the model could not read.

`cargoctl discover` runs the same query as the Discover page. `cargo-mcp` exposes Cargo commands to local MCP clients over stdio, including `cargo_discover`, `cargo_discover_streamers` and `cargo_discover_networks`. Configure the client to run `~/.local/bin/cargo-mcp`. The [standalone IMDb Lite tool](imdb-lite/README.md) provides title search and metadata from the terminal.

The AppKit resident and the SwiftUI iPhone and Apple TV apps share remote models and a typed HTTP client in [CargoRemoteKit](Packages/CargoRemoteKit). The resident API listens on loopback by default at `127.0.0.1:39817`. Paired clients use bearer authentication. Private movie streams use a short-lived URL for the selected movie. The resident keeps its provider credentials in Keychain.

- [Mac app and resident](Sources/Cargo)
- [iPhone app](Sources/CargoIOS)
- [Apple TV app](Sources/CargoTVOS)
- [Shared UI and presentation logic](Sources/CargoShared)

## License

[MIT](LICENSE)
