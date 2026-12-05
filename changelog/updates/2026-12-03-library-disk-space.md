---
id: 2026-12-03-library-disk-space
date: 2026-12-03
kind: new
platforms: [mac, ios]
refs: [cargo#105]
---

**Library disk space.** The Mac Library header shows free space, a bar and a
forecast such as "Full in about 6 weeks" or "Not filling up". Click it for the
size per shelf. iPhone Settings shows the same summary. The forecast uses the
bytes added per day over the last 30 days. Deletes do not lower it. Cargo
sends one notification when the forecast drops under 4 weeks or free space
drops under 10 percent. `cargoctl disk` and the `cargo_disk` MCP tool print
the summary and the largest titles. Clean-up rules for watched titles are not
part of this change.
