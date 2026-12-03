# Cargo

Cargo is a movie and TV library app for Mac and iPhone. Use it to find titles, keep a watchlist, organize your files, and watch movies from your library. The Mac that holds the library is the **resident**. A paired iPhone or second Mac can browse the same library and control transfers.

## What you can do

- **Discover.** Switch between Movies and TV, then pick one source: Trending, New, Top rated, a Chill movie chart (IMDb MovieMeter, IMDb Top 250, Rotten Tomatoes, Trakt, YTS), or a streamer such as Netflix or Disney+. Narrow the list with genre, year, minimum rating, and by hiding titles already in Library or on the Watchlist. Removable chips show the active source and filters. Search titles inside the chosen kind, or search people and production companies. Switch between posters and a list with short synopses and library status.
- **Watchlist.** Save titles in Cargo and browse an imported IMDb watchlist. Open a title to see credits, seasons and episodes, and available ratings from TMDB, IMDb, Rotten Tomatoes, and Metacritic.
- **Library.** Browse the movies and series on your resident Mac. Press **Play** to watch on this device or on an Apple TV that runs Cargo. On iPhone and iPad, you can choose subtitles and resume from a position saved on the resident.
- **Subscriptions.** Follow series and feeds. See upcoming episodes and track releases through the episode ledger.
- **Pipeline.** Use **Get** on any title (a window on Mac, an action on the title on iPhone and Apple TV) to search Chill, send a selected release to Put.io, and follow it through Transfers, Files, and Inbox. Cargo can resume downloads, identify and organize video files, and fetch subtitles.
- **Theater and History.** Create an expiring screening link from the library. Use History to review viewing entries and transfer or sync activity.

The Mac sidebar groups these pages under **Catalog** and **Pipeline**. On iPhone, **Discover**, **Watchlist**, and **Library** have their own tabs. The remaining pages and Settings are under **More**.

## Set up Cargo

1. On a Mac running macOS 14 or later, open Cargo and choose a library folder in **Settings → Library**. Cargo keeps access to that folder with a macOS bookmark.
2. Add a TMDB API key in **Settings → Library** for Discover and title metadata. Add an OMDb API key there if you want additional ratings when available.
3. Connect Put.io in **Settings → Sources** if you use transfers. Add a Chill token in **Settings → Sources** for release search. Use **Settings → Automation** to choose which transfer and import steps Cargo runs for you.
4. To pair a device, select **Settings → Devices → Copy pairing link** on the resident. Open that link on the other Mac or iPhone, or paste it into Cargo’s connection screen. Use your trusted local network or a Tailscale connection. The iPhone and iPad app requires iOS 26 or later.

An IMDb watchlist URL (**Settings → Sources**) and an OpenSubtitles account (**Settings → Playback**) are optional. To wake an Apple TV, pair the Apple TV in **Settings → Devices** on the resident. FFmpeg and FFprobe on the resident let Cargo convert library formats such as MKV for iPhone playback and Theater.

A pairing link includes a credential for the resident. Share it only with trusted devices.

On iPhone, open a movie’s Library title card or choose an episode in a show you have in Library. Select **Play**. If an Apple TV screen is available, choose **This iPhone**, **This iPad** or the screen. After you stop partway through, **Play** offers **Resume** at the saved position and **Start from Beginning**.

## From release to library

Open a title and select **Search Releases**. After you confirm a release with **Send to Put.io**, you can follow it in Transfers. Cargo downloads completed videos to the library’s staging folder, `_Inbox`. Inbox shows the proposed destination and lets you organize files that need a decision.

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

The `CargoTVOS` scheme builds the Apple TV client. It needs tvOS 26. Install the tvOS component in Xcode and choose an Apple TV simulator or a device paired with Xcode. On first launch, scan the pairing code with Cargo on your iPhone, or enter the code on the Mac. The TV app has Home (Continue Watching, Recently Added, Movies, TV Shows), Discover, Library, Search and Settings, title pages with a backdrop and a row of episode stills, and the system player for movies and episodes. Discover and Search list titles you do not have. Their title page has a **Get** button: it lists the Chill releases (best first), sends the one you pick to Put.io, shows the stage, and turns into **Play** when the title is in the Library. The title page reads backdrop, runtime and genres from the resident title endpoint (`v1/imdb-lite/title`), so the Library snapshot does not change.

