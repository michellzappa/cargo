---
id: 2026-12-03-import-a-list-from-a-link
date: 2026-12-03
kind: new
platforms: [mac, ios, tv]
refs: []
---

**Import a list from a link.** On the Mac, Watchlist > Import from Link. On
the iPhone and iPad, the link button in My Watchlist. Paste the address of a
page that lists movies and shows (a newspaper column, a year-end list, a
Letterboxd list, a festival lineup). Cargo reads the page on the Mac. It uses
structured data when the page has it. Otherwise Apple's on-device model reads
the text, which needs macOS 26 and Apple Intelligence. Cargo matches each
title to TMDB and shows a review with posters and a match score. Nothing is
added until you confirm. Confirmed titles go to your Cargo watchlist and
remember the source, the date and the reason the page gave. A title page shows
"From The New York Times, 3 Dec 2026" on the Mac, iPhone, iPad and Apple TV.
Use `cargoctl list-import extract <url>` and `list-import confirm`, or the
`cargo_list_import` tool in cargo-mcp.
