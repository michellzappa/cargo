---
owns:
  - Sources/Cargo/Services/CargoHLSPlan.swift
  - Sources/Cargo/Services/CargoVODHLS.swift
  - Sources/Cargo/Services/CargoContainerIndex.swift
  - Sources/Cargo/Services/TheaterMediaEngine.swift
  - Sources/Cargo/Services/CargoPlaybackService.swift
  - Sources/Cargo/Models/TheaterModels.swift
  - Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoStreamPlan.swift
  - Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoHLSVariant.swift
  - Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoSegmentCut.swift
verified: 2027-01-02
---

# How Cargo works

Cargo is a local-first movie, TV, and YouTube library for Mac, iPhone, and Apple TV. Instead of running a cloud backend or asking you to sign in to a Cargo account, one Mac runs Cargo as the home base and your other Apple devices connect to it.

## The resident and your screens

One Mac acts as the **resident**. It holds your media drive, your API keys in macOS Keychain, conversion and download tools (`ffmpeg`, `ffprobe`, `yt-dlp`, `deno`), and the local server that coordinates everything.

Your iPhone, your Apple TV, or a second Mac pair with that resident over your local network or Tailscale. None of those screens store provider keys or read the drive directly. The resident handles every external request and streams video to each screen.

A screen learns of a change by long poll. It asks `GET /v1/events?since=<revision>&wait=25`. The resident holds the request until its revision moves or 25 seconds pass, then answers with the new snapshot or with `changed: false`, and the screen asks again. While something plays, a screen that sends the `epoch` of its last answer gets a small update with the players and saved positions instead of a snapshot. A resident that predates `wait` answers at once, so the screen pauses its old poll interval between calls and never spins. A separate loop keeps the presence lease alive.

```text
           External services (only what you enable)
           TMDB · OMDb · OpenSubtitles · TheIntroDB / IntroDB
           SponsorBlock · IMDb · Wikidata · YouTube Data API · Put.io · Chill
                                     |
                                     v
  +------------------------------------------------------------------------+
  | Mac resident                                                           |
  |                                                                        |
  |  Media drive (Movies, TV Shows, Shelves, YouTube, _Inbox)              |
  |  Keychain (keys and per-device tokens)                                 |
  |  Tools (ffmpeg, ffprobe, yt-dlp, deno)                                 |
  |  Control API (:39817)                      Theater server (:39818)     |
  +------------------------------------------------------------------------+
             |                                             |
      LAN or Tailscale                     Tailscale Funnel (:443) or reverse proxy
             |                                             |
             v                                             v
   iPhone · Apple TV · 2nd Mac                   Browser (/watch/<token>)
   cargoctl · cargo-mcp
```

## Three network layers

Cargo separates private device control, Apple TV wake, and public browser sharing so each stays isolated:

1. **Paired devices (port `39817`).** Paired Macs and iPhones connect with a `cargo://pair` link. Apple TVs show a 6-digit code and QR code, which you approve on the Mac, in `cargoctl`, or with a paired iPhone that already holds its own device token (the legacy shared token cannot approve or deny screens). Each paired iPhone and Apple TV gets its own token (stored hashed on the resident), so you can revoke one device without disconnecting the others. By default, the Control API listens only on loopback (`127.0.0.1:39817`) until you enable Local network in **Settings → Network and access**. Network can also be **Off**: no other device gets an answer, and Cargo on the Mac and `cargoctl` keep working. A request with a missing or wrong token counts as a failed sign-in. Settings → Network and access and `cargoctl status` show the count and the latest ones (time, address, route, never the token).
2. **Apple TV wake (Companion pairing).** Optional pairing between the resident Mac and each Apple TV using a 4-digit PIN. When you send Play to an offline or sleeping Apple TV screen, the resident wakes that Apple TV and opens Cargo on it.
3. **Theater (port `39818`).** A separate HTTP server for expiring single-title browser links (`/watch`). When exposed through Tailscale Funnel (on port `443`) or your own reverse proxy, visitors can watch only the shared link without reaching the Control API on port `39817`.

## Three ways media enters your library

You do not need Put.io or Chill to use Cargo.

