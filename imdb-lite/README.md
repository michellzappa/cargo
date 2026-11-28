# IMDb Lite

IMDb Lite is an independent Python CLI for title search, details, and ranked
TMDB discovery. It can read Cargo's resident snapshot for title status, but it
does not change Cargo's library, watchlist, queue, or resident state.

## Install

Requires Python 3.12 or newer. From this directory:

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -e .
export TMDB_API_KEY="your TMDB v3 key"
```

You can use `TMDB_READ_ACCESS_TOKEN` instead of `TMDB_API_KEY`. The CLI keeps
credentials out of its database and output.

## Commands

```sh
imdb-lite search "The Matrix"
imdb-lite search "Breaking Bad" --type tv --json
imdb-lite info tt0133093
imdb-lite info tmdb:tv:1396 --json
imdb-lite cargo info tt0133093 --json
imdb-lite discover --feed trending
imdb-lite discover --feed recent --days 90 --min-votes 10 --min-rating 6.0
imdb-lite discover --feed top --json
```

`recent` merges recent movie releases and TV premieres. It filters by release
date, vote count, and rating, then ranks results by a vote-weighted rating.
`trending` merges TMDB's weekly movie and TV feeds. `top` merges their top-rated
feeds. Info includes credits and TMDB provider availability for the configured
region. When availability is available, the details response labels JustWatch
as the source and the human-readable output displays that attribution.

`cargo info` adds read-only Cargo status to title details. It calls the
existing `cargoctl state` command, so Cargo retains ownership of local
credential handling. It does not invoke a Cargo command or endpoint that
changes state. Set `IMDB_LITE_CARGOCTL` to the executable path when `cargoctl`
is not on `PATH`. If Cargo is closed or unavailable, the response keeps the
TMDB details and reports `cargoStatus.state` as `unknown`.
If live TMDB details are unavailable and Cargo already knows the title, the
command can return its cached synopsis, rating, and poster without a separate
TMDB credential. It labels that response `Cargo TMDB cache` and marks it stale.

The local integration API is available as
`imdb_lite.integrate_title_v1(title, snapshot)`. It returns a versioned object
with `apiVersion: "v1"`, the title details, and `cargoStatus`. The status is
`in_library`, `queued`, `watchlisted`, `not_saved`, or `unknown`; it includes
`isWatchlisted` independently, a `watchlistKnown` flag for freshness, and a
`watchlistSource` value (`resident` by default; callers may pass `personal`).
It uses TMDB identity before a unique title and year match. The DTO omits
Cargo's library paths and does not cache resident state. This is a local
Python integration contract, not an HTTP service.
When the IMDb ID is known, the DTO includes links to the title's trivia and
connections pages alongside the unavailable enrichment status.

The SQLite cache defaults to `~/.imdb-lite/cache.db`. Discovery responses live
for 12 hours. Search and title details live for seven days. `--refresh` asks
TMDB for new data; if the request fails, the CLI returns the cached response
and labels it stale. Configure `IMDB_LITE_CACHE_DB` or `TMDB_REGION` to change
the cache path or provider region. The recent feed defaults can be set with
`IMDB_LITE_RECENT_DAYS`, `IMDB_LITE_RECENT_MIN_VOTES`, and
`IMDB_LITE_RECENT_MIN_RATING`.

This product uses the TMDB API but is not endorsed or certified by TMDB.
Streaming provider data is powered by JustWatch. See [TMDB's watch provider
documentation](https://developer.themoviedb.org/reference/movie-watch-providers)
for the JustWatch attribution requirement.

## Tests

The fixture-backed tests use only Python's standard library and do not call
TMDB or need credentials:

```sh
PYTHONPATH=src python3 -B -m unittest discover -s tests -v
```

This slice does not include an HTTP service, acquisition commands, OMDb
ratings, trivia, or title connections.
