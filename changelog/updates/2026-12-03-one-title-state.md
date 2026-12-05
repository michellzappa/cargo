---
id: 2026-12-03-one-title-state
date: 2026-12-03
kind: new
platforms: [mac]
refs: []
---

**One title state.** The resident serves each known title's state (Library,
transfer stage, Watchlist, watched with date, Not Interested, series progress)
in the snapshot, and `cargoctl title-state <key>` and the `cargo_title_state`
tool read it. Older apps ignore the new field.
