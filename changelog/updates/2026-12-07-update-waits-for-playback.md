---
id: 2026-12-07-update-waits-for-playback
date: 2026-12-07
kind: fixed
platforms: [mac]
refs: []
---

**An update waits while a screen plays.** Cargo used to restart at once to install an update, which stopped every stream. Now it waits until nothing plays, then restarts after 30 seconds. After six hours it installs at the next quiet moment.
