---
id: 2026-12-07-retry-adds-once
date: 2026-12-07
kind: fixed
platforms: [mac, ios, tv]
refs: [cargo#411]
---

**A retry no longer adds a transfer twice.** When the connection drops after
you add a transfer or send a release, and you try again, Cargo now starts the
work once. This covers Add Transfer and Get on the iPhone, the Apple TV and the
Mac in client mode. `cargoctl` and `cargo-mcp` take an optional key for the
same safety, and their answer names the transfer or job that started.