- **Existing local folders and video shelves:** Choose your media folder in **Settings → Library**. Cargo indexes Movies, TV Shows, and local video shelves without moving or renaming existing files, adds metadata and posters from TMDB (or frame thumbnails and durations for local video shelves), pre-scans the key frames of each file it has to remux (also an MP4 with a subtitle file), and checks file health in the background.
- **YouTube and extension video sources:** Search YouTube or browse Cargo's private on-resident **YouTube Discover** mix, stream any video or live stream with **Play now**, **Get** videos to the `YouTube` shelf with thumbnails and captions, or **Follow** channels for new uploads. Registered `cargo.ext.v1` extensions with `videoSources` feed the same Discover mix, Live Now row, search, and resident-relayed **Play now** (HLS proxy, MP4/WebM segmentation, and external WebVTT captions).
- **Optional Put.io and Chill acquisition:** Find a title in Discover, your Watchlist, or Import from Link, send a release from Chill to Put.io with **Get**, let the resident download and verify it into `_Inbox`, and organize it into your Library with subtitles.

```text
  Your existing SSD files ----------------------------------+
                                                            v
  YouTube (Discover/Search/Follow) -> yt-dlp -> YouTube shelf -> Library -> Watch & Resume
                                                            ^                   |
  Discover / Watchlist / Link -> Get -> Put.io -> _Inbox ---+                   v
     (TMDB, Chill)                    (.part + verify)           Trash <- Leaving Soon
                                                               (Keep Forever or Theater protects)
```

Why `_Inbox` and `Leaving Soon` exist:

- **`_Inbox` keeps unfinished or unclear files out of your Library.** Downloads write to `.part` files first and are verified before Cargo removes the remote copy. Unrecognized filenames stay in `_Inbox` with an explanation so you can organize or skip them.
- **`Leaving Soon` keeps clean-up predictable.** When watched clean-up is enabled, finished titles wait a set number of days, appear in Leaving Soon for 7 days, and can be protected with **Keep Forever** (or shelf-level **Keep Titles**).

## How library files play on iPhone and Apple TV

iPhone and Apple TV play a Library movie or episode with AVPlayer. The resident decides how to serve the file. Each screen sends the formats its player decodes with the playback request: HEVC, HEVC Main 10 (10-bit), Dolby Vision and Dolby Digital (AC3 and EAC3). A current iPhone and an Apple TV 4K send all four, if VideoToolbox reports a Dolby Vision decoder. Apple TV HD has no HEVC decoder and sends only Dolby Digital. An older Cargo app sends nothing, and the resident then uses the rules for an older client in the tables below. This section comes from reading the resident code on 2026-12-07. It is not a table of device tests. The `cargoctl playback check` command shows the real mode, codecs and decode problems for one title, as a current iPhone or Apple TV gets it. `--legacy` shows it for an older client. The check decodes with the source time base, so the uneven frame lengths of a copied Matroska file do not count as a problem.

The resident reads the first video stream and the first audio stream with `ffprobe`. It picks one of six modes:

| Mode | What the resident does |
|---|---|
| `direct` | Sends the file as it is, with byte ranges. No `ffmpeg`. |
| `vod-hls` | Copies the H.264 video into MPEG-TS HLS segments. Cargo reads the key frames once, then publishes one finished playlist, so the scrub bar and seeking work. |
| `vod-hls-fmp4` | Copies the HEVC video into fragmented MP4 HLS segments, tagged `hvc1`, with one init segment. Same key frames and finished playlist as `vod-hls`. AVPlayer does not play HEVC from MPEG-TS. When AC-3 or E-AC-3 audio starts after the first segment, the segments before it have no audio track, and the first segment with audio writes the init segment. |
| `vod-hls-dovi` | Copies HEVC with its Dolby Vision record into fragmented MP4 HLS segments. Profile 5 is tagged `dvh1`. Profile 8 stays `hvc1`, so a screen that shows only HDR10, SDR or HLG still plays the base layer. Same key frames and finished playlist as `vod-hls`. When AC-3 or E-AC-3 audio starts after the first segment, the segments before it have no audio track, and the first segment with audio writes the init segment. |
| `hls` | Copies H.264, but `ffmpeg` writes its own playlist. This is the fallback for H.264 when Cargo cannot get the key frames in 40 seconds. |
| `transcode` | Re-encodes the video to H.264 in 4-second HLS segments, using VideoToolbox and falling back to `libx264`. HEVC and Dolby Vision fall back to it when Cargo cannot get the key frames. |

