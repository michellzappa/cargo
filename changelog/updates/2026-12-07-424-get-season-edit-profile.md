---
id: 2026-12-07-424-get-season-edit-profile
date: 2026-12-07
kind: new
platforms: [mac, ios]
refs: [cargo#424]
---

**Get a whole season of a followed series.** The row menu on the Following page
has **Get Season** on the Mac and iPhone. Cargo sends each aired episode of
that season that it does not have, one release per episode, and skips the
episodes it already has. The Mac and iPhone also have **Edit Profile** to set the
resolution, size cap, codec and seeder pool for one series. `cargoctl
subscriptions get-season` and `subscriptions profile` do the same.
