# Setup

You do not have to configure every integration on day one. Start with a Mac folder and a free TMDB key, then add screens, YouTube, or Put.io and Chill as you need them.

## What you need vs what you get

| Piece | Required? | Where to configure | What it unlocks |
|---|---|---|---|
| **Mac + library folder or SSD** | Required | **Settings → Library** | The resident app, local library index, shelves, watched history, disk tracking |
| **TMDB v3 API key** | Required for movie/TV metadata | **Settings → Accounts and sources → TMDB** | Posters, credits, episode counts, Discover, Import from Link matching, genre routing, streaming availability |
| **iPhone (iOS 26) / 2nd Mac** | Optional | **Settings → Devices** and **Network and access** | Curate, Discover, Watchlist, Import from Link, Share sheet, remote control, Handoff, iOS playback |
| **Apple TV (tvOS 26)** | Optional | **Settings → Devices** | Living-room playback with resume, subtitles, Skip Intro and SponsorBlock, Top Shelf, Home rows, Get |
| **Tailscale** | Optional | System Tailscale app + **Devices / Theater** | Connect iPhone, second Mac, or Theater links from outside your home network |
| **FFmpeg and FFprobe** | Optional | `brew install ffmpeg` (**Settings → Playback**) | Stream MKV files on iPhone/Apple TV/Theater, MKV key-frame pre-scan, File Health, local video thumbnails, YouTube |
| **YouTube API key + `yt-dlp` + `deno`** | Optional | **Settings → Accounts and sources → YouTube** + Homebrew | YouTube search, YouTube Discover, video/channel pages, **Play now**, **Get**, channel following, trailers on Apple TV |
| **OMDb API key** | Optional | **Settings → Accounts and sources → Additional ratings** | IMDb, Rotten Tomatoes, and Metacritic rating chips |
| **OpenSubtitles account + key** | Optional | **Settings → Accounts and sources → OpenSubtitles** | Automatic sidecar subtitle downloads after organizing |
| **Put.io account** | Optional | **Settings → Accounts and sources → Put.io** | Transfers, remote file management, downloading to `_Inbox` |
| **Chill token** | Optional | **Settings → Accounts and sources → Chill** | **Get** release search and Discover movie charts |
| **IMDb Watchlist URL** | Optional | **Settings → Accounts and sources → IMDb Watchlist** | Read-only intake sync from a public IMDb watchlist |
| **Calendar feed** | Optional | **Settings → Network and access → Calendar feed** | Apple Calendar subscription for followed episodes and Watchlist movie digital releases |

---

## 1. Core library on Mac

1. **Install and open Cargo** on a Mac running macOS 14 or later. (If you are building from source, see [Build from source](building.md).)
2. **Choose your library folder.** Open **Settings → Library** and pick or drop your media folder under **Library folder**. Cargo treats existing folders on that drive as truth and never reorganizes files already there. Leave **Staging folder** as `_Inbox` unless you prefer another name.
3. **Add a TMDB API key.** In **Settings → Accounts and sources → TMDB**, click **Open TMDB…**, create a free personal API key on TMDB, paste the **v3 API key** (the 32-character hex key, not the longer read access token) and click **Save**. The card tests the key.
4. **Configure shelves (optional).** Under **Shelves**, `Movies` and `TV Shows` are built in (and `YouTube` is added by default). Click `+` to add custom shelves, pick an SF Symbol **Icon**, choose **Takes** (`Movies`, `TV Shows`, `Both`, or local `Video`), pick TMDB genres for automatic routing of new files, and configure **Options** (`Show in All and Home`, `Keep Titles`, and per-shelf sort order).

At this point, Cargo indexes your local drive, enriches titles with posters and episode lists, powers Discover and your Watchlist, and tracks disk usage and forecasts.

---

## 2. Pair your other screens

Your resident Control API listens on loopback (`127.0.0.1:39817`) by default. To pair an iPhone, Apple TV, or second Mac, open **Settings → Network and access** and **Settings → Devices**:

1. In **Settings → Network and access**, under **Resident API**, set **Network** to **Local network** so devices on your LAN or Tailscale can reach port `39817`. Keep your Mac firewall enabled.
2. Each paired iPhone and Apple TV gets its own token, listed under **Paired devices**. You can revoke a single device at any time without disturbing other connected devices (revoking immediately closes its active playback sessions). Only a device paired with its own token, the Mac resident, or `cargoctl` can approve or deny new Apple TV pairing requests; if older iPhones still use the shared token, pair them again and click **Rotate…** on the shared token to retire it. After rotating, check **Paired devices** (`cargoctl devices paired`) and revoke any device you do not recognize.

### Pair an iPhone or second Mac

1. On the resident Mac, open **Settings → Devices → Pair a device** and click **Copy pairing link**. (If Network is still set to Loopback, Cargo switches it to Local network automatically and builds the `cargo://pair` link using your Tailscale MagicDNS name when available, or your Mac's hostname otherwise.)
2. Open that `cargo://pair` link on your iPhone (iOS 26) or second Mac, or paste the full link into the **Resident address** field in Cargo's connection screen.
   An opened link always asks first. The question names the Mac the link points to, and the Mac you are paired with now. **Cancel** keeps the current pairing. An Apple TV that opens a pairing link asks the same question.
3. On a second Mac, you can also click **Find servers** under **Connect to another Cargo** in **Settings → Network and access** to discover reachable Cargo residents on your Tailscale network, then paste a token.

   While a Mac is a client, **Sources**, **Library**, **Automation** and **Playback** in Settings show a line that names the resident. Those settings belong to the resident: change them on that Mac.

> **Warning:** Each pairing link or token belongs to one new device. Share it only with a trusted device of your own.

### Pair an Apple TV

1. Install and open Cargo on an Apple TV running tvOS 26 on the same local network as the resident Mac.
2. The Apple TV shows a 6-digit code and a QR code.
3. Either approve the code on your Mac under **Settings → Devices → Pending Screens**, run `cargoctl pairing approve <code>`, or scan the QR code with Cargo on an iPhone that is already paired with its own device token.
4. Put Cargo in the top row of the Apple TV Home Screen if you want live Continue Watching and Recently Added posters in the Apple TV Top Shelf.

### Wake Apple TV on Play (optional)

If you want `Play` commands from your iPhone, Mac, or `cargoctl` to wake a sleeping Apple TV and open Cargo automatically:

1. On the resident Mac, open **Settings → Devices → Apple TV pairing**.
2. Wait for your Apple TV to appear, pick it, click **Connect**, and enter the 4-digit PIN displayed on your TV.
3. Under **Screens**, check how each known Cargo screen maps to a Companion Apple TV (`Automatic` matches by name).

### Calendar feed (optional)

Under **Settings → Network and access → Calendar feed** (or `cargoctl calendar url`), copy your read-only calendar link and add it in Apple Calendar via **File → New Calendar Subscription…** to see upcoming episodes of followed series and digital releases for Watchlist movies. Use **New link** (`cargoctl calendar rotate`) to replace the URL or **Turn off** (`cargoctl calendar revoke`) to disable it.

---

### Screenshots without real titles (optional)

Turn on **Hide titles and posters** to make a screenshot of Cargo that shows no real title. Each title becomes blocks and each poster becomes a blob. The switch is in Mac Settings under General, in iPhone Settings under This Device (**Hide Titles and Posters**) and in Apple TV Settings (**Titles and Posters**). It changes nothing on the resident, and each screen redraws when you open it. Overview text, search fields and some Discover screens still show real text, so check the picture before you share it.

## 3. Optional upgrades

Add only the pieces you actually use:

- **FFmpeg and FFprobe (recommended for MKV playback, File Health, and YouTube):**
  Install FFmpeg with Homebrew:
  ```sh
  brew install ffmpeg
  ```
  Cargo detects `ffmpeg` and `ffprobe` automatically and shows `Found` in **Settings → Playback → Conversion tools**. Without them, Cargo cannot remux or transcode MKV files, pre-scan MKV key frames, run File Health checks, generate thumbnails for local video shelves, or play/join YouTube videos.
- **YouTube (search, Discover, Play now, downloads, and Apple TV trailers):**
  1. Create a YouTube Data API v3 key in Google Cloud and paste it into **Settings → Accounts and sources → YouTube (optional)** (or run `pbpaste | cargoctl youtube key set`).
  2. Install the tools with Homebrew:
     ```sh
     brew install yt-dlp deno ffmpeg
     ```
  3. Click **Check Again** in **Settings → Accounts and sources** (or run `cargoctl youtube status`) to confirm all three tools are found.
  4. **Skip sponsor segments (SponsorBlock)** is enabled by default in **Settings → Accounts and sources → YouTube**. Manage **YouTube Discover** seeds in Settings on Mac, iPhone, or Apple TV (or via `cargoctl youtube seeds`).
- **Skip Intro and Skip Credits:**
  Cargo checks embedded chapters, `TheIntroDB.org`, and `IntroDB.app` automatically when playback starts. Set **Skip Intro** and **Skip Credits** (`Off`, `Button`, or `Auto`) in **Settings** on each iPhone and Apple TV.
- **OMDb ratings:**
  In **Settings → Accounts and sources → Additional ratings**, click **Open OMDb…**, paste an OMDb API key and click **Save** to show IMDb, Rotten Tomatoes, and Metacritic rating chips on title pages.
- **OpenSubtitles (automatic subtitles):**
  Pick your subtitle language in **Settings → Playback → Subtitles**. In **Settings → Accounts and sources → OpenSubtitles**, click **Open OpenSubtitles…**, then enter the API consumer key, your username and your password, and click **Save**. The card signs in to test them. Cargo checks Put.io subtitles first and falls back to OpenSubtitles (via EasySubs: file hash match first, filename second).
- **Put.io:**
  In **Settings → Accounts and sources → Put.io**, click **Sign In…** on the Put.io card and sign in through your browser. Authorization returns via `cargo://oauth/callback` and saves your token in Keychain. Choose how often Cargo checks Put.io (from 1 minute upward), and configure automation toggles in **Settings → Automation**.
- **Chill:**
  In **Settings → Accounts and sources → Chill**, the Chill card lists three steps. Click **Open Chill…** to get your `chill.institute` CLI token, paste it and click **Save**, and the card tests it. The header says Connected when the test passes, and **Test** runs it again. A saved token never shows again: **Replace** changes it and **Disconnect** removes it. This enables **Get** release search and Discover movie charts.
- **IMDb Watchlist:**
  In **Settings → Accounts and sources → IMDb Watchlist**, paste a public IMDb watchlist URL (`https://www.imdb.com/user/.../watchlist/`) for a read-only intake sync into Cargo.
- **My services:**
  In **Settings → My services** (or **Services** on iPhone), choose the streaming services you have in your region. Title pages highlight your services and the Watchlist groups titles by whether they stream on them.
- **Theater (browser screenings):**
  In **Settings → Theater**, turn on **Run isolated Theater streaming server** (default port `39818`). Leave **Listen on all network interfaces (LAN)** off when exposing `/watch` through **Tailscale Funnel** (`Enable Funnel`) or a reverse proxy such as Caddy, Nginx, or Cloudflare Tunnel (`Custom public URL`). Set default expiry days, max full views, max unique viewers, and download permissions for new links.
- **Extensions (cargo.ext.v1):**
  In **Settings → Extensions**, enter the address of an extension that runs on the Mac (for example the reference `Extensions/watch-folder`), an optional token, and click **Add**. Cargo reads the manifest first and saves nothing when that fails. The address stays on the Mac and the token goes to the Keychain; iPhone and Apple TV never see either. Turn on **Allow an address on another computer** only for an extension on another host. **Check** asks an extension again, **Remove…** removes it and its token. An extension that needs keys or a sign-in shows a setup card under its name, with the same steps as the Accounts and sources cards: open the page, enter the values, test. The extension keeps the values, Cargo does not. A Mac that connects to another Cargo shows the setup state only. `cargoctl extensions add` does the same from the terminal. With no extension, the apps show no extension screens.
- **Import from Link AI extraction:**
  Public pages with structured JSON-LD (`ItemList`, `Movie`, `TVSeries`) extract on macOS 14 and later. General web pages without JSON-LD use Apple's on-device language model, which requires **macOS 26** with **Apple Intelligence** enabled on the resident Mac.