`hls` and `transcode` run one `ffmpeg` for the whole file. When no screen asks for that stream for 60 seconds, Cargo suspends the run, and the next request lets it go on. A request that waits for the first segment counts as a request the whole time. So a player that dies without closing does not leave a conversion running.

Cargo takes the key frames from the index inside the file: the sample tables of an MP4 or the `Cues` of an MKV. It reads a small part of the file, not all of it. In an MKV it also checks that each segment starts where a decoder can start. When a file has no index that Cargo can use (MPEG-TS, a damaged file), `ffprobe` reads every video packet instead, which takes as long as reading the whole file.

In `vod-hls`, `vod-hls-fmp4` and `vod-hls-dovi` each segment is its own `ffmpeg` run. The video runs from one key frame to the next. Copied audio is cut half an audio packet before each key frame, on a half millisecond, and the end of one segment is the start of the next, so each audio packet lands in exactly one segment. `CargoSegmentCut` in CargoRemoteKit holds this rule. The video packet limit is a bit-stream filter, not `-frames:v`: with `-frames:v`, `ffmpeg` stops the output at the end of the last video frame and drops the audio packets that cross the next key frame. Encoded audio (AAC stereo) starts at the key frame and stops at the next one. Each run adds one AAC priming frame (about 21 ms) before the segment start, and the timestamps account for it. Each run drops the chapters of the source (`-map_chapters -1`): in fragmented MP4 they would become a text track in the init segment, and AVPlayer rejects it with `-12862`.

### Video and container

| Source | Current iPhone and Apple TV 4K | Older client, Apple TV HD |
|---|---|---|
| MP4, M4V or MOV with H.264 video | `direct` | `direct` |
| MP4, M4V or MOV with HEVC tagged `hvc1` | `direct` | `transcode` |
| MP4, M4V or MOV with HEVC tagged `hev1` | `vod-hls-fmp4` (retagged `hvc1`) | `transcode` |
| MKV, AVI, WebM, TS, MPEG or WMV with H.264 video | `vod-hls` | `vod-hls` |
| MKV, AVI, WebM, TS, MPEG or WMV with HEVC video | `vod-hls-fmp4` | `transcode` |
| MP4, M4V or MOV with Dolby Vision tagged `dvh1` (profile 5 or 8) | `direct` | `transcode`, or `vod-hls-fmp4` (retagged `hvc1`) for profile 8 on a screen with HEVC but without Dolby Vision |
| HEVC with Dolby Vision profile 5 | `vod-hls-dovi` (tagged `dvh1`) | `transcode` |
| HEVC with Dolby Vision profile 8.1, 8.2 or 8.4 | `vod-hls-dovi` (stays `hvc1`) | `transcode`, or `vod-hls-fmp4` on a screen with HEVC but without Dolby Vision |
| HEVC with Dolby Vision profile 7 | `vod-hls-fmp4` (base layer only) | `transcode` |
| Any other video codec (AV1, VP9, MPEG-2, MPEG-4, VC-1) | `transcode` | `transcode` |
| Interlaced H.264 with each field stored as its own picture (broadcast recordings), when it does not play `direct` | `transcode`, deinterlaced to one picture per field | the same |

10-bit HEVC needs the Main 10 decoder, and HEVC with an unknown bit depth counts as 10-bit. Dolby Vision needs HEVC, Main 10 and Dolby Vision on the screen. Dolby Vision profile 5 has no HDR10 or SDR base layer, so a screen without Dolby Vision gets the transcode (a plain copy would show wrong colors). Profile 8 has an HDR10, SDR or HLG base layer: a screen without Dolby Vision gets that layer as plain HEVC. The Dolby Vision record goes into the init segment only with `ffmpeg -strict unofficial`. A transcode of a 4K HEVC file re-encodes it to H.264 (VideoToolbox at 6 Mbit/s, or `libx264` if that fails). If `ffprobe` is missing, the resident knows only the extension: MP4, M4V and MOV files play `direct`, and every other file goes to `transcode`.

