# Discover, watching and Theater

Cargo brings finding movies, TV shows, and YouTube videos together with tracking where titles stream and playing them across your Apple screens.

## Discover and Search (Movies and TV)

Discover lets you browse Movies and TV without clutter:

- **Feeds:** Trending, For You (ranked privately from your viewing history), On My Services, Free to Watch, New (TV), Top Rated, genres, TMDB movie collections, the full regional TMDB streaming service catalog (with your services pinned first), production companies, and people with their filmographies.
- **TV sections (all screens, TV only):** Returning from your library lists series you have that TMDB calls returning and that have a season newer than the Library holds. Each row says "New season N" and offers Follow and Search Season N (on Apple TV, open the title and use Search Season). Premieres lists series that first aired in the last 45 days, most popular first. On the air lists series TMDB shows as on the air. Premieres and On the air hide series you follow, and mark series you have. Cargo keeps each list for 12 hours. When TMDB is down, the screen shows the last list with the time Cargo fetched it. In the CLI the sources are `premieres`, `ontheair` and `returning`. Cargo also posts a notice when a followed series gets a new season (Mac, when Notifications is on).
- **TV networks across all screens:** Browse curated United Kingdom, Brazil, and United States TV networks (resident region first) plus custom networks added by TMDB network ID on Mac, iPhone, Apple TV, and `cargoctl`.
- **Movie charts (Mac, iPhone, CLI/MCP):** `IMDb MovieMeter`, `IMDb Top 250`, `Rotten Tomatoes`, `Trakt`, and `YTS` (powered by Chill). Apple TV includes the `IMDb Top 250` row alongside Trending, For You, On My Services, Free to Watch, New, Top Rated, personal recommendation shelves, saved views, genres, and services.
- **Filters and Saved Discover Views (Mac, iPhone, CLI/MCP; Apple TV displays saved and pinned views):** Narrow Discover lists by genre, TMDB keyword, year range, runtime, minimum TMDB rating, original language, origin country, Free to Watch, and sort order (`popularity`, `rating`, `newest`, `oldest`), or hide titles already in your Library or Watchlist. Save any combination of source, filters, and search as a named Saved Discover View, and optionally pin it to Apple TV Home.
- **Hide Watched by default:** Discover hides titles marked **Watched** or **Not Interested** (including ended series where every known episode has been watched). Turn on **Show Watched** to include watched titles again; **Not Interested** titles stay hidden unless you remove the mark.
- **Search:** Search movies and TV shows on every screen. Mac, iPhone, and `cargoctl` also search people (showing synopses under each credit) and production companies. Apple TV keeps your recent searches on the device. Search shows every match, including dismissed imported rows.

## YouTube Discover, Search, pages, and Following

When YouTube is configured in **Settings → Sources** (`API key` plus `yt-dlp`, `deno`, and `ffmpeg`), a **YouTube** pill appears next to **Movies** and **TV** on Mac and iPhone Discover, and a **YouTube** scope appears in Apple TV Search. On Mac, YouTube has the **List** and **Posters** switch: wide thumbnails or 16:9 cards under each row heading:

- **Private YouTube Discover mix:** When the YouTube search field is empty, Cargo builds five personal rows on the resident using only your API key and local play history (no Google account and no browser cookies): **For You** (also shown on Apple TV Home), **New from Following**, **Because you watched**, **Trending**, and **Picked for You**. Shorts are filtered out. Use **Not Interested**, **Fewer from This Channel**, or **More Like This** on any video to tune the mix (with an instant Undo toast).
- **Discover seeds:** Inject a topic, `@channel`, or playlist URL into **Picked for You** from a channel page (**Add to Discover**), a search (**Add This Search to Discover**), Settings on Mac, iPhone, or Apple TV, or `cargoctl youtube seeds`. Topic seeds use 100 API quota units a day; channels and playlists use 8.
- **Search and direct links:** Search YouTube on submit (never while typing, to protect your daily 10,000-unit quota; repeat queries within 24 hours are cached), or paste a YouTube link. On iPhone, sharing a YouTube link in the Share extension opens its video page in Cargo (`cargo://youtube/video/<id>`).
- **Video and channel pages:** Every result, downloaded video, or channel upload opens a video page (thumbnail, channel link, upload date, duration, view count, description, **Play** or **Play now**, **Get**, and **More** with **Mark Watched** / **Mark Unwatched**, **Keep Forever**, and **Trash** with 6-second Undo across Mac, iPhone, and Apple TV). Tapping the channel opens 25 recent uploads per page.
- **Play now (including live streams):** Streams any YouTube video through the resident via `yt-dlp` and FFmpeg HLS without saving a file or resume position. Play now works on **This Mac** (opening an in-app player window; closing it revokes the session), iPhone, and Apple TV. Live streams (marked `LIVE`) play through the resident's direct HLS proxy with no FFmpeg transcode, no seek bar, no Get, and no DVR.
- **Get and Follow:** **Get** downloads H.264 up to 1080p MP4 with manual or auto captions in your subtitle language (`<name>.<lang>.srt`) into the `YouTube` shelf, one job at a time. **Follow** on a channel page downloads its 5 newest uploads and checks for new uploads every 3 hours (keeping a ledger so deleted videos do not re-download).

