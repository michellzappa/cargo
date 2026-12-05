---
id: 2026-12-06-330-playback-health
date: 2026-12-06
kind: improved
platforms: [mac, ios, tv]
refs: [cargo#196, cargo#330]
---

**Fewer stalls, and a reason when one happens.** The Apple TV and iPhone
players now load up to five minutes ahead. They tell the Mac about every
stall, and the Mac logs it with its load and send rate at that moment.
Settings > Diagnostics shows what each player gets and how much it has
loaded, and the Mac load next to CPU. While a stream plays, the Mac gives
builds low priority and keeps Cargo out of App Nap. A switch turns the build
slowdown off.
