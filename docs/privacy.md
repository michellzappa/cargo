# Privacy and troubleshooting

Last updated: 2027-01-01

## Privacy policy

### Overview

Cargo is a local-first movie, TV, and YouTube library for Mac, iPhone, and Apple TV. One Mac runs Cargo as the resident and stores your media index, play history, and settings locally. Cargo connects only to the external services you turn on and to your own paired devices. It runs no developer servers and sends nothing to the developer.

### Data collection

Cargo includes no analytics, crash reporting, tracking, or advertising SDKs. The developer receives no data from the app.

### Network connections

Cargo connects only to the services you configure in Settings or pass directly to an action:

- **TMDB (`api.themoviedb.org` and `image.tmdb.org`), if you add an API key:** Cargo sends title names, years, IDs, and your resident region to fetch posters, backdrops, cast, episode lists, Discover feeds, digital release dates, and regional streaming availability.
- **OMDb (`omdbapi.com`), if you add an API key:** Cargo sends IMDb IDs to fetch IMDb, Rotten Tomatoes, and Metacritic ratings.
- **OpenSubtitles (`api.opensubtitles.com`), if you add an account and API key:** Cargo signs in and, for each video it searches subtitles for, sends the subtitle language, a file hash and byte size, and (if needed) the filename.
- **YouTube (`googleapis.com`, `youtube.com` RSS/video URLs via `yt-dlp`), if you add a YouTube Data API v3 key:** Cargo uses only your Google Cloud API key and public RSS feeds (`youtube.com/feeds/videos.xml`). It never signs into a Google account and never reads or passes browser cookies to `yt-dlp`. Your YouTube Discover mix and watch signals stay on your resident Mac.
- **SponsorBlock (`sponsor.ajay.app`), if enabled (on by default when YouTube is active):** Cargo sends only the first 4 characters of a hash of the YouTube video ID so the service never sees which exact video you watch. You can turn this off in **Settings → Accounts and sources → YouTube**.
- **Open-Meteo (`api.open-meteo.com`), on Apple TV while the background is Moving:** With your permission, Cargo reads the location of the Apple TV, rounds it to about 10 km, keeps it on the Apple TV and sends it to Open-Meteo every 30 minutes to get the current weather. Nothing else reads it, and the resident Mac never gets it. Without permission Cargo asks for the weather in Amsterdam. Turn it off with **Settings → This Apple TV → Background → Plain**.
- **TheIntroDB.org and IntroDB.app:** When playback starts on a movie or episode, Cargo checks these services by TMDB or IMDb ID (plus season and episode) for intro, recap, credits, and preview timestamps, and caches answers locally for 30 days.
- **IMDb (`imdb.com` and `api.graphql.imdb.com`):** The resident loads IMDb trivia and movie connections through a local hidden web view, when you open a title page and ahead of time for titles in your Library and Watchlists. It sends no personal data. If you configure a public IMDb watchlist URL, Cargo reads that public list as read-only intake. For a title page, the resident asks IMDb for the votes by score and Parents Guide severity levels. The request contains the IMDb ID of the title, and the answer is cached for 7 days.
- **Wikidata (`query.wikidata.org`):** For a title page, the resident asks whether the title passes the Bechdel test and which major awards it has won. The request contains the IMDb ID of the title, and the answer is cached for 30 days.
- **Film lists (`query.wikidata.org`, `letterboxd.com`, `api.graphql.imdb.com`):** Once a week the resident reads the Criterion Collection numbers from Wikidata, the official Letterboxd Top 500 list and its film pages, and the IMDb Top 250. The requests are for public lists and contain nothing about your Library. With a TMDB key, Cargo looks up each film on the lists on TMDB.
- **Put.io (`api.put.io`), if you connect Put.io:** You sign in through Put.io in your browser (`cargo://oauth/callback`). Cargo reads your account, transfers, and files, submits transfers you request, downloads finished videos, and deletes verified copies if you turn on automatic remote cleanup.
- **Chill (`api.chill.institute`), if you add a token:** Cargo sends release searches and reads movie charts. When you send a release to Put.io, Cargo sends that choice through Chill.
- **Import from Link:** When you submit a web link, the resident fetches that public `http` or `https` page directly (up to 2 MB, 20-second timeout; localhost and private network addresses are blocked). On iPhone, the Safari Share extension can send main page content (`pageHTML`, up to 150 KB) to the resident. Extraction uses JSON-LD or Apple's on-device language model on your Mac.
- **Paired screens (local network or Tailscale):** By default the resident Control API listens only on loopback (`127.0.0.1:39817`). When you enable **Local network**, each paired iPhone and Apple TV uses its own per-device bearer token (stored as a hash on the resident). Only a per-device token or the local CLI token can approve or deny Apple TV pairing requests (the legacy shared token cannot). Local paths on your drive, security-scoped bookmarks, and provider keys never leave the resident Mac in remote snapshots or commands. Local video shelf thumbnail routes (`/v1/library/thumbnails/<hmac>.jpg`) use an HMAC-SHA1 capability URL so images render without exposing file paths or API tokens.
- **Calendar feed:** When enabled, the `/v1/calendar` feed URL uses its own revocable read-only token, separate from device tokens. Anyone with the URL can read the titles on that calendar; rotate or turn off the feed anytime in **Settings → Devices**.
- **Theater (`39818`), if you turn on Theater links:** Theater runs on an isolated HTTP server. Exposing it via Tailscale Funnel (on port `443`) or your own reverse proxy makes only `/watch` links accessible without exposing the Control API (`39817`). To enforce unique viewer caps, Cargo stores a one-way salted hash per share link, never raw visitor IP addresses.

