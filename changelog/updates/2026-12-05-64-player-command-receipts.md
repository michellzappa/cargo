---
id: 2026-12-05-64-player-command-receipts
date: 2026-12-05
kind: new
platforms: [mac, ios]
refs: [cargo#64]
---

**You see when a screen does not respond.** When a screen does not take a
player command within 60 seconds, the iPhone or Mac that sent it shows "Living
Room did not respond". The resident keeps a receipt for each command (pending,
delivered or expired). `cargoctl players commands` and the
`cargo_player_commands` tool list them.
