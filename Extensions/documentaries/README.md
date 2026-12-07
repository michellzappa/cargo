# Public Documentaries (`Extensions/documentaries`)

Reference `cargo.ext.v1` extension providing public-service documentary broadcasters, archival cinema, open lectures, and documentary anthology catalogs without hardcoding them inside Cargo. Python 3 standard library only, with no third-party packages required.

## Sources included

- **ARTE.tv (`arte`):** Science, history, culture, and live broadcast streams.
- **NHK World-Japan (`nhk`):** Documentary series, travel, craft, and live Tokyo broadcast.
- **Mediathek (`mediathek`):** Public broadcasters across ARD, ZDF, ARTE, 3sat, ORF, and SRF via MediathekViewWeb.
- **Internet Archive (`archive`):** Prelinger Archives and public-domain documentary films.
- **Open Lectures (`lectures`):** University colloquia, astrophysics talks, and computer science lectures.
- **PBS (`pbs`, opt-in via `--enable-pbs`):** NOVA, Frontline, and American Experience (intended for US region access).

## Quick start

```sh
python3 Extensions/documentaries/cargo_ext_documentaries.py --port 41210
cargoctl extensions add http://127.0.0.1:41210
```

Pass `--enable-pbs` to include the PBS destination and video source. Set `CARGO_EXT_TOKEN` in the environment to require a bearer token (`cargoctl extensions add http://127.0.0.1:41210 --token`).

## Contract test

```sh
python3 Extensions/documentaries/selftest.py
```

The self-test runs in `--fixture-mode` offline and verifies manifest declarations, destination pages, collection drill-down, facet filtering, search, video feed/search/channel/resolve, anthology episode catalogs, token enforcement, and error envelopes.
