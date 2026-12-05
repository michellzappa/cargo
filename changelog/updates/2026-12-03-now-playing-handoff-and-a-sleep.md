---
id: 2026-12-03-now-playing-handoff-and-a-sleep
date: 2026-12-03
kind: new
platforms: [mac, ios, tv]
refs: []
---

**Now Playing, Handoff and a sleep timer.** The iPhone Now Playing bar shows a
progress line and appears within 5 seconds of any screen starting. The remote
sheet adds Sleep Timer (15, 30 or 60 minutes, or the end of the episode), Send
to (moves the title to another screen at the same position and stops the
first) and Continue Here (plays on the iPhone at the screen's position and
stops the screen). The iPhone player has a More menu with the same Sleep Timer
and Send to. The Mac menu bar menu and a new Now Playing section in the
sidebar have play/pause, back, forward, next episode, stop, Sleep Timer, Send
to and Continue on This Mac (the file opens in the default video app, with no
position). When a sleep timer ends, the screen pauses and saves its position.
Apple TV also closes the player, so the TV follows its own sleep setting.
`cargoctl player <screen> sleep 15|30|60|end|off`, `cargoctl handoff <from>
<to>` and the `cargo_handoff` tool in cargo-mcp do the same from the command
line.
