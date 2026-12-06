---
id: 2026-12-06-309-move-video-to-shelf
date: 2026-12-06
kind: improved
platforms: [mac]
refs: [cargo#309]
---

**Move a downloaded video to another shelf.** Move to Shelf now works for a
downloaded YouTube video. Pick another video shelf in the video's menu on the
Mac, or run `cargoctl shelves move`. Cargo moves the video and its info file
together, shows the exact move first, and never overwrites.
