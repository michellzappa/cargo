---
id: 2026-12-06-155-player-recovery
date: 2026-12-06
kind: fixed
platforms: [ios, tv]
refs: [cargo#155]
---

**A stream that fails during a reconnect check now shows the failure.** Before, the player could stay on a frozen frame. A recovered live stream starts at the live edge, and Apple TV keeps sending playback health after a recovery.
