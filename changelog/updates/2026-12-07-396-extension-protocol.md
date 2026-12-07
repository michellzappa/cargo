---
id: 2026-12-07-396-extension-protocol
date: 2026-12-07
kind: new
platforms: [mac]
refs: [cargo#396]
---

**Cargo can talk to extensions.** An extension is a small service on your Mac
that adds catalogs, title actions, jobs and events to Cargo. Add one with
`cargoctl extensions add <url>`, and list them and their jobs with
`cargoctl extensions` and `cargoctl extensions jobs`. Cargo keeps an
extension's token in the Keychain and never shows its address to your other
devices. The apps show extensions in a later update.
