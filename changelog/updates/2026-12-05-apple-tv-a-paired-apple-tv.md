---
id: 2026-12-05-apple-tv-a-paired-apple-tv
date: 2026-12-05
kind: fixed
platforms: [mac, tv]
refs: [cargo#82]
---

**Apple TV: a paired Apple TV no longer opens a pairing request while it restores its saved connection.**
Bonjour browsing and the pairing request start only when the restore fails for
good: no saved token, or the resident refuses it.
