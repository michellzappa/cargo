---
id: 2026-12-08-491-late-audio-dolby-vision
date: 2026-12-08
kind: fixed
platforms: [ios, tv]
refs: [cargo#491]
---

**Movies with a silent opening now play in their original quality.** Some HEVC and Dolby Vision movies with Dolby Digital sound start with a few seconds of silence. On iPhone and Apple TV, Cargo used to convert these movies to a lower quality stream. Now they play as they are, in Dolby Vision when the screen supports it.
