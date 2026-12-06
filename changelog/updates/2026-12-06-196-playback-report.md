---
id: 2026-12-06-196-playback-report
date: 2026-12-06
kind: new
platforms: [mac]
refs: [cargo#196]
---

**See how playback went this week.** Cargo now keeps a record of each finished
playback: the time to start, the stalls and any player errors.
`cargoctl playback report` sums the last 7 days, or another span you choose,
and lists the sessions that went worst.
