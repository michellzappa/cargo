---
id: 2026-12-05-youtube-play-now-on-the-resident
date: 2026-12-05
kind: new
platforms: [mac]
refs: [cargo#246, cargo#247]
---

**YouTube Play now on the resident.** `cargoctl youtube play <link or id>
[--screen <name>]` and the `cargo_youtube_play` MCP tool stream a YouTube
video with no download. The resident reads the video with yt-dlp, and ffmpeg
makes each HLS segment on demand, so the player can seek. When YouTube answers
HTTP 403 the resident resolves the video again once. A stream saves no
position and no viewing event. Live, members-only and login-only videos are
refused. Paired screens start it with the play ID `youtube:<video ID>` in the
`play` player command.
