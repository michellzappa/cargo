---
id: 2026-12-06-301-agent-history-play
date: 2026-12-06
kind: new
platforms: [mac]
refs: [cargo#301]
---

**Agents can read your viewing history and play a title by name.**
`cargoctl watched` lists what you watched, newest first, and `--since 30d`
keeps only the last month. In cargo-mcp this is the `cargo_history` tool.
`cargoctl player <screen> play "Severance"` finds the title in your Library
and plays the next episode you have not watched, from where you stopped.
When a name fits more than one title, Cargo lists them and plays nothing.
