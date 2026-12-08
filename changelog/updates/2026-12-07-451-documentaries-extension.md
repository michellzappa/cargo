---
id: 2026-12-07-451-documentaries-extension
date: 2026-12-07
kind: new
platforms: [mac, ios, tv]
refs: [cargo#451]
---

**Documentaries reference extension for public broadcasters and open archives.**
Added `Extensions/documentaries`, a zero-dependency Python `cargo.ext.v1` extension serving ARTE.tv, NHK World-Japan, Mediathek, Internet Archive, Open Lectures, and opt-in US-region PBS (`--enable-pbs`) with declarative destinations, playable video sources, and anthology episode catalogs (`NOVA`, `Frontline`, `American Experience`, `ARTE Documentaries`), verified by `scripts/verify` and `CargoDocumentariesWireTests`.
