---
id: 2026-12-06-index-and-art-cache-on-ssd
date: 2026-12-06
kind: improved
platforms: [mac]
refs: []
---

**Video thumbnails and the seek index now live on the library drive.** The
key-frame index and the thumbnails of local videos move to the hidden
`.cargo-cache` folder in the library, not the Mac's internal disk. Cargo
deletes the old folders once at start. With the drive unplugged, local videos
show no thumbnail and playback starts without the seek index until the drive
is back. `cargoctl disk` shows the size of each cache folder.
