---
id: 2026-12-16-206-service-check-stale
date: 2026-12-16
kind: fixed
platforms: [mac]
refs: [cargo#206]
---

**A service card tests the new key.** When you change a key with cargoctl, Settings no longer shows the result of the old one. `cargoctl logs` also leaves out lines from test builds.
