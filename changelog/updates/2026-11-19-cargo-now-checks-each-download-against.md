---
id: 2026-11-19-cargo-now-checks-each-download-against
date: 2026-11-19
kind: new
platforms: [mac, ios, tv]
refs: []
---

**Cargo now checks each download against Put.io's CRC32 and the video container header before it removes the Put.io copy.**
A failed check keeps the Put.io copy, deletes the local copy, and fails the
job.
