---
verified: 2026-12-16
owns:
  - Sources/Cargo/Services/CargoSources.swift
  - Sources/Cargo/Services/YouTubeClient.swift
  - Sources/Cargo/Services/YouTubeDownloader.swift
  - Sources/Cargo/Services/CargoCoordinator+YouTube.swift
  - Sources/Cargo/Services/CargoCoordinator+YouTubeDownload.swift
  - Sources/Cargo/Services/CargoCoordinator+YouTubeFollow.swift
---

# 0002. Sources: searchers, downloaders and YouTube

Status: accepted 2026-12-05. Issues: #242 (sources), #243 (tools and key),
#244 (search), #245 (download), #246 (every screen), #247 (play
now), #248 (channel follow, later).

## Problem

Cargo knows two outside services and wires them by hand. Chill finds
releases. Put.io downloads them. mz wants a third service, YouTube, that
finds, downloads and plays videos. A third hand-wired service makes a fourth
harder. Cargo needs one seam where a service plugs in as a searcher, a
downloader or both.

## Decision

### Sources

- A **source** is an outside service that Cargo uses. It has a stable ID
  (`chill`, `putio`, `youtube`) and a display name.
- A **searcher** takes a query and returns **hits**. A hit carries the
  searcher ID, a display title, optional artwork and an **acquisition
  reference**.
- An **acquisition reference** says what a downloader must fetch. It is an
  enum in CargoRemoteKit with one case per kind: `release(url:)` for a
  magnet or torrent link, `chillEpisode(imdbID:season:episode:)`,
  `youtubeVideo(id:)`.
- A **downloader** declares which reference kinds it accepts and starts a
  job for one reference. `putio` accepts `release` and `chillEpisode`.
  `youtube` accepts `youtubeVideo`.
- One searcher does not always feed one downloader. The resident picks the
  downloader that accepts the reference. When no downloader accepts it, the
  command fails with a clear message.
- The resident registers the sources in one registry file,
  `Sources/Cargo/Services/CargoSources.swift`. No other file lists them.
- The protocols and the wire types (`CargoSearchHit`,
  `CargoAcquisitionRef`, `CargoDownloadJob`) live in CargoRemoteKit, so the
  apps and `cargoctl` read the same shapes.
- Every new command and snapshot field gets a JSON fixture in
  `CargoRemoteWireFormatTests`.
