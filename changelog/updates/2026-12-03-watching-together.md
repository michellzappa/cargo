---
id: 2026-12-03-watching-together
date: 2026-12-03
kind: removed
platforms: [mac]
refs: [cargo#130, cargo#131, cargo#137]
---

**Watching together.** Cargo goes back to one viewer: one watched state, one
progress and one Up Next for each title. The people list, the partner name,
Who You Are, the audience chip, the per-show Watch together toggle, the
per-audience Continue rows and `cargoctl audience` are gone, with the
`--audience` options and the `cargo_audience` tool. A title is done for
clean-up when it is watched (a movie) or every episode on the SSD is watched
(a series). Saved state still loads. A title that any audience watched stays
watched, and each title keeps the progress under its plain key.