### Audio

Audio decides the mode only for `direct`. Elsewhere it changes how the audio is made.

| Audio codec | MP4, M4V, MOV with `direct` video | `vod-hls` | `vod-hls-fmp4` and `vod-hls-dovi` | `hls` and `transcode` |
|---|---|---|---|---|
| AAC | `direct` | Copied | Copied when stereo or mono, otherwise AAC stereo | Copied when stereo or mono, otherwise AAC stereo |
| MP3 | `direct` | Copied | AAC stereo | AAC stereo |
| AC3 and EAC3 | `direct` for a client that takes Dolby Digital, otherwise `vod-hls` with the audio copied | Copied | Copied for a client that takes Dolby Digital, otherwise AAC stereo | AAC stereo |
| DTS, TrueHD, FLAC, Opus, Vorbis, other | `vod-hls`, audio AAC stereo | AAC stereo | AAC stereo | AAC stereo |

"AAC stereo" is AAC at 192 kbit/s with two channels. Apple TV passes AC3 and EAC3 to the receiver. `vod-hls`, `vod-hls-fmp4`, `vod-hls-dovi`, `hls` and `transcode` carry one audio track. It is the first track of the file, unless the session request names another (`audioTrack`). The session lists the tracks of such a file (`audioTracks`), and the table above applies to the chosen one. With `direct`, AVPlayer has the whole file and picks among its tracks itself.

### Master playlist

Every HLS mode serves a master playlist with one variant. The variant names its codecs (`CODECS`) and its dynamic range (`VIDEO-RANGE`), so AVPlayer picks the decoder and the HDR or Dolby Vision path before it loads a segment. `CargoHLSVariant` in CargoRemoteKit makes the names from the `ffprobe` profile, level, color transfer and Dolby Vision record. `direct` has no playlist. A YouTube stream has no `CODECS`.

YouTube **Play now** uses its own mode, `youtube-relay`: the resident relays YouTube's HLS (H.264 up to 1080p, AAC audio) to the screen with no FFmpeg, because the YouTube URLs work only from the resident's address. A video without YouTube HLS gets FFmpeg segments instead.

| Mode | `CODECS` video | `CODECS` audio | `VIDEO-RANGE` |
|---|---|---|---|
| `vod-hls`, `hls` | `avc1` from the source profile and level, like `avc1.640029` | The copied codec (`mp4a.40.2`, `ac-3`, `ec-3`, `mp4a.40.34`) or `mp4a.40.2` for AAC stereo | From the source transfer: `PQ`, `HLG` or `SDR` |
| `vod-hls-fmp4` | `hvc1` from the source profile and level, like `hvc1.2.4.L153.B0` | Same | Same |
| `vod-hls-dovi`, profile 5 | `dvh1.05.LL` (`LL` is the Dolby Vision level) | Same | `PQ` |
| `vod-hls-dovi`, profile 8 | The `hvc1` base layer, plus `SUPPLEMENTAL-CODECS="dvh1.08.LL/db1p"` (`db2g` for 8.2, `db4h` for 8.4) | Same | `PQ`, `SDR` for 8.2, `HLG` for 8.4 |
| `transcode` | `avc1.64001F` to 720p, `avc1.64002A` to 1080p, `avc1.640034` above | Same | From the source transfer: `ffmpeg` keeps the color tags |

When the resident cannot name one of the codecs (an unknown profile or level, or a codec like TrueHD that is copied nowhere), it leaves `CODECS` out: a wrong `CODECS` stops playback, a missing one does not. `VIDEO-RANGE` is always there.

### Subtitles

