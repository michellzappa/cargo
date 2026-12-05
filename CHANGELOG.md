# Changelog

Every entry below is a `v`-prefixed git tag. Add an entry here before you cut
a tag. The app bundles this file for HouseKit (`Changelog.load`).

## Unreleased

### Added

- `cargoctl transfer clean`, `send-release <link>` (with `--watchlist
  <imdb-id>` to follow the Get), `inbox`, `inbox organize <id>` and
  `inbox clear-failed`. `cargo-mcp` adds `cargo_send_release`, `cargo_inbox`
  and the `clean` action of `cargo_transfer`. Closes #216 with the agent verbs
  of #300. Inbox skip has no resident action yet (#286).
- `cargoctl settings` reads and changes the resident settings: library folder,
  Inbox folder, Put.io refresh, IMDb watchlist link, automation, subtitles,
  clean-up rules, notifications and Theater defaults. `settings keys` lists
  the names and values. For a token, key or password it shows only `set` or
  `not set`. `settings secret set <name>` reads the value from a hidden prompt
  or stdin and saves it in the Keychain. `cargo-mcp` adds `cargo_settings`,
  which cannot read or change a secret. Closes #215.

### Fixed

- `cargoctl local settings` no longer prints the OpenSubtitles API key or the
  library folder bookmark.

### Removed

- Watching together. Cargo goes back to one viewer: one watched state, one
  progress and one Up Next for each title. The people list, the partner name,
  Who You Are, the audience chip, the per-show Watch together toggle, the
  per-audience Continue rows and `cargoctl audience` are gone, with the
  `--audience` options and the `cargo_audience` tool. A title is done for
  clean-up when it is watched (a movie) or every episode on the SSD is
  watched (a series). Saved state still loads. A title that any audience
  watched stays watched, and each title keeps the progress under its plain
  key. Closes #130, #131 and #137.

### Fixed

- A show on a shelf that takes movies and TV no longer lists each episode as a
  movie too.
- Apple TV: a paired Apple TV no longer opens a pairing request while it
  restores its saved connection. Bonjour browsing and the pairing request
  start only when the restore fails for good: no saved token, or the resident
  refuses it. Closes #82.
- Apple TV: Back returns through Cargo before it leaves the app. Back at the
  root of Discover, Watchlist, Movies, TV Shows, a shelf or Settings goes to
  Home. Back at the root of Home still leaves Cargo. A pushed page that is
  still loading (Find Releases, a Discover grid, a YouTube page) or is empty
  now holds the focus, so Back closes the page. Closes #267.

### Changed

- Apple TV Find Releases: the resolution pill is neutral, and only Get uses
  the Cargo accent. Get is a larger capsule. A row that waits, sends, is sent
  or cannot be sent shows a neutral capsule with a readable label (Get,
  Sending, Sent, Unavailable). The focus stays on the row while Cargo sends
  it. At accessibility text sizes the action takes its own line. Closes #274.
- Local videos get thumbnails, lengths and folders. A shelf that takes
  Videos now also holds your own files, such as yoga classes: each file
  becomes a video with a frame from the file as its thumbnail and its length
  in the line below. The resident makes the frames with ffmpeg and keeps them
  in its Caches folder, never on the SSD. Videos show in one group per
  folder (THOY 15min, THOY 30min) on Mac, iPhone, iPad and Apple TV. Local
  videos stay out of the Apple TV YouTube row and out of watched clean-up.
- Performances go to Music, stories to Documentaries. TMDB tags a concert
  film and a music documentary both Music and Documentary. When a new title
  fits a shelf with the Music genre and another shelf, Cargo looks for a
  performance word (concert, live at or from, opera, ballet, unplugged, a
  festival name) in the file name, the title and the TMDB keywords. A
  performance goes to the Music shelf and anything else to the other shelf,
  whatever the shelf order. Activity shows where each such title went.
