---
id: 2026-12-03-one-toast-for-the-connection-on
date: 2026-12-03
kind: improved
platforms: [mac, ios, tv]
refs: [cargo#142]
---

**One toast for the connection on iPhone, Apple TV and the Mac client.** A
short drop shows nothing. After 3 seconds you see "Reconnecting to <Mac>…" or
"Can't reach <Mac>" with Retry and "Showing saved data". When the link
returns, "Connected" shows for 2 seconds. The "Mac disconnected" banner and
the duplicate error toasts are gone. On Apple TV the toast never takes focus,
and the full screen player shows only a small connection toast.
