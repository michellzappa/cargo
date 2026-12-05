---
id: 2026-12-01-mkv-and-other-files-whose-video
date: 2026-12-01
kind: improved
platforms: [ios, tv]
refs: []
---

**MKV and other files whose video Cargo copies now play as a full-length stream on iPhone and Apple TV.**
The player shows the real duration, not "Live", and you can seek ahead. The
first play of a big file scans its key frames (about 45 s for an 8 GB movie).
If the scan takes more than 40 s, that play uses the old live stream, and the
next play starts at once.
