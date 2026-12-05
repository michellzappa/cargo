---
id: 2026-11-21-fixed-cargo-freezing-at-launch-and
date: 2026-11-21
kind: fixed
platforms: [mac, ios, tv]
refs: []
---

**Fixed Cargo freezing at launch, and its API timing out, when the library volume blocked file access.**
The Inbox and library scans now run off the main thread.
