---
id: 2026-12-05-cargoctl-transfer-clean-send-release-link
date: 2026-12-05
kind: new
platforms: [mac]
refs: [cargo#216, cargo#286, cargo#300]
---

**`cargoctl transfer clean`, `send-release <link>` (with `--watchlist <imdb-id>` to follow the Get), `inbox`, `inbox organize <id>` and `inbox clear-failed`.**
`cargo-mcp` adds `cargo_send_release`, `cargo_inbox` and the `clean` action of
`cargo_transfer`. Inbox skip has no resident action yet.
