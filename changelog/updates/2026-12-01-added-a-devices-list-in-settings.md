---
id: 2026-12-01-added-a-devices-list-in-settings
date: 2026-12-01
kind: new
platforms: [mac, ios, tv]
refs: []
---

**Added a Devices list in Settings on Mac, iPhone and Apple TV.** Each device
shows its kind, role (resident, controller or screen), online state, connected
or last seen time, and what a playing screen watches with a progress bar.
Offline Apple TV screens stay listed. `GET /v1/presence` has a new optional
`knownScreens` field, and `cargoctl devices` prints the same list.