- Shelves come first in Library. On iPhone and iPad a bar under the Library
  title shows All, Movies, TV Shows and every shelf, always. The Show Custom
  Shelves switch is gone. Library opens on the last shelf you picked.
  Incomplete, Unmatched, Leaving Soon and Health move to Show Only in the
  filter menu. They now narrow the chosen shelf, and a capsule at the end of
  the bar clears them.
- Each shelf has its own SF Symbol. Pick it in Settings, Library, in the new
  Icon column, or with `cargoctl shelves set <id> --symbol <name>` and the
  `symbol` field of the `cargo_shelves` tool. The symbol shows in the iPhone
  and iPad shelf bar, the Apple TV sidebar and the Mac shelf pop-up.

### Added

- When a screen does not take a player command within 60 s, the iPhone or
  Mac that sent it shows "Living Room did not respond". The resident keeps a
  receipt for each command (pending, delivered or expired). `cargoctl players
  commands` and the `cargo_player_commands` tool list them. Closes #64.
- Follow a YouTube channel. The channel page has a Follow button on Mac, iPhone and Apple TV. Cargo downloads the 5 newest uploads and checks every 3 hours. Settings > Sources > YouTube lists the channels. `cargoctl youtube follow`, `unfollow` and `following`, and MCP tools.
- A YouTube link shared to the iPhone opens the video page in Cargo. The Get sheet is the fallback.
- Apple TV: Trash in the long-press menu of a Library title or video and in
  the More menu of a title page. The title leaves every list at once, and a
  toast names what moves (a series moves with all its seasons) with Undo for
  6 seconds. Then the resident moves it through the same Trash queue as Mac
  and iPhone. A title whose Trash waits offers Cancel Trash Request.
  Closes #266.
- Apple TV: titles refresh when Cargo comes back to the front, and a Refresh
  button sits in the Movies, TV Shows, shelf and Watchlist headers. The list
  and the focus stay while it runs. A failed refresh shows a toast. Closes
  #261.
- YouTube search, Get and Play now on Mac, iPhone and Apple TV. Search has a
  Titles | YouTube scope that shows only when the resident has the key and
  the tools. Each result shows the thumbnail, title, channel, length and age,
  with Get and Play now. Download jobs show in the Mac and iPhone Transfers
  lists beside the Put.io transfers. The YouTube shelf shows thumbnail, channel
  and length in the Mac and iPhone Library, and as a row on Apple TV Home. A
  downloaded video has its own menu: Play or Resume, Keep Forever and Trash.
  On iPhone, sharing a YouTube link opens a Get sheet instead of Import from
  Link. Closes #246 and #247.
- YouTube Get on the resident. `cargoctl youtube get <link or id>` and the
  `cargo_youtube_get` MCP tool download a video with yt-dlp, one job at a time:
  H.264 up to 1080p plus AAC in an MP4. The file lands in
  `YouTube/<Channel>/<Title> [<video ID>].mp4` with a thumbnail and a
  `.cargo-video.json` file, only after yt-dlp succeeds. A failed job leaves
  nothing in the shelf. Live, members-only and login-only videos are refused,
  and Cargo never passes browser cookies. A failure from an old yt-dlp says to
  run `brew upgrade yt-dlp` and posts a notification. `cargoctl youtube jobs`
  and the snapshot field `downloadJobs` show progress. There is a new default
  shelf, YouTube, added once to existing installs, and a new library item kind,
  `video`, that never gets a TMDB match. Watched clean-up and Keep Forever
  cover videos. Paired clients use the `youtubeGet` command. The Get buttons
  follow with #246. Closes #245.

- YouTube Play now on the resident. `cargoctl youtube play <link or id>
  [--screen <name>]` and the `cargo_youtube_play` MCP tool stream a YouTube
  video with no download. The resident reads the video with yt-dlp, and ffmpeg
  makes each HLS segment on demand, so the player can seek. When YouTube
  answers HTTP 403 the resident resolves the video again once. A stream saves
  no position and no viewing event. Live, members-only and login-only videos
  are refused. Paired screens start it with the play ID `youtube:<video ID>`
  in the `play` player command. The Play now buttons follow with #246. Part of #247.

