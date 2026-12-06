---
id: 2026-12-06-73-device-tokens
date: 2026-12-06
kind: new
platforms: [mac]
refs: [cargo#73]
---

**Each paired device has its own token.** When you pair an Apple TV, copy a
pairing link or copy a token, that one device gets its own token. Settings >
Devices lists the paired devices and when each was last seen. Revoke cuts one
device and the others stay connected. Devices paired earlier keep working on the
shared token until you rotate it, and Settings shows which ones still use it.
`cargoctl devices paired` and `cargoctl devices revoke` do the same from a
terminal.
