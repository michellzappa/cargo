---
verified: 2026-12-07
owns:
  - Sources/Cargo/Services/YouTubeDiscoverService.swift
  - Sources/Cargo/Services/YouTubeClient+Discover.swift
  - Sources/Cargo/Services/CargoCoordinator+YouTubeDiscover.swift
---

# 0003. YouTube Discover: our own mix, no account

Status: accepted 2026-12-05. Issues: #314 (feeds and mix on the resident),
#315 (rows on every screen), #316 (seeds). Builds on ADR 0002, #248
(follow a channel) and #280 (video and channel pages).

## Problem

The YouTube scope of Discover is empty until mz types a search. mz wants a
discovery page: a mix of feeds he knows and feeds he injects, ranked for him.

YouTube's own recommendations are not in the Data API. The API cannot read a
person's home feed, and Google removed the related-videos search in 2023. A
Google account or browser cookies on the resident could read the real feed.
mz decided against that: Cargo builds its own mix, with an API key only, and
the mix stays private on the resident.

## Precedent

- Grayjay (FUTO) merges plugin sources into one Home feed and ranks it on the
  device.
- NewPipe, FreeTube and Invidious read subscriptions from YouTube's channel
  RSS feeds and show Trending per country, with no account.
- Spotify Discover Weekly and Release Radar mix known taste with a fixed share
  of new picks.

## Decision

### Feed sources

| Source | What it gives | How | Quota |
|---|---|---|---|
| Following | New uploads of followed channels (#248) | Channel RSS `youtube.com/feeds/videos.xml?channel_id=` | none |
| Watched | New uploads of channels mz watched in Cargo but does not follow | Uploads playlist (`playlistItems.list`) | 1 per channel |
| Trending | Most popular per region and category | `videos.list` chart=mostPopular | 1 per region and category |
| Featured | Channels that mz's top channels feature | `channelSections.list`, then their uploads | 1 + 1 per channel |
| Seeds | What mz injects: a topic, a channel or a playlist | `search.list` for a topic, uploads or `playlistItems.list` for the rest | 100 per topic, 1 otherwise |

Every candidate gets one `videos.list` call per 50 videos for length, live
state and statistics. Live and upcoming videos follow #303. Shorts (60 s or
less) are dropped.

### Refresh and budget

- The resident refreshes every 3 hours, and when a client asks.
- Daily budget for Discover: 1,500 units of the 10,000. A topic seed
  refreshes at most once a day. When the budget runs out, the mix uses the
  cache and says so.
- Regions: the resident's region (Settings) plus US. Categories: all, Music,
  Film and Animation, Science and Technology. Settings can change both.

### Signals

The resident stores signals per channel and per video. Nothing leaves the
resident.

- Strong positive: finished a video (90% or more), Get, Keep Forever, Follow,
  More Like This.
- Weak positive: played 30 s or more, opened the video page.
- Negative: stopped in the first 30 s, Not Interested (video), Fewer from This
  Channel (channel), Unfollow.
- Channel affinity is the decayed sum of its signals (half-life 30 days).
  Not Interested hides the video for good. Fewer from This Channel cuts the
  channel's weight by half each time.

### Ranking

1. Collect candidates from every source. Drop videos already watched,
   already in the Library, hidden or longer ago than 60 days (Trending: 7
   days).
2. Score: channel affinity, freshness (half-life 7 days), the source weight,
   and a small popularity term (views per day, log scale). A boosted seed
   doubles its source weight.
3. Fill **For You** from fixed shares: 60% known (Following and Watched), 25%
   adjacent (Featured and channels near the top ones), 15% new (Trending and
   Seeds). Unused share flows to the next group.
4. Diversity: at most 2 videos per channel in the first 20, at most 3 in a
   row from one source.
5. Exploration: 1 slot in each 10 goes to a random candidate from the new
   group, so a new channel can earn affinity.

The ranker is a pure function in CargoRemoteKit with unit tests. The
resident feeds it candidates and signals.

### Rows

When the search field is empty, the YouTube scope shows rows: For You, New
from Following, Because you watched <channel> (top 2 channels), Trending,
Picked for You (seeds). Every row uses the existing result row and opens the
video page. Every item has Not Interested, Fewer from This Channel and More
Like This. Apple TV shows the rows on the Search YouTube scope and a For You
row on Home.

### Seeds

A seed is a topic, a channel or a playlist, with a weight (normal or boost)
and an optional end date. Settings lists them. A channel page has Add to
Discover, and a search has Add This Search to Discover. cargoctl and MCP can
list, add and remove seeds.

## Consequences

- Discover works with no Google account and no cookies. It cannot know what
  mz watched outside Cargo.
- The mix starts thin. Following, Trending and seeds carry it until Cargo has
  play history.
- Topic seeds are the only costly source. Their cost shows in Settings.
- A new source later (another site through ADR 0002) adds one candidate
  source and keeps the ranker.