| Subtitle | Behavior |
|---|---|
| Sidecar `.srt` or `.vtt` of the video (beside it or in `Subs`, see [which files count](discover-and-watching.md)) | Cargo converts SRT to WebVTT and serves it as an HLS track. Any sidecar forces HLS, even for a file that could play `direct`: an MP4 with H.264 and AAC and a sidecar goes to `vod-hls`, and an MP4 with HEVC tagged `hvc1` and a sidecar goes to `vod-hls-fmp4`. A Dolby Vision MP4 with a sidecar goes to `vod-hls-dovi`. |
| Embedded text track (SubRip, ASS, SSA, WebVTT, `mov_text`) | In HLS, `ffmpeg` extracts it to WebVTT on first request. In `direct`, AVPlayer reads the tracks the MP4 holds. ASS and SSA lose their styling. |
| Embedded picture track (PGS, VobSub, DVB) | Not offered. Cargo does not burn subtitles into the video. |
| Sidecar `.ass`, `.ssa` or `.sub` | Not found. Cargo looks only for `.srt` and `.vtt`. |

The playlist names each track with its language and its file name, or "in video". The iPhone and Apple TV players list these names in **All Subtitles**.

If the resident cannot read the first segment time of an `hls` stream, it drops the subtitle tracks of that session.

### When `ffmpeg` is missing

Only `direct` files play. Any other file fails with "Cargo cannot play this file on iPhone. Install FFmpeg on the resident Mac to remux or transcode it." A sidecar subtitle next to a `direct` file is ignored.

The resident counts `vod-hls`, `vod-hls-fmp4`, `vod-hls-dovi` and `hls` as "Remux to HLS" and `transcode` as "Transcode to HLS" in the active stream list. The `playback-health` log names the mode of each new stream ("stream opened"), with the codecs and the formats the screen decodes, and every stall line names it too. Mac plays library files in the default player, so none of this applies there.

## Which screen does what

Cargo gives each surface one clear job rather than putting every setting on every screen.

| Surface | Job | Owns | Leaves to other surfaces |
|---|---|---|---|
| **Mac** | Run Cargo | The media drive, all resident settings (Put.io, Chill, YouTube, shelves, services, clean-up rules, Theater, Following, pairing, revoking devices, Calendar feed), Inbox, History, File Health, Disk details, YouTube **Play now** window, sends movies and episodes to Cargo screens | Built-in movie/TV player with track picker, Skip Intro, and SponsorBlock (Mac opens local files in your default player) |
| **iPhone** | Remote and curate | Discover (Movies, TV, YouTube), Watchlist, Import from Link and Safari Share extension (including YouTube links), title, video and channel pages, Now Playing (defaults to an open Apple TV), acts as a remote screen while its player is open, Handoff, Library with real folder browsing and video shelf sections, playback with Skip Intro and SponsorBlock | Creating shelves, changing resident automation rules or clean-up settings |
| **Apple TV** | Watch | Instant Home from saved snapshot (Continue Watching, Recently Added, Leaving Soon, `For You` YouTube row, shelves with folder browsing and video shelf sections), Discover with My services and TV networks, Search (Titles and YouTube), Get, Play now, Trailers, system player with Skip Intro, SponsorBlock, resume and track picking, Library Trash with Undo, YouTube Discover Seeds in Settings, Top Shelf | Resident settings beyond pairing and YouTube Discover Seeds, Inbox, Watchlist management beyond Cargo saves, Theater management, Health lists, Disk view |
| **`cargoctl` and `cargo-mcp`** | Script and automate | Every capability first: snapshots, Discover, Watchlist, Viewing history, Import from Link, My services, YouTube, Shelves, Disk, Clean-up, Health, Following, Calendar feed, Digest, Tonight picker, Theater, Playback diagnostics, Skip markers, Trivia, Handoff, Pairing, Device tokens, Wake, Settings, Logs | Visual poster browsing |

See [Features by surface](../FEATURES.md) for the exact per-surface feature table.

## Rules that explain Cargo's behavior

A few deliberate rules shape how lists and files behave:

