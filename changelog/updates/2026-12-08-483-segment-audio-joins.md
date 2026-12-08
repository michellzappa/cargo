---
id: 2026-12-08-483-segment-audio-joins
date: 2026-12-08
kind: fixed
platforms: [ios, tv]
refs: [cargo#483]
---

**Audio no longer cuts out for a moment every few seconds.** When Cargo copied a movie's video into a stream for iPhone or Apple TV, it could drop a short bit of audio where one stream segment met the next. On some HEVC files each gap was close to a fifth of a second. The segments now meet without a gap.
