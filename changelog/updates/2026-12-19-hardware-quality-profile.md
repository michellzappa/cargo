---
id: 2026-12-19-hardware-quality-profile
date: 2026-12-19
kind: new
platforms: [mac, ios, tv]
refs: [cargo#103]
---

**Hardware-matched quality profile.** Cargo now scores and ranks releases on Mac, iPhone, and Apple TV using your hardware quality profile (preferred resolution, Dolby Vision, HDR10, Atmos, original audio, MB/min size cap, and banned release groups), configurable via `cargoctl quality` and `cargo_quality`.