- YouTube search on the resident. `cargoctl youtube search <query>` and the
  `cargo_youtube_search` MCP tool return up to 25 videos with title, channel,
  duration and upload date, without live streams. A YouTube link returns its
  one video. The resident caches each query for 24 hours, and says "YouTube
  search quota used up for today" until midnight Pacific when the quota runs
  out. Paired clients use `POST /v1/youtube/search`. Closes #244.

- File health checks. Cargo probes each library video file once in the
  background (again when its size or date changes) and flags five problems:
  an unreadable file, a movie cut short (under 70 percent of the TMDB
  runtime), a wrong episode (length differs from the TMDB episode runtime by
  more than 40 percent), audio that is dubbed only, and no subtitles in the
  EasySubs language. Each finding suggests Get another release or Fetch
  subtitles. The Mac Library has a Health tab with both actions. The iPhone
  Library shows a badge, and the title page lists the findings. Apple TV
  shows one line for an unreadable file. `cargoctl health` and the
  `cargo_health` MCP tool cover the same. Closes #104.

### Security

- Theater links: a paired iPhone, Apple TV or Mac client can share a Library
  item only. The resident now refuses a `filePath` in `createTheaterShare` with
  a 400 error. `cargoctl theater share <path>` still works, but it uses a
  local route that only the CLI on the resident's Mac can reach. The path must
  sit inside the library folder, after symlinks and `..` are resolved. A
  Theater link no longer serves a file that a symlink points outside the
  shared folder. Closes #150.

### Fixed

- The Services advisor says "1 title from your Watchlist is not on your
  services" for one title.
- iPhone: Disconnect in Settings no longer shows "Can't reach" after 3
  seconds. The connection toast stays silent until you connect again. The Mac
  and Apple TV were not affected.
- Copy: one name for each thing on Mac, iPhone and Apple TV. My Services,
  Watch together, Not Watched by, and TV Shows in shelf and import text. Some
  error text is shorter.
- A title in the library trash queue no longer shows on the Watchlist. It
  returns if you cancel the Trash request. After the trash completes, the
  title stays off the Watchlist until you save it again. Watched and Not
  Interested do not change. Closes #141.

### Changed

- One toast for the connection on iPhone, Apple TV and the Mac client. A short
  drop shows nothing. After 3 seconds you see "Reconnecting to <Mac>…" or
  "Can't reach <Mac>" with Retry and "Showing saved data". When the link
  returns, "Connected" shows for 2 seconds. The "Mac disconnected" banner and
  the duplicate error toasts are gone. On Apple TV the toast never takes focus,
  and the full screen player shows only a small connection toast. Closes #142.

### Added

