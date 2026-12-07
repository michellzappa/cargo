---
id: 2026-12-07-395-inbox-handoff-theater-metadata
date: 2026-12-07
kind: improved
platforms: [mac]
refs: [cargo#395]
---

**Subtitles follow their video out of the Inbox, and Theater links read the file's own details.**
Subtitle files beside a video in `_Inbox` (`.srt` or `.vtt`, with or without a
language) move with it and take its new name. `cargoctl inbox scan` makes Cargo
look at the Inbox now. A Theater link for a file outside the Library takes its
title, description and picture from the file, then a frame of the video, and
no longer guesses a TMDB match. Choose Match on TMDB on the link to add one.
