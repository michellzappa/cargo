---
id: 2026-12-06-368-media-off-main
date: 2026-12-06
kind: improved
platforms: [mac, ios, tv]
refs: [cargo#329, cargo#368]
---

**Video keeps flowing while the Mac is busy.** Cargo now sends video to the
Apple TV and iPhone without waiting for its own window and menu work. A slow
moment in the Mac app no longer holds up a playing stream.