### Apple TV Top Shelf

When Cargo sits in the top row of the Apple TV Home Screen, the Top Shelf shows one row of vertical posters (up to 20 titles). Order: titles playing or paused on any Cargo screen, then Continue Watching (with a progress bar), then Recently Added (newest 12). Each title shows once. Select a poster to open the title in Cargo. Press play on it to start playback with the normal resume rule. These actions use `cargo://title?id=` and `cargo://play?id=` links.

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
cargoctl imdb-lite search "The Matrix" --type movie
cargoctl imdb-lite season 125935 1
cargoctl list-import extract https://example.com/best-films-of-2026
cargoctl list-import confirm https://example.com/best-films-of-2026 tmdb:movie:1064213
cargoctl players
cargoctl player "Living Room" play movie:Arrival-2016 1:12:04
cargoctl player "Living Room" pause
cargoctl screens
cargoctl wake "Living Room"
```

`cargoctl players` lists the player state of each connected screen. `cargoctl player <screen-name-or-id> <command>` sends one command: `play ITEM [S E] [AT]`, `pause`, `resume`, `seek S`, `skip S`, `subtitle ID`, `off`, `audio ID`, `next` or `stop`. A screen that does not take the command within 60 seconds drops it. `cargo-mcp` offers both as `cargo_players` and `cargo_player`.

The resident remembers every Apple TV screen that registered with it. `cargoctl screens` lists them with their online state and the Apple TV that wakes each. A `play` command for an offline or suspended screen is accepted when an Apple TV is linked: the resident wakes that Apple TV, opens Cargo (`app.cargo.CargoTVOS`) over Companion, and the screen takes the queued command. Pair the Apple TV in Settings > Apple TV. The link matches the screen name to the Apple TV name by default. Settings > Apple TV > Screens lets you pick another Apple TV or none. `cargoctl wake <screen>` wakes a screen on request. `cargo-mcp` offers `cargo_screens` and `cargo_wake`. Other commands to an offline screen still fail.

`cargoctl list-import extract <url>` fetches a page (http or https, public hosts, 2 MB, 20 seconds), reads the titles and matches them to TMDB. Cargo reads JSON-LD `ItemList`, `Movie` and `TVSeries` data first. A page without it goes to Apple's on-device model in 2,500-character chunks. The model needs macOS 26 and Apple Intelligence. Without it, extract returns an error. The command changes nothing. `cargoctl list-import confirm <url> <typed TMDB key>...` adds the chosen titles from that review to Cargo's own watchlist, with the source URL, source name, import date and blurb stored on the bookmark. Confirm within 30 minutes of extract. The paired API serves both steps at `POST /v1/list-import/extract` and `/v1/list-import/confirm`. `cargo-mcp` offers `cargo_list_import`.

`cargoctl discover` runs the same query as the Discover page. `cargo-mcp` exposes Cargo commands to local MCP clients over stdio, including `cargo_discover` and `cargo_discover_streamers`. Configure the client to run `~/.local/bin/cargo-mcp`. The [standalone IMDb Lite tool](imdb-lite/README.md) provides title search and metadata from the terminal.

The AppKit resident and SwiftUI iPhone app share remote models and a typed HTTP client in [CargoRemoteKit](Packages/CargoRemoteKit). The resident API listens on loopback by default at `127.0.0.1:39817`. Paired clients use bearer authentication. Private movie streams use a short-lived URL for the selected movie. The resident keeps its provider credentials in Keychain.

- [Mac app and resident](Sources/Cargo)
- [iPhone app](Sources/CargoIOS)
- [Shared UI and presentation logic](Sources/CargoShared)

## License

[MIT](LICENSE)
