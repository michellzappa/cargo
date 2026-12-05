---
id: 2026-12-03-theater-links-a-paired-iphone-apple
date: 2026-12-03
kind: fixed
platforms: [mac, ios, tv]
refs: [cargo#150]
---

**Theater links: a paired iPhone, Apple TV or Mac client can share a Library item only.**
The resident now refuses a `filePath` in `createTheaterShare` with a 400
error. `cargoctl theater share <path>` still works, but it uses a local route
that only the CLI on the resident's Mac can reach. The path must sit inside
the library folder, after symlinks and `..` are resolved. A Theater link no
longer serves a file that a symlink points outside the shared folder.