## Title pages and one title menu

Every movie and TV title page shares the same action row across Mac, iPhone, and Apple TV: one primary button (**Play**, **Resume** naming the next episode, or **Search**, showing live transfer progress after a send), the **Watch Status** bookmark button, and **More**, hidden when it has nothing to show (`Start Over`, `Find Releases`, `Share in Theater`, `Follow`, `Keep Forever` / `Allow Clean-up` when Leaving Soon, `Trash`, extension actions). The bookmark fills when the title is on your Watchlist, watched, or Not Interested. Its menu holds every watch action: `Add to Watchlist` or `Remove from Watchlist` (no Add for a title in the Library), `Dismiss from Watchlist`, `Mark Watched` or `Mark Unwatched`, `Log Another Watch`, and `Not Interested` or `Undo Not Interested`. The long-press and right-click menus of a title row keep the same actions in a `Watch Status` submenu. Each platform hides actions its surface job does not support.

**Extensions** (ADR 0004) add to these screens on Mac, iPhone, and Apple TV, and only while one is added in **Settings → Extensions**:

- **Catalogs:** each catalog an extension offers is a Discover source, grouped by declared `group` when present (else named after the extension; on Apple TV, a shelf after the built-in rows). Catalogs may use `presentation: "episode"` with `season`, `episode`, `episodeTitle`, `stillURL`, `runtimeMinutes`, and `airDate` for anthology documentaries while keeping series-level identity and Watchlist behavior. Cargo matches each item on TMDB, 40 a page, and keeps the list for 10 minutes. In the CLI the source is `extension:<extension-id>:<catalog-id>`.
- **Video sources:** extensions may declare `capabilities.videoSources` (`/video/{sourceId}/feed`, `/search`, `/channel`, `/resolve`) to participate in Video Discover, unified video search, **Live Now**, and resident-relayed **Play now** (supporting HLS playlists, VTT captions, MP4/WebM streams, and skip segments while blocking non-public hosts and redirects). Evergreen and `allowBackCatalog` items bypass the 60-day Discover cutoff, and `defaultMinDurationSeconds` drops short clips. When an extension video source is online, the Video Discover pill appears on Mac and iPhone Discover (and Video scope in Apple TV Search) even without a YouTube Data API key.
- **Title actions:** an extension action shows in the title menu (in **More** on a title page) for a title that is not in the Library, for the kinds it declares. A picker action lists the extension's options, recommended first. The result shows the extension's message.
- **Stage:** while an extension job runs for a title, the title shows the job's stage, like a transfer.
- **Jobs:** a page with every extension job, active first, with **Retry**, **Cancel** and **Remove** where the job offers them (right click on Mac, long press on iPhone and Apple TV). It shows only while an extension declares jobs or a job exists.

Title pages also show:

- **Rating chips:** Separate chips per source (IMDb, Rotten Tomatoes, Metacritic, TMDB).
- **Streaming chips:** Regional provider logos (with check badges for your services) on titles not yet playable in your Library. Mac and iPhone link to the TMDB watch page; Apple TV is read-only.
- **IMDb trivia:** Three trivia items plus **Show All**, with spoilers hidden until tapped (cached for 7 days on the resident).
- **IMDb connections:** Movie connections (Follows, Followed by, References, Spoofs, and so on) as a few titles per category plus **Show All**. Select a connected title to open its page. The section stays out of the page when IMDb lists no connections (cached for 7 days on the resident).
- **Series status and filenames:** Ended or returning series status, and exact media filenames on Library title pages (`cargoctl library files`).
- **Trailers:** the title artwork carries a **Watch Trailer** button on Mac, iPhone, and Apple TV. Click, tap, or select the artwork to play the trailer. Apple TV streams trailers through the resident when YouTube is configured.

## Watchlist and Import from Link

