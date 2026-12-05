---
id: 2026-12-05-youtube-get-on-the-resident
date: 2026-12-05
kind: new
platforms: [mac]
refs: [cargo#245, cargo#246]
---

**YouTube Get on the resident.** `cargoctl youtube get <link or id>` and the
`cargo_youtube_get` MCP tool download a video with yt-dlp, one job at a time:
H.264 up to 1080p plus AAC in an MP4. The file lands in
`YouTube/<Channel>/<Title> [<video ID>].mp4` with a thumbnail and a
`.cargo-video.json` file, only after yt-dlp succeeds. A failed job leaves
nothing in the shelf. Live, members-only and login-only videos are refused,
and Cargo never passes browser cookies. A failure from an old yt-dlp says to
run `brew upgrade yt-dlp` and posts a notification. `cargoctl youtube jobs`
and the snapshot field `downloadJobs` show progress. There is a new default
shelf, YouTube, added once to existing installs, and a new library item kind,
`video`, that never gets a TMDB match. Watched clean-up and Keep Forever cover
videos. Paired clients use the `youtubeGet` command.
