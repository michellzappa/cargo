---
id: 2026-12-03-watched-clean-up-a-title-is
date: 2026-12-03
kind: new
platforms: [mac, ios]
refs: [cargo#105]
---

**Watched clean-up.** A title is done when every audience that started it (me,
partner, or both) has watched it to the end. A series is done when each of
them has watched every episode on the SSD. 30 days after the last finishing
watch, Cargo moves the title to the Trash through the library trash queue.
Theater links still protect it, and the Undo and Watchlist rules stay as they
are. A title that nobody started is never touched. Cargo does nothing while
the SSD is offline. Keep Forever (title menu on Mac and iPhone, `cargoctl
cleanup keep`) stops it. Settings, Automation has the switch (on) and the wait
in days (30). Title pages show "Leaves the SSD on <date>". The Mac and iPhone
Library have a Leaving Soon list for the next 7 days. `cargoctl cleanup
status|run [--dry-run]|keep|unkeep` and the `cargo_cleanup` MCP tool. Each
move writes a History entry.