- **Watchlist, Watched, and Not Interested are mutually exclusive.** Marking a title **Watched** removes it from your Watchlist. Marking **Not Interested** removes it from both Watchlist and Watched (including imported IMDb Watchlist rows). Discover hides Watched and Not Interested titles by default (toggle **Show Watched** to bring watched titles back, except ended series watched to the end).
- **IMDb Watchlist is intake; Dismiss is local.** Cargo never edits your IMDb list. Using **Dismiss** on an imported title hides it in Cargo lists until IMDb adds it again after that date (Search still shows everything).
- **Trashing a Library item hides it from the Watchlist.** Moving a Library title to Trash hides it from your Watchlist until you save it again or add it on IMDb after that date.
- **Viewing history outlives the file.** Cargo matches viewing history by IMDb or TMDB ID and episode (and `videoID` for YouTube), so removing media and re-adding it later reconnects your watch history.
- **Shelves route only new files.** Custom shelves match TMDB genres when Cargo organizes a new file from `_Inbox`. Cargo never moves files already in your Library on its own; use **Move to Shelf** on Mac or `cargoctl shelves move` (which also moves downloaded YouTube videos between video shelves). **Keep Titles** exempts a shelf from watched clean-up, and **Show in All and Home** controls whether a shelf appears in iPhone All, Apple TV Home rows, and Top Shelf.
- **Keep Forever appears when it matters.** **Keep Forever** shows in a title menu only while the title is in the Leaving Soon window (or already kept, where the menu shows **Allow Clean-up**).
- **My services tracks availability without prices.** Selecting your streaming services highlights where titles stream on title pages and groups your Cargo Watchlist by availability.
- **One viewer, no accounts.** Cargo tracks one Watchlist, one resume state, and one watched history for the resident. There are no user accounts or separate viewer profiles. YouTube Discover builds its mix privately on the resident with an API key only (no Google login or browser cookies).
- **Get is manual.** Adding a title to your Watchlist never starts a download on its own. Downloads start only when you select **Get** (or follow a series, feed, or YouTube channel).

## Glossary

| Term | Meaning |
|---|---|
| **Resident** | The Mac installation that holds the library folder, Keychain credentials, conversion tools, and local HTTP API. |
| **Controller** | A paired iPhone, second Mac, or `cargoctl` client sending commands to the resident. |
| **Screen** | A device that plays media and reports player state, such as an Apple TV or an iPhone with its player open. |
| **Source** | An external searcher or downloader registered on the resident, such as Chill, Put.io, or YouTube. |
| **Get** | The title or video action that fetches a movie, season, episode (via Chill + Put.io), or YouTube video (via `yt-dlp`) into your Library. |
| **Play now** | Streams a YouTube or extension video or live stream directly through the resident without downloading it to the library. |
| **`_Inbox`** | The staging folder inside your library root where Put.io downloads land as `.part` files and wait to be verified and organized. |
| **Shelf** | A folder beside `Movies` and `TV Shows` (such as `Documentaries`, `YouTube`, or a local video shelf) with its own icon, sort order, and clean-up options. |
| **Keep Forever** | A flag on a Leaving Soon title that stops automatic watched clean-up from moving it to Trash. |
| **Leaving Soon** | The 7-day window before a watched title moves to Trash, surfaced in notifications, Apple TV Home, and iPhone Library. |
| **Theater** | Cargo's isolated HTTP server for creating expiring, view-capped browser links to a single movie, episode, or folder. |
| **My services** | Your list of streaming services in your resident's region, marked on title pages and Watchlist availability groups. |
| **Following** | Series, RSS/Atom feeds, and YouTube channels that Cargo checks for new releases or uploads. |
| **Seed** | A topic, YouTube channel, or playlist you inject into the private YouTube Discover mix. |
| **Not Interested** | A mark that hides a title from Discover (or a video from YouTube Discover) and clears Watchlist and Watched state for movies and series. |
| **Episode ledger** | Per-episode tracking state for series you follow. |
| **Episode code** | How every screen names an episode: `S2 E4` is season 2, episode 4. File names, release names and the calendar feed UID keep `S02E04`. |

## Next steps

- Follow [Setup](setup.md) to configure your Mac resident and pair your screens.
- Read [Library and automation](library-and-automation.md) for `_Inbox`, Shelves, File Health, and clean-up rules.
- Read [Discover, watching and Theater](discover-and-watching.md) for Discover, YouTube, playback, Skip Intro, Handoff, and browser sharing.
- Read [CLI and MCP](cli-and-mcp.md) for `cargoctl` and `cargo-mcp`.
- Read [Privacy and troubleshooting](privacy.md) for Keychain storage, network boundaries, and fixes.
