---
id: 2026-12-03-file-health-checks
date: 2026-12-03
kind: new
platforms: [mac, ios, tv]
refs: [cargo#104]
---

**File health checks.** Cargo probes each library video file once in the
background (again when its size or date changes) and flags five problems: an
unreadable file, a movie cut short (under 70 percent of the TMDB runtime), a
wrong episode (length differs from the TMDB episode runtime by more than 40
percent), audio that is dubbed only, and no subtitles in the EasySubs
language. Each finding suggests Get another release or Fetch subtitles. The
Mac Library has a Health tab with both actions. The iPhone Library shows a
badge, and the title page lists the findings. Apple TV shows one line for an
unreadable file. `cargoctl health` and the `cargo_health` MCP tool cover the
same.
