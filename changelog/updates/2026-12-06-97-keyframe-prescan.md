---
id: 2026-12-06-97-keyframe-prescan
date: 2026-12-06
kind: improved
platforms: [mac, ios, tv]
refs: [cargo#97]
---

**The first play of an MKV can seek at once.** Cargo now reads the key frames
of new and existing library files in the background, one file at a time, and
pauses while something plays. `cargoctl status` shows how far it is.
