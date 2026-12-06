---
id: 2026-12-06-theater-cache-on-ssd
date: 2026-12-06
kind: improved
platforms: [mac]
refs: []
---

**The Theater cache now lives on the library drive.** Streamlined copies and
playback segments go to a hidden `.cargo-cache` folder in the library, not to
the Mac's internal disk. Cargo deletes the old cache folder once at start.
`cargoctl disk` shows where the cache is and how big it is.