- The first step (#242) wraps `ChillAPIClient` as the `chill` searcher and
  the Chill-to-Put.io hand-off as the `putio` downloader. Behaviour does not
  change. The Put.io transfer list, the local sync jobs and their wire types
  stay as they are. A later issue can move them onto `CargoDownloadJob`.

### YouTube searcher

- It uses the YouTube Data API v3: `search.list` (type `video`, 25 results)
  and `videos.list` for duration and definition. The API key is mz's own
  Google Cloud key.
- The key lives in the Keychain, like the Put.io token. It never goes into
  `state.json`, logs or the snapshot. Settings and
  `cargoctl youtube key set` (key from stdin) write it.
- The search excludes upcoming broadcasts. It keeps live streams (see "Addendum: live streams").
- Quota: `search.list` costs 100 units and the free daily quota is 10,000
  units, so about 100 searches a day. The resident caches each query result
  for 24 hours. When the API answers `quotaExceeded`, the searcher says
  "YouTube search quota used up for today" and does not retry until midnight
  Pacific time (the quota reset).
- A YouTube link (watch, `youtu.be`, shorts) needs no search. The resident
  reads the video ID from the link.

### YouTube downloader

- The resident runs **yt-dlp** as a child process, one job at a time. yt-dlp
  needs **ffmpeg** (to join video and audio) and **deno** (to solve YouTube's
  signature challenge). Cargo finds all three the way it finds ffmpeg today
  (`/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`).
- Cargo does not bundle or download yt-dlp. mz installs the tools with
  Homebrew. YouTube breaks old yt-dlp versions often. When a job fails with
  an extractor error, the notification and the diagnostics page say
  `brew upgrade yt-dlp`. Diagnostics show the yt-dlp version.
- Format: H.264 video at 1080p or less, plus AAC audio, joined into MP4.
  AVPlayer plays this directly on every screen, with no transcode. Above
  1080p YouTube serves only VP9 or AV1, which the Apple TV player does not
  play from a file. Videos without an H.264 stream fall back to the best MP4
  that yt-dlp offers.
- yt-dlp writes into the library's hidden staging folder. The resident moves
  the finished file into the shelf only after yt-dlp exits with success.
- Refused with a clear message: live streams, members-only videos and
  age-restricted videos that need a login. Cargo never passes browser
  cookies to yt-dlp.
- Jobs appear in the snapshot as `downloadJobs: [CargoDownloadJob]`
  (source, title, state, progress, error). The Transfers page on the Mac and
  the transfer lists on iPhone and Apple TV show them beside Put.io
  transfers, with the source name.
- YouTube's terms of service do not allow downloads outside its own apps.
  This is a personal tool. The real risk is a rate limit or an IP block on
  the resident Mac. One job at a time keeps the load low.

### The YouTube shelf

- A new default shelf: id `youtube`, name "YouTube", folder `YouTube`.
  `CargoShelf.defaults` gets it. A one-time settings migration adds it to
  an existing `settings.shelves` that does not have it. TMDB genre routing does not apply to it. Only the
  YouTube downloader writes to it.
- Layout: `YouTube/<Channel>/<Title> [<videoID>].mp4`. The resident cleans
  names the same way the organizer does.
- Beside each video the downloader writes `<same name>.jpg` (the thumbnail)
  and `<same name>.cargo-video.json`: video ID, title, channel name, channel
  ID, upload date, duration, description (first 2,000 characters).
- `LibraryItem.Kind` gets a third case, `video`. `LibraryIndex` reads the
  sidecar for the YouTube shelf. A video never gets a TMDB or IMDb match.
  Title matching, Discover and watchlist code skip `video` items.
- Watched clean-up applies to the YouTube shelf, with the same 30-day wait.
  Keep Forever works the same way.

### Play now (stream without a download)

- A hit has two actions: **Get** (download) and **Play now**.
- YouTube media URLs work only from the IP address that asked for them and
  expire after about 6 hours. So a screen never fetches YouTube directly.
  The resident fetches and relays the stream:
  1. The resident runs `yt-dlp -J` for the video and picks the H.264 video
     and AAC audio URLs (same format rule as above).
  2. It opens a playback session for a YouTube target. On the wire the target
     is a play ID, `youtube:<videoID>` (`CargoYouTubePlayID`), sent where a
     Library item ID goes: in the `play` player command and in the session
     request. A screen needs no new command. The resident keeps the media URLs
     and never sends them to a screen.
  3. The existing HLS path (`CargoPlaybackService`, `CargoHLSPlan`) serves
     it. ffmpeg reads the two URLs as inputs. Because the duration is known,
     the resident publishes a finished (VOD) playlist and makes each segment
     on demand, as it does for transcoded library files. The player can seek.
  4. When a segment request gets HTTP 403 (the URL expired), the resident
     resolves the URLs again once and retries.
- Play now uses the same play action as a library item on that screen: the
  screen plays it, or the remote sends it to another screen.
- A streamed video saves no position and no viewing event. Get it to keep
  it. The player shows a Get button while it streams.
- Play now needs ffmpeg on the resident, like HLS playback today. Without
  it, the action is hidden.

### Screens

The surfaces follow `standards/every-platform.md`. `cargoctl` first.

| Surface | YouTube search | Get | Play now | Notes |
|---|---|---|---|---|
| cargoctl, cargo-mcp | `youtube search` | `youtube get <link or id>` | `youtube play <id> --screen <name>` | `youtube jobs`, `youtube key set` |
| Mac | Search page scope | ✓ | ✓ | Settings: key, tool check |
| iPhone | Search scope | ✓ | ✓ | Share extension takes YouTube links |
| Apple TV | Search scope | ✓ | ✓ | YouTube shelf row on Home |

- Search gets a scope control: Titles (today's search) and YouTube. The
  YouTube scope shows only when the resident has a key.
- A YouTube result row: thumbnail, title, channel, duration, age.
- The iPhone share extension: a shared YouTube link opens a Get sheet
  instead of Import from Link.

### Video page and channel page (#277)

- A result, a downloaded video and a channel upload open a video page. It shows the thumbnail, the
  title, the channel (a link), the upload date, the length, the view count and the description (four
  lines, then Show more). The primary action is Play now for a video not on the SSD and Play or Resume
  for a downloaded one. Get sits beside it. One More menu holds Keep Forever, Trash and Open in YouTube.
- The channel link opens a channel page: avatar, name, handle, subscriber count and 25 uploads a page,
  newest first, with Load more. An upload is the same result row as a search result.
- Quota: `videos.list` (1 unit) for a video. `channels.list` (1 unit) and `playlistItems.list` (1 unit
  a page) plus one `videos.list` for the lengths for a channel. These pages never call `search.list`.
  The resident caches each answer for 24 hours.
- The wire types are `CargoYouTubeVideoDetail` and `CargoYouTubeChannelPage` in CargoRemoteKit. The
  routes are `/v1/youtube/video` and `/v1/youtube/channel`. A channel is a channel ID or a `@handle`
  (`CargoYouTubeChannelRef` validates both before the API call).
- `cargoctl youtube video <link or id>` and `cargoctl youtube channel <id or @handle> [--page <token>]`.
  MCP tools: `cargo_youtube_video`, `cargo_youtube_channel`.
- Apple TV has no browser, so it has no Open in YouTube. It has no Trash either, as for every video.

### Channel follow (#248)

- A Follow button on the channel page (Mac, iPhone, Apple TV). Commands `youtubeFollow` (channel ID or
  @handle) and `youtubeUnfollow`. The snapshot carries `youtubeFollows` (`CargoYouTubeFollow`).
- Limits (mz, 2026-12-05): the 5 newest uploads per channel, checked every 3 hours, from the background
  cycle. A check is one `playlistItems.list` call on the uploads playlist (1 unit), plus one `videos.list`
  call only when a new video appears. `channels.list` runs once, at follow time. Never `search.list`.
- Each follow keeps a ledger of video IDs that it queued. A video never downloads twice, so watched clean-up
  does not bring a removed video back. Cargo deletes nothing on its own: watched clean-up (and Keep Forever)
  apply as for any YouTube video. A live or upcoming video stays unseen until it is a normal upload.
- Downloads use the normal YouTube queue. A missing tool or shelf shows as the error of the follow.
- `cargoctl youtube follow|unfollow|following` and MCP tools `cargo_youtube_follow`, `cargo_youtube_unfollow`,
  `cargo_youtube_following`. The Mac lists followed channels in Settings > Accounts and sources > YouTube.

### Share extension (#306)

- A shared YouTube link opens `cargo://youtube/video/<id>` in the iPhone app (`CargoYouTubeDeepLink`),
  which shows the video page in a sheet. The Get sheet stays as the fallback when the app cannot open.
### Addendum: captions with every download (#307)

- `yt-dlp` runs with `--write-subs --write-auto-subs --sub-langs <language> --convert-subs srt`. The language
  is the subtitle language of Settings (`YouTubeDownloadRules.captionLanguages`, which accepts only letters,
  digits and a hyphen). Manual captions win. Auto captions fill the gap.
- `YouTubeShelfWriter` moves each `<id>.<lang>.srt` to `<name>.<lang>.srt` beside the video. The playback
  service already lists a sidecar SRT as a subtitle track, so the iPhone and Apple TV players show it like a
  movie subtitle. Trash moves the captions with the video.
- A refused caption (HTTP 429, no captions) is a warning in yt-dlp. It never fails the download.
- Play now has no captions. The HLS plan has no caption track, and the resident would have to fetch and time
  the caption file for a stream it cuts on demand. Downloads only.

### Addendum: SponsorBlock (#308)

- On by default. The switch is `youtubeSkipSponsors` in Settings, Accounts and sources, YouTube.
- The resident asks `https://sponsor.ajay.app/api/skipSegments/<first 4 hex characters of sha256(videoID)>`
  for the categories sponsor, selfpromo and interaction and the action type skip. The service never sees the
  video ID. `CargoSponsorBlock` (CargoRemoteKit) holds the request, the parsing and the merge of overlaps.
- `CargoSponsorBlockClient` caches the answer per video for 24 hours in memory. A failed request is not cached.
  A video with no segments (HTTP 404) caches an empty list.
- The resident serves the segments as `skipSegments` in `CargoRemotePlaybackSession`: for Play now, and for a
  downloaded video through `<name>.sponsorblock.json` beside it (written at the end of a download, or at the
  first play). Downloads keep the whole file.
- iPhone and Apple TV share `CargoSkipPlayback`. A time observer seeks past a segment when playback enters it
  and shows the toast "Skipped sponsor" through the shared toast view. iPhone adds a Back button that seeks to
  the segment start. Apple TV has no focus for a button over the system player, so a rewind into a skipped
  segment plays it (`CargoSponsorSkipper`, which both players use).
- The Mac has no in-app player. It sends playback to a screen, and that screen skips.

## Addendum: live streams (#303)

- A live stream that is on air now shows in search results and on channel pages, with a LIVE badge
  (`CargoSearchHit.isLive`, `CargoYouTubeResultRow.isLive`, `CargoYouTubeVideoDetail.isLive`). It has Play now
  only. It has no Get, no length and no age. Upcoming broadcasts stay hidden.
- yt-dlp resolves a live video to YouTube's HLS media playlists: one H.264 video playlist (up to 1080p) and
  one AAC audio playlist. Their URLs are tied to the resident's IP address, so the resident proxies them.
  Under the existing play session it serves its own master playlist, rewritten media playlists, and each
  segment, which it fetches from YouTube at the request. It runs no ffmpeg and no transcode. A segment keeps
  a stable name from its media sequence number (`live-v-<n>.seg`). After HTTP 403 the resident reads the
  video again once and tries once more, as for a finished video.
- The session has no length, no resume position and no watched mark (`CargoRemotePlaybackSession.isLive`).
  The iPhone player shows a LIVE badge and no seek bar or skip buttons. The Apple TV player is the system
  player, which shows its own live state.
- No DVR: the player gets only the window that YouTube keeps in the playlist.
- `cargoctl youtube play` works for a live stream. `cargoctl youtube get` still refuses it.

## Not now

- Moving Put.io transfers and sync jobs onto `CargoDownloadJob`.
- Playlists, captions in Play now, 4K, DVR (rewind) in a live stream.
- Search through yt-dlp without an API key.

## Hand steps for mz

- Create a YouTube Data API v3 key in Google Cloud and paste it into Cargo
  Settings on the resident.
- On the resident Mac: `brew install yt-dlp deno ffmpeg`.