- Clean-up shows itself on every screen. The Mac posts one notification a day
  when titles enter the 7-day Leaving Soon window ("2 titles leave the SSD
  next week: A, B"). Each title is named once. The Mac Library header counts
  the titles that leave soon. The iPhone Library shows a Leaving Soon section
  at the top, with Keep Forever in the menu and as a swipe action. Apple TV
  Home has a Leaving Soon row with the leave date under each poster, and
  Keep Forever in the long-press menu. Each title page on Mac, iPhone and
  Apple TV shows "Leaves the SSD on <date>." with a Keep button. Closes #157.
- Watched clean-up (closes #105). A title is done when every audience that
  started it (me, partner, or both) has watched it to the end. A series is done
  when each of them has watched every episode on the SSD. 30 days after the
  last finishing watch, Cargo moves the title to the Trash through the library
  trash queue. Theater links still protect it, and the Undo and Watchlist rules
  stay as they are. A title that nobody started is never touched. Cargo does
  nothing while the SSD is offline. Keep Forever (title menu on Mac and iPhone,
  `cargoctl cleanup keep`) stops it. Settings, Automation has the switch (on)
  and the wait in days (30). Title pages show "Leaves the SSD on <date>". The
  Mac and iPhone Library have a Leaving Soon list for the next 7 days.
  `cargoctl cleanup status|run [--dry-run]|keep|unkeep` and the `cargo_cleanup`
  MCP tool. Each move writes a History entry.
- Clean-up grace period. Cargo stores the date clean-up became active (first
  launch with the feature, or when you turn it on again). No title leaves
  earlier than the wait after that date, so old history cannot empty the
  library at once. Leaving Soon shows a real date for each title.
  `cargoctl cleanup status` shows the active-since date.
- Share to Cargo on iPhone. Share a link in Safari or any app, pick Cargo, and
  the same review list as Import from Link opens. Pick titles and add them.
  The sheet shows the counts and closes. If the app is not paired, it says
  "Open Cargo and pair it first." Open Cargo once after you update, so it
  shares the pairing with the extension. Closes #113.
- Library disk space (#105). The Mac Library header shows free space, a bar and
  a forecast such as "Full in about 6 weeks" or "Not filling up". Click it for
  the size per shelf. iPhone Settings shows the same summary. The forecast
  uses the bytes added per day over the last 30 days. Deletes do not lower it.
  Cargo sends one notification when the forecast drops under 4 weeks or free
  space drops under 10 percent. `cargoctl disk` and the `cargo_disk` MCP tool
  print the summary and the largest titles. Clean-up rules for watched titles
  are not part of this change.
- One title menu on Mac, iPhone and Apple TV. Every title lists the same
  actions in the same order: Open, Play or Resume, Get, Watchlist, Watched, Not
  Interested, Share in Theater, Follow, Copy, Trash. A page lists only what
  fits the title (an owned title shows Play, any other shows Get). The menu
  names changed: Find Releases and Search in Cargo are now Get, View Details
  and View Title are now Open, Subscribe is now Follow. Closes #71.
- Not Interested on every screen. Mark a title Not Interested from its menu or
  its page. It leaves Discover, genre lists and More Like This on every device
  at once. Each platform has a Not Interested list to undo it: the Watchlist
  page on Mac and iPhone (a third tab beside To Watch and Watched) and Settings
  on Apple TV.
- Show Watched in Discover. Discover hides watched titles by default. The new
  Show Watched switch (the filters menu on Mac and iPhone, a switch on Apple TV)
  brings them back. Search shows every title with its watched check and date
  and its Not Interested mark.
- The poster marks and badges come from one shared title state, so a title
  shows the same marks on every platform. Not Interested has its own mark.
- Not Interested. A new personal mark hides a movie or series from Discover and
  from every list built on it. Marking a title Not Interested removes it from
  the Watchlist. Marking it watched or adding it to the Watchlist clears the
  mark. It never starts or cancels a download. The resident stores it by title
  identity with a date. `cargoctl not-interested [add|remove <key>]` and the
  `cargo_not_interested` tool in cargo-mcp list and change it.
- One title state. The resident serves each known title's state (Library,
  transfer stage, Watchlist, watched with date, Not Interested, series
  progress) in the snapshot, and `cargoctl title-state <key>` and the
  `cargo_title_state` tool read it. Older apps ignore the new field.
- Discover hides watched and Not Interested titles on the resident, so every
  app gets the same list. Pages stay full after the filter. A text search
  shows everything. `--show-watched` (`show_watched` in cargo-mcp) brings
  watched titles back. Not Interested titles stay hidden.
- Now Playing, Handoff and a sleep timer. The iPhone Now Playing bar shows a
  progress line and appears within 5 seconds of any screen starting. The remote
  sheet adds Sleep Timer (15, 30 or 60 minutes, or the end of the episode),
  Send to (moves the title to another screen at the same position and stops
  the first) and Continue Here (plays on the iPhone at the screen's position and
  stops the screen). The iPhone player has a More menu with the same Sleep Timer
  and Send to. The Mac menu bar menu and a new Now Playing section in the
  sidebar have play/pause, back, forward, next episode, stop, Sleep Timer, Send
  to and Continue on This Mac (the file opens in the default video app, with no
  position). When a sleep timer ends, the screen pauses and saves its position.
  Apple TV also closes the player, so the TV follows its own sleep setting.
  `cargoctl player <screen> sleep 15|30|60|end|off`, `cargoctl handoff <from>
  <to>` and the `cargo_handoff` tool in cargo-mcp do the same from the command
  line.
- Import a list from a link. On the Mac, Watchlist > Import from Link. On the
  iPhone and iPad, the link button in My Watchlist. Paste the address of a
  page that lists movies and shows (a newspaper column, a year-end list, a
  Letterboxd list, a festival lineup). Cargo reads the page on the Mac. It uses
  structured data when the page has it. Otherwise Apple's on-device model reads
  the text, which needs macOS 26 and Apple Intelligence. Cargo matches each title
  to TMDB and shows a review with posters and a match score. Nothing is added
  until you confirm. Confirmed titles go to your Cargo watchlist and remember
  the source, the date and the reason the page gave. A title page shows
  "From The New York Times, 3 Dec 2026" on the Mac, iPhone, iPad and Apple TV.
  Use `cargoctl list-import extract <url>` and `list-import confirm`, or the
  `cargo_list_import` tool in cargo-mcp.
- Shelves. A shelf is a special-interest folder in your library, apart from
  Movies and TV Shows. Cargo adds a Documentaries shelf. A new file whose TMDB
  genre is Documentary goes there. Add, rename, remove and re-point shelves in
  Settings, Library. Library shows each shelf on its own tab, and on iPhone and
  Apple TV too. Move to Shelf moves one title after a preview. Cargo never
  overwrites and never moves files by itself. `cargoctl shelves` and the
  `cargo_shelves` MCP tool do the same.
- Apple TV and iPhone: the release list is a dense table. Each row shows the
  release name, chips for every known field (resolution and HDR first),
  seeders, peers, size and age in fixed columns, and a Get button at the right
  edge. The Apple TV title page now shows tagline, ratings, details, crew,
  cast, where to watch, season episode counts and similar titles.
- My services. Pick the streaming services you pay for and enter a monthly
  price for each (Mac: Settings, Services. iPhone: Settings, My Services).
  Title pages on Mac, iPhone and Apple TV show where the title streams in
  your region, such as "On Netflix (yours)" or "Not streaming in NL". The
  Watchlist on Mac and iPhone gets the filters "On My Services" and "Not on
  My Services" and a badge on each saved title.
- Subscription advisor. For each service, how many Watchlist titles it
  streams and the cost per title. It names the service to pause (fewest
  titles) and the service to add (most titles). Find it under My services.
- `cargoctl services`, `services set`, `services remove`, `availability` and
  `advisor`, and the matching `cargo-mcp` tools.
- Apple TV: a Discover tab. Switch between Movies and TV. Rows of posters
  (Trending, New, Top Rated, IMDb Top 250 for movies), genre tiles and
  streaming service tiles. See All opens a grid that pages without end.
  Posters show "In Library" or the stage of a title that is on its way.
- Apple TV: Search now finds every title, not only the Library. Library
  matches come first.
- Apple TV: a title you do not have opens a Get page. Get searches Chill and
  lists the releases, best first (2160p or 1080p of a sane size, then seeders).
  One click sends the focused release to Put.io. The button then shows Sent to
  Put.io, Downloading, Copying to SSD or Needs review, and becomes Play when the
  title is in the Library. A series offers Get for each season.
- iPhone and iPad: release lists use the same order and the same summary line
  (resolution, quality, size, seeders).
- iPhone and iPad: Share in Theater is now on the title page of a Library
  movie or series, next to Play. It offers the same choices as the long-press
  menu: the movie, the whole series, or one episode.

### Changed

- MKV and other files whose video Cargo copies now play as a full-length stream
  on iPhone and Apple TV. The player shows the real duration, not "Live", and
  you can seek ahead. The first play of a big file scans its key frames (about
  45 s for an 8 GB movie). If the scan takes more than 40 s, that play uses the
  old live stream, and the next play starts at once.
- Theater makes one streamlined MP4 copy per movie when you create a link, and
  all links to that movie share it. The browser plays it with seeking and no
  live conversion. The copy goes away when no active link needs it. A page
  that opens before the copy is ready reloads itself until it is.
- Play is now one button on Mac, iPhone and iPad. With no Apple TV screen it
  plays on this device. With a screen it asks where to play. A saved position
  adds Resume and Start from Beginning. Long-press and right-click menus offer
  the same Play, also on Transfers and Watchlist titles that are movies in your
  Library.
- On the Mac that holds the Library, This Mac opens the file in your default
  video app.
- The iPhone and iPad app now needs iOS 26 or later.
- Delete, remove, trash and unsubscribe no longer ask first. The item fades
  out at once, and Undo brings it back for 6 seconds. Remove from Watchlist
  and Mark Watched also take the poster out of its list at once.
- The Apple TV app has a new look. Every screen is dark, buttons are glass
  capsules, and the Cargo gold marks the main action, progress bars and the
  selected season. Content starts at the safe-area edge with no second
  margin inside it, and rows scroll to the edge of the screen.
- The Apple TV has four tabs: Home, Library, Search and Settings. Home shows
  Continue Watching, Recently Added, Movies and TV Shows. Library shows every
  title in a grid, filtered by kind and sorted by title or date added.
- Continue Watching on Apple TV lists each title once. After you finish an
  episode, the next one shows there as Up Next.
- A title page on Apple TV shows the backdrop, runtime, rating and genres.
  The main button resumes or plays the next episode. Start Over, Watchlist
  and Watched sit beside it. Select the description to read all of it.
- Episodes on Apple TV are a row of stills. Every episode can take focus, so
  the page scrolls to all of them. An episode that is not in the Library is
  dimmed. If TMDB has no data for a season, Cargo still lists the episodes on
  your Mac.
- The Apple TV player uses the system controls only. The info panel shows
  the title, and you pick subtitles and audio there. Near the end of an
  episode, the player offers the next one.
- A paired Apple TV no longer shows the pairing code when your Mac is
  asleep. It says it cannot reach the Mac, offers Try Again and Forget, and
  tries again every 15 seconds.
- On Apple TV, Play/Pause on a focused poster or episode starts it. A long
  press opens Play, Start Over, Watchlist and Watched.
- The Apple TV app needs tvOS 26.
- The iPhone and iPad app uses more of the standard iOS 26 controls. Discover,
  filmography and watch history have the system search field. In Discover,
  Titles, People and Companies show under the field while you search. The mini
  player sits in the system bar above the tabs (iOS 26.1 and later), and To
  Watch and Watched no longer have their own background.
- A title is now on the Watchlist, watched, or neither. Mark Watched removes
  it from the Watchlist. Add to Watchlist on a watched title clears the watched
  state and keeps the viewing history. The Watchlist page has To Watch and
  Watched. Every title menu on Mac, iPhone and iPad offers both actions.
  Posters show an icon in the top right corner, also on Apple TV.
- Mark Watched on a series marks all aired episodes. One unwatched episode
  clears the series.
- Playback in Cargo marks a movie or episode watched at 90 percent.

### Fixed

- You can now scrub and seek in the player on iPhone, iPad and Apple TV for
  files that Cargo converts on the fly (most MKV files with HEVC or other
  non-H.264 video). Before, the player treated them as a live stream and
  hid the scrub bar. Update the Mac app first. Older iPhone and Apple TV
  apps get the fix with it.
- MKV files with H.264 video are still copied piece by piece. You can seek
  only within the part that is ready, until the copy finishes.
- Watched on the title page now looks like Play and Add to Watchlist. On an
  episode row it looks like Play.

### Removed

- Removed Infuse from Mac, iPhone and iPad. Cargo no longer offers to play in
  Infuse on Apple TV or on this Mac. To play on a TV, open Cargo on the Apple
  TV.
- Removed your own star rating. TMDB, IMDb and critic ratings stay.

### Added

- Added a Devices list in Settings on Mac, iPhone and Apple TV. Each device shows
  its kind, role (resident, controller or screen), online state, connected or
  last seen time, and what a playing screen watches with a progress bar. Offline
  Apple TV screens stay listed. `GET /v1/presence` has a new optional
  `knownScreens` field, and `cargoctl devices` prints the same list.
- Added a new Discover on Mac and iPhone. A Movies | TV switch sits at the
  top. One source menu offers Trending, New, Top rated, the five Chill movie
  charts (IMDb MovieMeter, IMDb Top 250, Rotten Tomatoes, Trakt, YTS) and
  the streamers that TMDB lists for your region. A Filters menu narrows the
  list by genre, year, minimum rating, and titles in Library or on the
  Watchlist. Removable chips show the active source and filters. Search runs
  inside the chosen kind. Cargo remembers the last source for each kind. A
  person page has Browse titles, and a company opens as a source.
- Added `cargoctl discover` and `cargoctl discover streamers`, and the MCP
  tools `cargo_discover` and `cargo_discover_streamers`. They run the same
  query as the Discover page.
- Added **Theater**, a private expiring streaming mode for single local video
  files or full TV series and folders. Share from Library (poster detail view
  or context menu), the new Theater sidebar page, `cargoctl theater`, or
  `cargo_theater` in MCP. Serves an isolated dark-mode web player with
  on-demand `ffmpeg` HLS streaming for MKV files, sidecar and embedded WebVTT
  subtitles, optional file downloads, TMDB metadata and generated `og:image`
  preview cards, Tailscale Funnel HTTPS links, time and full-view expiry, and
  salted viewer-hash misuse caps.
- Added a Subscriptions page on macOS and iOS. Subscribe to a series by name,
  from a show in Library, or from a series in Discover, or add an RSS or
  Atom feed. Pause, resume and unsubscribe from the page. Cargo does not
  fetch episodes for a subscription yet.
- Added `cargo-mcp`, a local MCP server that gives Claude and other agents
  the `cargoctl` commands as tools: status, lists, Put.io listings, logs, and
  resident commands such as Chill search and retrying a transfer.
- Added Reveal in Finder to the transfer context menu.
- Added `cargoctl`, a JSON command line for the running resident, Cargo's state
  file, Put.io's unfiltered listings, and Cargo's log.
- Cargo now checks each download against Put.io's CRC32 and the video
  container header before it removes the Put.io copy. A failed check keeps
  the Put.io copy, deletes the local copy, and fails the job.
- Transfers now show a problem line: Put.io's error message, a torrent with no
  peers and no data for 6 hours, a transfer stuck at 100% for an hour, or a
  finished transfer that holds no usable video. Each problem also warns once
  in History.
- Cargo retries the Put.io delete for a downloaded file that is still on
  Put.io, after it verifies the local copy again.
- Cargo skips a new release of an episode or movie that the library or a
  running download already has, and sends it to the Put.io trash. Of two new
  releases of one episode, it keeps the larger file.
- Added the iOS 17 companion app with resident pairing, Keychain-backed
  credentials, cached snapshots, foreground polling, and dashboard pages for
  transfers, files, library, discovery, watchlist, inbox, history, and
  settings.
- Added per-client reconnect handling and clearer resident connection state.
- Added Apple TV discovery, pairing, and Infuse playback handoff on macOS.
- Added configurable accent colors on macOS and iOS.
- Added persistent, client-scoped personal IMDb watchlists on connected Macs
  and iOS clients.

### Changed

- Release search is now called Find Releases. On Mac it opens in its own
  window from any title, and on iPhone it is an action on each title.
- Streamer lists now come from TMDB and need no Chill token. Chill only
  supplies the five movie charts.
- A saved start page of Chill now opens Discover.
- The remote snapshot no longer carries the Chill catalog, and the
  `refreshChillCatalog` and `sendChillMovie` commands are gone. Update the
  iPhone app together with the Mac app. An older iPhone app cannot read the
  new snapshot.
- Removed the Chill page from the Mac sidebar and the Chill entry from the
  iPhone More list. The Chill token setting stays.
- Unified media rows and startup navigation across the macOS and iOS clients.
- Made iOS filters consistent as leading toolbar controls with native menu
  selection state.
- Improved security-scoped library access and parity between resident and
  remote-client views.
- Improved iOS reconnect and offline/cached-state presentation.
- Kept personal watchlists display-only so they cannot accidentally alter the
  resident's automatic download workflow.
- Cargo's cleanup after a verified download now sends the Put.io copy and its
  empty folders to the Put.io trash instead of deleting them for good. Empty
  the trash in Settings to free the quota.
- A video with no SxxEyy marker and no year now goes to review instead of
  Movies. Rename it with the marker or the year, then organize it.
- Each download now goes to its own folder in `_Inbox`, named by Put.io file
  ID, so two releases with the same file name no longer collide.

### Fixed

- Fixed Cargo freezing at launch, and its API timing out, when the library
  volume blocked file access. The Inbox and library scans now run off the
  main thread.
- Fixed episodic transfer titles to show the series and episode instead of unresolved placeholders.
- Fixed transfers at 1% showing as 100%.
- Fixed Put.io dates without a time zone falling back to the current time.
- Cargo now downloads only the main video. It skips featurettes, specials,
  samples and small extra videos in a movie folder, and sends those and
  leftover release folders to the Put.io trash when remote cleanup is on.
- Fixed transfers and watchlist items matching the wrong poster or file when a short title (such as "Pi") appeared inside another word.
- Kept remote and local dashboard navigation in the same stable product order.
- Preserved the resident's source-of-truth boundaries while adding the mobile
  client, so credentials, bookmarks, and absolute paths stay resident-side.

## 0.8.0 - 2026-09-21

### Added

- Chill discovery: browse movie catalogs with filters, and search per client.
- A local remote API with authentication, so a remote client can control
  Cargo over Tailscale. A pairing link connects a client.
- Downloads resume after an interruption and show live progress.
- Builds carry the git commit they came from.
- Subtitles through EasySubsKit: Put.io's own after a download,
  OpenSubtitles after organize, and Get Subtitles on Library rows.
- Watchlist tabs: All, Wanted, On Put.io and In Library.
- The sidebar footer shows free space on the library volume next to Put.io's.
- Clear Finished (Transfers) and Clear Failed (Inbox) in the page bar.

### Fixed

- Downloads that a quit interrupted go back in the queue on launch.
- Cargo does not empty the trash twice.
- Changes in the Tailscale status format and empty peer lists no longer break
  the remote API.
- Failed state saves show an error. The resident API registers again after a
  restart and rebinds its port at once.
- Plain HTTP is allowed to ts.net and local hosts for the resident API.

## 0.4.0 - 2026-09-14

### Added

- Cargo joins the house apps: XcodeGen, bundle id `app.cargo.Cargo`, HouseKit
  and an install to /Applications.
- Put.io: an activity feed, archive extraction, cleanup that skips the trash,
  and a filtered listing. Background workflow automation.
- Library: the SSD is the source of truth, with TMDB posters, season
  completeness, and tabs for All, Movies, TV Shows, Incomplete and Unmatched.
  Find on Put.io queues missing episodes.
- Watchlist: syncs a public IMDb watchlist, sorts by Recently Added, Year,
  Title or Status, and opens on IMDb for edits.
- History with a Clear button and 30 or 90 day pruning. Inbox can clear
  failed items. Finished transfers can clean up on their own.
- Lists allow multiple selection. Context menu actions apply to every
  selected row, and destructive actions confirm once with the count.
- `cargo://open` and `cargo://snapshot` URLs.

### Fixed

- Settings text fields show their values the first time the window opens.
- List rows keep a fixed 40 by 60 thumbnail.
- The page bar sits below the title bar, not behind it.
- TMDB misses are cached and no longer use up the lookup budget.