The resident asks TMDB, OMDb, IMDb and Wikidata about titles in your Library, Cargo saves and Watchlists ahead of time, a few at a time, so their pages open at once.

### Local storage and credentials

- **macOS Keychain (`app.cargo.Cargo`):** Stores your Put.io access token, Chill token, YouTube Data API v3 key, TMDB API key, OMDb API key, OpenSubtitles password, resident shared API token, local CLI token, client token, calendar feed token, and Apple TV Companion pairing credentials. Credentials are never written to JSON state files or logs.
- **Apple TV Top Shelf:** The `CargoTVOSTopShelf` extension reads only a local JSON poster cache (`topshelf.json`) written inside the App Group container (`group.app.cargo.CargoTVOS`) and stores credentials in its shared Keychain access group (`$(AppIdentifierPrefix)app.cargo.CargoTVOS.shared`). The Top Shelf extension makes no network calls.
- **Application Support & Caches:** Cargo's library index, settings, history, personal catalog, YouTube Discover signals (`youtube-discover.json`), playback session metrics (`playback-sessions.json`), title page and season cache (deleted 60 days after the last refresh), IMDb trivia cache, IMDb vote histogram cache, Wikidata test results cache, Theater OG poster cache, local video thumbnails (`LocalVideoArt`), and key-frame cache live locally on your resident Mac. Theater MP4 copies and HLS/YouTube playback segments live on your library drive under `<libraryRoot>/.cargo-cache/theater` with no internal-disk fallback (legacy internal Theater caches are removed on startup).
- **Pairing links:** A `cargo://pair` link grants device pairing access to your resident. Share it only with your own trusted devices, and revoke individual devices or rotate tokens in **Settings → Devices** if exposed (after rotating the shared token, check Paired devices and revoke any unfamiliar device).

### Contact

If you have questions about privacy or want to report a problem, see the [Cargo support page](https://centaur-labs.io/apps/cargo/support) or open an issue on [GitHub](https://github.com/michellzappa/cargo/issues).

---

## Troubleshooting

### Apple TV cannot find or connect to the Mac

- On the Mac resident, open **Settings → Network and access → Resident API** and make sure **Network** is set to **Local network** (Apple TV cannot discover a resident set to Loopback only).
- Make sure both devices are on the same local network and the macOS firewall allows incoming connections to Cargo on port `39817`.
- Approve the 6-digit code in **Settings → Devices → Pending Screens** or scan the QR code with Cargo on a paired iPhone.

### Apple TV does not wake when I press Play from iPhone or `cargoctl`

- Pair the Apple TV for wake in **Settings → Devices → Apple TV pairing** using the 4-digit PIN shown on the TV.
- Under **Settings → Devices → Screens**, verify the screen maps to the right Apple TV (`Automatic` matches by name, or pick the device explicitly).

### MKV files fail to play, File Health stays empty, or YouTube fails

- Install conversion and YouTube tools on the resident Mac (`brew install ffmpeg yt-dlp deno`).
- Check **Settings → Playback → Conversion tools** (`Found` for FFmpeg and FFprobe) and **Settings → Accounts and sources → YouTube** (**Check Again**).
- If a YouTube download fails with an extractor error, YouTube changed its site format; run `brew upgrade yt-dlp`.
- If YouTube search stops returning results, check whether the daily 10,000-unit Google Cloud quota was reached (resets at midnight Pacific time).

### My external SSD disconnected or Library shows offline

- Reconnect and mount the drive. Cargo skips watched clean-up, pauses downloads, and fails Theater copy or HLS/YouTube playback steps cleanly (without falling back to the internal disk) when the library folder is unavailable.
- If macOS lost folder permission or a bookmark became stale, re-select the folder under **Settings → Library → Library folder**.

### Import from Link returns a model error on a web page

- Pages that include structured JSON-LD (`ItemList`, `Movie`, `TVSeries`) extract on macOS 14 and later.
- Pages without JSON-LD use Apple's on-device language model, which requires **macOS 26** with **Apple Intelligence** enabled on the resident Mac.

### A paired device was lost or replaced

- Revoke its access immediately under **Settings → Devices → Paired devices** (or run `cargoctl devices revoke <id>`). Its token stops working at once and active playback sessions close, while all other devices remain connected.

### Put.io quota looks full even though Cargo cleaned up downloads

- Files deleted manually on Put.io (or moved to Put.io's Trash) still count against your Put.io storage quota until emptied. Open **Settings → Accounts and sources** and click **Empty Trash…**.

### macOS asks for Keychain permission every time I rebuild Cargo

- Keep the Apple Development signing identity and install path stable (`~/Applications/Cargo.app` via `./scripts/build-app.sh`). Ad-hoc signatures change identity on every build and lose Keychain and folder permissions. See [Build from source](building.md).

### Inspect live status, playback health, and logs

Run these on the resident Mac to diagnose issues:

```sh
cargoctl status
cargoctl streams
cargoctl youtube status
cargoctl playback errors
cargoctl logs 60
```
