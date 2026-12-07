---
id: 2026-12-07-410-remote-access-off
date: 2026-12-07
kind: new
platforms: [mac]
refs: [cargo#410]
---

**Turn remote access off, and see failed sign-ins.** Settings, Devices, Network has a new choice, Off. No other device can connect, and Cargo on the Mac and cargoctl keep working. Devices shows how many requests had a wrong or missing token, and the time, address and route of the latest ones. cargoctl status shows the same.