- **Cargo Watchlist:** Save and remove titles from any screen. Marking a title **Watched** removes it from your Watchlist; **Log Another Watch** records a rewatch on watched movies.
- **Watchlist filter and sort (Mac, iPhone):** Filter by **All**, **Wanted**, **On Put.io**, **In Inbox**, **In Library**, **On my services** or **Not on my services**. Sort by **Recently Added**, **Year**, **Title** or **Status**. The same choices and the same meaning on both.
- **IMDb Watchlist intake (Mac and iPhone):** Syncs a public IMDb watchlist URL into Cargo without ever modifying IMDb. Use **Dismiss** to hide an imported row in Cargo unless IMDb adds it again later.
- **Import from Link (Mac, iPhone, Safari Share extension, CLI/MCP):** Paste or share any web page listing movies or shows.
  1. The resident loads public `http`/`https` pages (up to 2 MB, 20-second timeout; private hosts are blocked) and extracts only main article content, dropping navigation, scripts, ads, and overlays. From Safari on iPhone, the Share extension can send the rendered page HTML (up to 150 KB) so signed-in lists import cleanly.
  2. It reads structured JSON-LD (`ItemList`, `Movie`, `TVSeries`) first, or sends text in 2,500-character chunks to Apple's on-device model (requires macOS 26 and Apple Intelligence).
  3. It matches titles to TMDB, streams read progress while scanning, and pre-ticks only confident matches for review.
  4. Confirm within 30 minutes to save them to your Cargo Watchlist with source URL, source name, import date, and blurb.

## My services

In **Settings → Services** on Mac, **Services** on iPhone, or `cargoctl services`, pick the streaming services you pay for in your region. Title pages highlight those services, and your Watchlist groups titles by whether they stream on your services, on other services, or nowhere in your region (`cargoctl watchlist-services`).

## Optional Put.io acquisition and Following

When Put.io and Chill are connected in **Settings → Sources**:

- **Search and Get:** **Search** is on any title page (Mac, iPhone, Apple TV). Cargo searches Chill for releases and lists them best first. Each release row shows a neutral resolution chip and a gold **Get** button. **Get** sends that release to Put.io, and Cargo tracks it through Transfers and `_Inbox` until it enters your Library and **Search** turns into **Play**.
- **Following (Mac, iPhone, CLI/MCP):** Follow a TV series (TMDB + Chill with `newOnly`, `currentSeason`, or `all` backfill) or an RSS/Atom feed (with required/unwanted keywords), see upcoming episodes, and manage individual episodes in the **Episode ledger**. You can pause, resume, or unfollow anytime without deleting existing files. Feeds are stored but Cargo does not read them yet (cargo#16).
- **Following list (Mac, iPhone):** Sections **Upcoming**, **Following** and **Feeds**, with an **All**, **Series**, **Feeds** filter. Each row says when Cargo last checked, as a relative date, and marks a stale schedule.
- **Add Series (Mac, iPhone):** Opens a poster grid of TV series before you type. Pick a source (Trending, On the air, Premieres, New, Top rated) or search by series name, IMDb ID or IMDb link. Marks show In Library and Following apart. A poster opens the title page. Follow and Unfollow are in the poster menu and on the title page, and Follow gets new episodes only. Premieres and On the air leave out series you already follow. Mac: the Add Series button on the Following page. iPhone: the plus button on the Following screen.
- **New episodes arrive by themselves:** For each followed series that is not paused, the background cycle reads the TMDB episode list (at most every 6 hours) and adds each aired episode that Cargo does not have to the ledger as `wanted`. `newOnly` counts episodes that aired after you followed, `currentSeason` adds the newest season, `all` adds every season. Six hours after the air day ends (UTC), Cargo searches Chill for that one episode, picks a release with the quality profile (resolution first, then codec, size cap, the smallest of the top seeders; never a season pack) and sends it to Put.io. The ledger keeps the episode `sent`, so a restart never sends it twice. With no release, Cargo searches again after 6 h, 12 h, 24 h, then once a day, and 7 days after the episode aired it sets `noRelease` and writes one History warning. It makes at most 30 Chill requests per cycle, one per second. A Chill error shows on the series, not as a failed cycle. When the file reaches the Library, the episode becomes `downloaded`. History shows each sent and downloaded episode.
- **Check Now:** Runs the same check at once, for one series (row menu on Mac and iPhone) or for all (the Check Now button on the Mac Following page, the refresh button on iPhone, `cargoctl subscriptions check [<id>]`). 
- **Get Season:** Sends each aired episode of one season that Cargo does not have, now. It uses the same rules as the automatic fetch: one release per episode, never a season pack, and an episode Cargo already knows is not sent again. A waiting or given-up episode of that season is tried again at once. Row menu on Mac (Get Season, asks for the season) and iPhone, `cargoctl subscriptions get-season <id> <season>`. A paused series and a feed refuse it.
- **Edit Profile:** Sets the quality profile of one series: resolution, size cap, codec and seeder pool. The next fetch for that series uses it. Clear it to use the global profile from Settings. Row menu on Mac and iPhone (Edit Profile), `cargoctl subscriptions profile <id> ...`.
- **Calendar feed:** Subscribe in Apple Calendar from **Settings → Devices → Calendar feed** (`cargoctl calendar url`) to see upcoming episodes of followed series and digital release dates for Watchlist movies (plus a macOS notice on digital release day).

## Playback, Skip Intro, SponsorBlock, Remote, and Top Shelf

- **Playing on your device:** iPhone and Apple TV stream directly from the resident with cross-device resume, subtitle and audio track selection, sleep timer, and automatic recovery if the resident restarts mid-stream (up to 3 silent reconnects on the same playback session; live streams resume at the live edge, and stream errors surface immediately instead of freezing). On Mac, Play opens local library files in your system's default video player, while YouTube **Play now** plays in a Cargo player window.
- **Skip Intro and Skip Credits:** Cargo resolves intro, recap, credits, and preview markers from embedded file chapters first, then `TheIntroDB.org` and `IntroDB.app` (cached 30 days). Choose `Off`, `Button`, or `Auto` in **Settings** on each iPhone and Apple TV (`cargoctl markers` inspects any title).
- **SponsorBlock (iPhone and Apple TV):** Skips sponsor, self-promotion, and interaction segments on YouTube **Play now** and downloaded YouTube videos (using a 4-character video ID hash prefix against `sponsor.ajay.app`). iPhone shows a Back button; on Apple TV, rewinding into a skipped segment lets you watch it. Toggle in **Settings → Sources → YouTube**.
- **Remote control and default Apple TV target:** Control playback, subtitle tracks, and audio tracks on any connected screen from iPhone, Mac, or `cargoctl`. While Cargo is open on your Apple TV, iPhone defaults to playing on that Apple TV with a remote bar; when iPhone's own player is open, other devices can control iPhone as a screen too. Commands expire after 60 seconds and report a receipt toast (`<screen> did not respond`) if unclaimed.
- **Handoff and Wake on Play:** Move playback from one screen to another at the same position (`handoff`). Sending `play` to an offline Apple TV linked under **Settings → Devices → Screens** wakes it over Companion and opens Cargo.
- **Apple TV instant Home and Top Shelf:** Apple TV opens straight into Home from its last saved snapshot. When Cargo sits in the top row of the Apple TV Home Screen, Top Shelf shows up to 20 posters (playing/paused titles, Continue Watching, Recently Added), respecting each shelf's **Show in All and Home** option and reading only a local cache (`topshelf.json`) with no network calls.

## Theater (browser screenings)

Theater lets you share a single movie, episode, or folder from your library as a private, expiring web link that plays in any browser without pairing or an app install.

- Create links from the Mac Library or title menu (or from the title page More menu or Library menu on iPhone, or via `cargoctl theater share`). The iPhone sheet shows the limits that **Resident Default** gives, says if the link is public or private, and says why it cannot make a link (phone offline, Theater off, file gone). If a reply is lost, it looks for the link the first request made before it sends another. Paired clients cannot pass arbitrary local file paths to Theater; they can only share existing library items.
- Configure per-link limits (defaults live in **Settings → Theater**; `0` means unlimited): expiry days, max full views (counted at 80% watched), max unique viewers (salted per-share hash, never raw IP addresses), and whether viewers may download the file and subtitles.
- A link gets its title, description and poster in this order, and each step fills only what the steps before it left empty: what you typed; Library metadata (TMDB) for a Library title; the file's own tags (title, description, date) and a picture beside the video (`<name>.jpg`, `poster.jpg` or `cover.jpg`, or a cover inside the file); a frame of the video. Cargo never guesses a TMDB match for a file outside the Library. To add one, choose **Match on TMDB** on the link (Mac or iPhone Theater page), or run `cargoctl theater match <id-or-token> [--title <text>] [--year <n>]` (`cargo_theater` with action `match` in cargo-mcp). The link keeps its own title. The poster and the preview card use the file's own picture through `/watch/<token>/artwork` when there is no TMDB poster.
- The Theater list on Mac and iPhone has an **All**, **Active**, **Ended** filter. Each row has one line: expiry, views, viewers, downloads.
- Update limits, revoke, or delete a link anytime. Active Theater links hold Trash moves, Watched clean-up, and Move to Shelf until they expire or are revoked, and Pending Trash shows the holding link count and last end date.

## Diagnostics and playback reports

Open **Settings → Diagnostics** on Mac, Diagnostics on iPhone, or run `cargoctl streams`, `cargoctl playback check`, `cargoctl playback errors`, and `cargoctl playback report` to inspect:

- Connected screens, transfer rates, buffer ahead, and stall/error reports
- Cargo's CPU share (with child `ffmpeg`/`ffprobe` processes) and optional **Slow down builds while a stream plays** throttling
- Active media streams (`direct`, `vod-hls`, `hls`, or `transcode` mode, source resolution, codec, and bitrate) and the installed `yt-dlp` version
