---
id: 2026-12-05-cargoctl-settings-reads-and-changes-the
date: 2026-12-05
kind: new
platforms: [mac]
refs: [cargo#215]
---

**`cargoctl settings` reads and changes the resident settings: library folder, Inbox folder, Put.io refresh, IMDb watchlist link, automation, subtitles, clean-up rules, notifications and Theater defaults.**
`settings keys` lists the names and values. For a token, key or password it
shows only `set` or `not set`. `settings secret set <name>` reads the value
from a hidden prompt or stdin and saves it in the Keychain. `cargo-mcp` adds
`cargo_settings`, which cannot read or change a secret.
