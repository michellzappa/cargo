# Library and automation

Cargo is designed so you can leave your library on an external drive and trust background tasks not to lose media, overwrite existing files, or delete something before it is verified.

## Library layout and naming

Cargo stores your library root as a security-scoped bookmark in **Settings → Library** and treats whatever is already on the drive as the source of truth. It never rearranges existing folders or renames files already in your library.

Supported video extensions are `avi`, `m4v`, `mkv`, `mov`, `mp4`, `mpeg`, `mpg`, `ts`, `webm`, and `wmv`.

When Cargo organizes a new file from `_Inbox`, it cleans release tags and places it into clean paths like these:

```text
Movies/Movie Title (2026).mkv
TV Shows/Series Title (2026)/Season 01/Series Title (2026) - S01E02.mkv
```

A new episode goes into the existing folder of the same series when the years agree or one side has no year.

Conservative rules prevent bad guesses:

- **Movies** require a release year in the cleaned filename.
- **TV episodes** require an episode marker such as `S01E02`.
- **Ambiguous files** (no year and no episode marker, or unsupported formats) stay in `_Inbox` with an explanation so you can review, organize, or skip them.
- **No silent overwrites:** If the destination path already exists on the drive, Cargo leaves the file in `_Inbox` instead of replacing it.

## Shelves and local videos

Under **Settings → Library → Shelves**, `Movies` and `TV Shows` are the built-in shelves (`Movies` and `TV Shows` folders by default), and `YouTube` is added by default. You can add custom shelves for special-interest folders under the same library root, such as `Documentaries`, `Music`, or local video folders such as `Practice`.

Each custom shelf defines:

- **Icon:** An SF Symbol shown in the iPhone/iPad shelf bar, the Apple TV sidebar, and the Mac shelf pills.
- **Name:** Display label across Mac, iPhone, and Apple TV.
- **Folder:** Directory name under the library root. Renaming the folder field later does not rename an existing directory on disk.
- **Takes:** `Movies`, `TV Shows`, `Both`, or `Video` (local non-TMDB video folders).
- **Genres:** One or more TMDB genres for automatic routing when organizing new files from `_Inbox`.
- **Options:**
  - **Show in All and Home:** Turn off to keep a specialty shelf (such as `Practice`) out of the iPhone **All** Library scope, the Apple TV **On Your Watchlist** and **Recently Added** Home rows, and the Top Shelf. (Continue Watching and Leaving Soon still show active titles.)
  - **Keep Titles:** Exempt every title on the shelf from automatic watched clean-up.
  - **Sort order:** Set per-shelf sorting (`Default`, `Added`, `Oldest`, `Title`, `Year`) across Mac, iPhone, and Apple TV.

How shelf routing and browsing work:

