---
id: 2026-12-08-196-playback-start-time
date: 2026-12-08
kind: fixed
platforms: [mac]
refs: [cargo#196]
---

**The playback report measures start time correctly.** A pause of more than 15 seconds used to count as a slow start. It now counts as part of the same session. `cargoctl playback check` stops reporting copied HEVC files as broken.
