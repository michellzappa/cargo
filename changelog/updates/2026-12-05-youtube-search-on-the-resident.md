---
id: 2026-12-05-youtube-search-on-the-resident
date: 2026-12-05
kind: new
platforms: [mac]
refs: [cargo#244]
---

**YouTube search on the resident.** `cargoctl youtube search <query>` and the
`cargo_youtube_search` MCP tool return up to 25 videos with title, channel,
duration and upload date, without live streams. A YouTube link returns its one
video. The resident caches each query for 24 hours, and says "YouTube search
quota used up for today" until midnight Pacific when the quota runs out.
Paired clients use `POST /v1/youtube/search`.
