---
id: 2026-12-06-358-pairing-approve-device-only
date: 2026-12-06
kind: fixed
platforms: [mac, ios]
refs: [cargo#358]
---

**Only a paired device can add a new screen.** The old shared token can no
longer approve or turn away an Apple TV. A phone paired with its own token, the
Mac and `cargoctl` still can. An iPhone that still uses the shared token shows
a message to pair it again with a new pairing link. After you rotate the shared
token, check Settings > Devices and revoke any device you do not know.
