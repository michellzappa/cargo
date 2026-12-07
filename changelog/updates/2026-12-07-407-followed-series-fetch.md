---
id: 2026-12-07-407-followed-series-fetch
date: 2026-12-07
kind: new
platforms: [mac, ios]
refs: [cargo#407]
---

**A followed series now gets each new episode by itself.** Six hours after an
episode airs, Cargo finds a release that fits your quality settings and sends
it to Put.io one time. When no release exists yet, it tries again over the next
7 days, then says so in History. History also shows each episode it sent and
each one that reached the Library. **Check Now** on the Following page (Mac
and iPhone) and `cargoctl subscriptions check` look for new episodes at once.
Cargo skips a paused series.