- **New files only:** When Cargo organizes a file from `_Inbox`, it routes by TMDB genre. If a title matches both a `Music` genre shelf and another shelf (such as `Documentaries`), Cargo checks filename keywords and TMDB keywords so concert films, operas, ballets, and live performances go to the Music shelf while music documentaries go to the other shelf.
- **Existing titles stay put:** Cargo never moves titles that are already in the library on its own. To move a movie, series, or downloaded YouTube video on Mac, preview and confirm **Move to Shelf** (or run `cargoctl shelves move <library-id> <shelf-id|default> [--yes]`). Companion files such as movie subtitles and `.cargo-video.json` sidecars move with the video. Videos have no built-in folder (so `default` is refused for videos), local non-YouTube videos stay put to keep their path ID, and moves never overwrite an existing destination or touch a title held by active Theater links.
- **Library filter and rows (Mac, iPhone):** The filter menu has **Hide Watched** and **Show Only** (**Incomplete**, **Unmatched**, **Leaving Soon**, **Health**, **Better Version**). **Better Version** lists the movies whose probed file is below your quality profile (Mac Settings, Automation, Quality profile, or `cargoctl quality set`). A title that a Theater link holds, or that Cargo has not read yet, stays out. On the Mac it sits next to the Movies, TV Shows and shelf pills. On Mac and iPhone the selected pill is yellow with black text. Every row has one detail line ("Movie · 1995 · 2.1 GB · Added 3 Dec 2026", seasons and episodes for a show, channel and length for a video) and one badge, in this order: Trash pending, Leaving Soon, file health, Unmatched, Incomplete, Complete. A row never shows a folder path.
- **Film List filter and unwatched rows:** The filter menu also has **Film List** (Criterion Collection, Letterboxd Top 500, IMDb Top 250), which orders the Library by rank. The Movies list on the Mac and the All scope on the iPhone show an **Unwatched:** row per list. See [film lists](discover-and-watching.md#film-lists).
- **Folder browsing and video shelf layout:** On iPhone and Apple TV, movie and TV shelves show real subfolders inside the shelf (the Mac Library lists them flat). Video shelves (`YouTube` and local video shelves) use a shared adaptive layout across Mac, iPhone, and Apple TV: up to 24 videos show one newest-first grid, while larger shelves switch to **Continue Watching**, **New** (unwatched, added in the last 14 days), one row per channel with 3 or more videos (newest upload first), **Other Channels**, and **All Videos** with a sort bar (`Newest`, `Oldest`, `Unwatched`, `Longest`). Channel headers open a Library channel page with count, sort bar, downloaded videos, **Follow**, and a link to the YouTube channel page. Watched YouTube videos are dimmed with a check, and the video menu includes **Mark Watched** / **Mark Unwatched**.
- **Fix Match (Mac, iPhone, `cargoctl`):** A movie or series that Cargo matched to the wrong TMDB title, or did not match (**Unmatched**), gets **Fix Match** in its Library row menu and in the title page **More** menu. The sheet searches TMDB with the title from the file name, and also takes a pasted IMDb or TMDB ID or link. **Use This Match** stores the pick on the resident: the poster, the title page and the watched state follow at once, and rescans, misses and relaunches keep it. The pick belongs to the library item, so a renamed file loses it. **Reset Match** in the same sheet goes back to the automatic lookup. Viewing history keeps the IDs it already has. Apple TV has no Fix Match.
- **Local video shelves:** Shelves with media `Video` hold local videos that are not YouTube downloads (no TMDB match, no `videoID`). After each scan, Cargo probes durations and extracts a frame thumbnail at 25% of the length (up to 90 seconds in) into the Mac's local cache, never modifying your media drive. Local video shelves keep no watched state or clean-up.
- **YouTube shelf:** Downloaded YouTube videos go to `YouTube/<Channel>/<Title> [<videoID>].mp4` with a `.jpg` thumbnail, a `.cargo-video.json` metadata sidecar, and `<name>.<lang>.srt` captions when available.
- **Safe shelf removal:** You cannot remove a shelf that still holds titles. Removing an empty shelf leaves its folder on your SSD.

## Staging (`_Inbox`), Skip, and download verification

When Cargo downloads a completed video from Put.io:

1. Each file gets its own subfolder under `_Inbox` by Put.io file ID so identical filenames from different releases never collide.
2. Downloads stream to `<name>.part` using HTTP `Range` requests and rename to the final filename only after the transfer finishes. Interrupted downloads re-queue automatically (up to 8 attempts) and resume from the partial file.
3. Before Cargo deletes the Put.io copy, it runs three checks on the local file:
   - **Byte size** matches Put.io's reported size (unknown remote size fails verification).
   - **Container header** starts with valid magic bytes for the file extension (for example EBML for `.mkv`/`.webm`, ISO media box for `.mp4`/`.m4v`/`.mov`, RIFF/AVI for `.avi`).
   - **CRC32 checksum** matches Put.io's CRC32 when Put.io provides one.

Any program can hand a video to Cargo through `_Inbox`:

1. Write the file as `<name>.part` and rename it to its final name when it is complete. Cargo ignores `.part` files.
2. Put subtitles beside the video: `<same-stem>.srt`, `<same-stem>.vtt`, `<same-stem>.<lang>.srt` or `<same-stem>.<lang>.vtt` (one or two short labels, such as `en`, `pt-BR` or `en.forced`). When Cargo organizes the video, the subtitles move with it and take its new name (`Movie (2001).en.srt`). A subtitle never overwrites a file that is already there. A video with no subtitle beside it gets the automatic subtitle after Cargo organizes it (see **Fetch subtitles after organizing** below).
3. Run `cargoctl inbox scan` (or the `cargo_inbox` tool with `action: scan`, or `POST /v1/inbox/scan` with the resident token) to make Cargo look now instead of waiting for the next cycle. The answer lists the files that Cargo organized, the files that wait for review and the files that failed. With **Organize and rename Inbox media** off, the scan only reports.

If a file waiting in `_Inbox` is unwanted or cannot be matched, you can **Skip** it in Mac, iPhone, or via `cargoctl inbox skip <id>`, which moves the waiting file to macOS Trash and removes its Inbox entry. When the file is already gone, Skip removes the entry alone. A file that no job covers (for example one an extension wrote) shows under **Other Files** on the iPhone and on a Mac in remote client mode. Both clients can **Organize** it (when Cargo can name it) and **Skip** it. The resident resolves the file from its ID and refuses any ID that is not in its listing or that resolves outside `_Inbox`.

**Replace.** An Inbox movie that beats the file of the same title in the Library (more resolution, or Dolby Vision or HDR10 over SDR, by the probed format and your hardware quality profile) shows the line "Replaces your 1080p file" and a **Replace** button on Mac and iPhone, and `cargoctl inbox replace <id>`. Replace moves the old video and its subtitle files to the macOS Trash, organizes the new file into the same place, and fetches subtitles again. Undo within 6 seconds cancels it, and the old file stays in the Trash until you empty it. Cargo never replaces a file by itself. It refuses while a screen plays the old file, a Theater link holds it, or it waits in the Trash queue.

## The automation dial

**Settings → Automation → Background cycle** lets you enable or pause each Put.io pipeline stage individually:

1. **Sync new completed Put.io media:** Queue and download newly completed video files from Put.io into `_Inbox`.
2. **Ask Put.io to unpack archives (rar releases):** Request remote archive extraction on Put.io when a transfer contains packed archives.
3. **Organize and rename Inbox media:** Move verified, unambiguously named videos out of `_Inbox` into `Movies`, `TV Shows`, or a matching shelf.
4. **Delete Put.io file after verified local copy:** Remove the remote file (and any empty Put.io parent folders) only after local verification passes. Remember that items in Put.io's Trash still count against your Put.io storage quota until you empty Put.io Trash under **Settings → Sources**.
5. **Remove Inbox sidecars and empty folders:** Clean up ignored non-video files (`.nfo`, samples, archives) and empty nested folders in `_Inbox` once no video files or subfolders remain inside them. `_Inbox` itself is preserved.
6. **Clear finished transfers from Put.io after each cycle:** Clean completed entries from Put.io's transfer list.
7. **Fetch subtitles after organizing:** Save Put.io's subtitle for the file if present, otherwise search OpenSubtitles through EasySubs (file hash first, filename second). This applies to downloads and to files from `_Inbox`. A subtitle miss or error never fails an import. History says **No subtitle** for a file that got none, also when OpenSubtitles is not set up.
   - **Daily retry:** a new episode often has no subtitle yet. Once a day, Cargo searches OpenSubtitles again for movie and episode files added in the last 14 days that have no subtitle, at most 10 files per run, newest first. The retry needs OpenSubtitles set up and the library volume online. The first cycle after Cargo starts also runs it.

## Undo instead of pop-up dialogs

When you delete a transfer, Put.io file, Inbox item, Library title (on Mac, iPhone, or Apple TV), subscription, Theater record, YouTube Discover item, or viewing entry, Cargo hides it immediately and shows a **6-second Undo toast** instead of blocking you with a confirmation sheet. Irreversible operations (**Revoke Link** in Theater, **Clear Activity**, and **Empty Trash** on Put.io) keep a confirmation dialog.

## Watched clean-up, Leaving Soon, and Keep Forever

Cargo can automatically reclaim SSD space once you finish watching a title. Configure it in **Settings → Automation → Library clean-up** (off by default, 30-day wait, configurable from `1` to `365` days).

How Cargo decides a title is due:

- **Movies:** Due `waitDays` after you finish watching the movie.
- **TV series:** Due `waitDays` after every episode currently on the SSD has been watched.
- **YouTube shelf videos:** Due `waitDays` after you finish watching the video.
- **Grace period:** A title never leaves earlier than `waitDays` after the date clean-up was enabled (`cleanupActiveSince`), so turning clean-up on does not immediately clear old viewing history.
- **Guards:** Cargo never touches titles with no viewing events, never touches unmatched files or local non-YouTube video shelves, never runs while the SSD is offline, and skips titles on a **Keep Titles** shelf or marked **Keep Forever**. Active Theater links (links not revoked and not expired) hold Trash moves, Watched clean-up, and Move to Shelf until the last link expires or is revoked.

How you get notice before anything moves to Trash:

- **Leaving Soon (7-day window):** Any title scheduled to leave in the next 7 days appears in the **Leaving Soon** row on Apple TV Home, under **Show Only → Leaving Soon** in the Library filter menu on Mac and iPhone, with a leave-date line on title pages, and in a daily macOS notification naming each title once.
- **Keep Forever:** Available in title menus (and on the Leaving Soon line) while a title is in the Leaving Soon window, or run `cargoctl cleanup keep <library-id>`. Once kept, the menu switches to **Allow Clean-up**.
- **Pending Trash:** Inspect or cancel pending library trash items in Mac and iPhone Pending Trash menus or via `cargoctl pending-trash` / `cargoctl trash cancel`. Held items show a Theater hold summary (holding link count and last end date, or held until revoked). While a title waits for the Trash, it leaves the Library lists, Continue Watching, Leaving Soon, the Top Shelf, search, the digests and `cargoctl library`. Cancel the request to bring it back.

## Viewing history durability

Cargo stores viewing history by IMDb or TMDB ID and episode (`CargoViewingEvent`). Deleting media from the SSD or rescans never erase viewing history, and adding the title back later reconnects it. You can correct the date or remove an entry on Mac, iPhone, or via `cargoctl watched date` and `cargoctl watched remove`.

## Background MKV key-frame pre-scan

After each library scan, Cargo runs a background pass that saves the key frames of the files that need remuxing. It reads them from the index inside the file, and uses `ffprobe` to read the whole file only when there is none. It works on the newest titles first, so seeking works immediately on first play on iPhone and Apple TV. If a playback session starts, the pre-scan pauses right away so streaming keeps full priority. Inspect progress under `keyframeScan` in `cargoctl status`.

## File Health

When `ffprobe` is available on the resident Mac, Cargo runs a background File Health pass after library scans (2 probes at a time, cached per file by size and modification date, plus cached TMDB runtime and original language metadata):

| Finding | What triggered it | Suggested action |
|---|---|---|
| **Unreadable** | `ffprobe` cannot open the container, or video, audio, or duration is missing | Get another release |
| **Cut short** | Movie duration is under 70% of TMDB's runtime (for movies 10 min or longer) | Get another release |
| **Wrong episode** | Episode duration differs from TMDB's episode runtime by more than 40% (multi-episode files like `S01E01E02` are skipped) | Get another release |
| **Dubbed only** | Every tagged audio stream uses a different language than TMDB's original language | Get another release |
| **No subtitles** | Automatic subtitles are on, audio is not in your subtitle language, and no embedded or sidecar subtitle matches it | Fetch subtitles |

Mac and iPhone show row badges, detail lines, and the full Health list (`cargoctl health`). Apple TV shows a warning line on the title page for unreadable files.

## Disk space and forecast

Cargo measures free and total space on your library volume during each library scan and keeps one used-bytes sample per day (up to 180 days).

- The Mac Library header (and sidebar Storage footer), iPhone Settings, and `cargoctl disk` show free space, size per shelf, and your largest titles. `cargoctl disk` and `cargo_disk` also report `theaterCache`: the path and size of `<libraryRoot>/.cargo-cache/theater` on the library volume, where Theater MP4 copies and HLS/YouTube playback segments live instead of the Mac's internal disk (with no internal-disk fallback when the drive is unmounted).
- Over the last 30 days of samples, Cargo calculates daily growth (deletes do not lower the growth rate). Growth under 1 GB per week shows **Not filling up**; faster growth shows **Full in about N weeks**.
- If notifications are enabled, Cargo warns you once when free space drops below 10% or the forecast drops below 4 weeks, and re-arms only after the warning clears.
