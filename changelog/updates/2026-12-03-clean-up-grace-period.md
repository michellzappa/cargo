---
id: 2026-12-03-clean-up-grace-period
date: 2026-12-03
kind: new
platforms: [mac]
refs: []
---

**Clean-up grace period.** Cargo stores the date clean-up became active (first
launch with the feature, or when you turn it on again). No title leaves
earlier than the wait after that date, so old history cannot empty the library
at once. Leaving Soon shows a real date for each title. `cargoctl cleanup
status` shows the active-since date.
