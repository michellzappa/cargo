"""Command line interface for IMDb Lite."""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .cache import SQLiteCache
from .integration import CargoCtlClient, CargoIntegrationError, cached_title_from_cargo, integrate_title_v1
from .tmdb import ProviderError, ProviderResult, TMDBClient


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="imdb-lite", description="Search and discover titles through TMDB.")
    subparsers = parser.add_subparsers(dest="command", required=True)

    search = subparsers.add_parser("search", help="Search for a title")
    search.add_argument("query")
    search.add_argument("--type", choices=("movie", "tv", "all"), default="all")
    search.add_argument("--json", action="store_true", dest="as_json")
    search.add_argument("--refresh", action="store_true", help="Refresh the provider cache")

    info = subparsers.add_parser("info", help="Show title details by IMDb ID or typed TMDB ID")
    info.add_argument("identifier")
    info.add_argument("--json", action="store_true", dest="as_json")
    info.add_argument("--refresh", action="store_true", help="Refresh the provider cache")

    discover = subparsers.add_parser("discover", help="Show a ranked discovery feed")
    discover.add_argument("--feed", choices=("trending", "recent", "top"), default="trending")
    discover.add_argument("--days", type=int, default=os.getenv("IMDB_LITE_RECENT_DAYS", "90"))
    discover.add_argument("--min-votes", type=int, default=os.getenv("IMDB_LITE_RECENT_MIN_VOTES", "10"))
    discover.add_argument("--min-rating", type=float, default=os.getenv("IMDB_LITE_RECENT_MIN_RATING", "6.0"))
    discover.add_argument("--json", action="store_true", dest="as_json")
    discover.add_argument("--refresh", action="store_true", help="Refresh the provider cache")

    cargo = subparsers.add_parser("cargo", help="Read Cargo status alongside IMDb Lite metadata")
    cargo_subparsers = cargo.add_subparsers(dest="cargo_command", required=True)
    cargo_info = cargo_subparsers.add_parser("info", help="Show title details and read-only Cargo status")
    cargo_info.add_argument("identifier")
    cargo_info.add_argument("--json", action="store_true", dest="as_json")
    cargo_info.add_argument("--refresh", action="store_true", help="Refresh the provider cache")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    cache_path = Path(os.getenv("IMDB_LITE_CACHE_DB", "~/.imdb-lite/cache.db")).expanduser()
    try:
        client = TMDBClient(SQLiteCache(cache_path), region=os.getenv("TMDB_REGION", "US"))
        if args.command == "search":
            result = client.search(args.query, args.type, args.refresh)
        elif args.command == "info":
            result = client.info(args.identifier, args.refresh)
        elif args.command == "cargo":
            cargo_client = CargoCtlClient()
            try:
                snapshot = cargo_client.snapshot()
            except CargoIntegrationError:
                # Metadata remains useful when Cargo is closed or unavailable.
                # The versioned DTO reports this as unknown without exposing
                # subprocess output or any resident snapshot fields.
                snapshot = None
            try:
                provider_result = client.info(args.identifier, args.refresh)
            except ProviderError as provider_error:
                try:
                    resident_title = cargo_client.title(args.identifier)
                except CargoIntegrationError:
                    cached_title = cached_title_from_cargo(args.identifier, snapshot)
                    if cached_title is None:
                        raise provider_error from None
                    provider_result = ProviderResult(cached_title, "Cargo TMDB cache", snapshot.get("generatedAt"), True)
                else:
                    retrieved_at = datetime.now(timezone.utc).isoformat(timespec="seconds")
                    provider_result = ProviderResult(resident_title, "TMDB via Cargo", retrieved_at, False)
            result = ProviderResult(
                integrate_title_v1(provider_result.data, snapshot),
                provider_result.source,
                provider_result.retrieved_at,
                provider_result.stale,
            )
        else:
            result = client.discover(args.feed, args.refresh, args.days, args.min_votes, args.min_rating)
    except (ProviderError, OSError, ValueError, sqlite3.Error) as error:
        print(f"imdb-lite: {error}", file=sys.stderr)
        return 2

    envelope = {
        "result": result.data,
        "source": result.source,
        "retrievedAt": result.retrieved_at,
        "stale": result.stale,
    }
    if args.command == "cargo":
        envelope["apiVersion"] = "v1"
    if args.as_json:
        print(json.dumps(envelope, ensure_ascii=False, indent=2))
    else:
        _print_human(args.command, result)
    return 0


def _print_human(command: str, result: ProviderResult) -> None:
    if command in ("info", "cargo"):
        item = result.data["title"] if command == "cargo" else result.data
        type_label = "Series" if item["mediaType"] == "tv" else "Movie"
        year = f" ({item['year']})" if item.get("year") else ""
        print(f"{type_label}: {item['title']}{year}")
        if item.get("imdbId"):
            print(f"IMDb: {item['imdbId']}")
        print(f"TMDB: {item['mediaType']}:{item['id']}")
        if item.get("overview"):
            print(item["overview"])
        if item.get("providers"):
            providers = item["providers"]
            names = providers["flatrate"] + providers["rent"] + providers["buy"]
            if names:
                print(f"Available in {providers['region']}: {', '.join(dict.fromkeys(names))}")
            print("Streaming availability source: JustWatch.")
        if command == "cargo":
            status = result.data["cargoStatus"]
            state = status["state"].replace("_", " ").capitalize()
            print(f"Cargo: {state}")
            for name, enrichment in item.get("imdbEnrichment", {}).items():
                print(f"IMDb {name}: {enrichment['url']}")
    else:
        items = result.data if command == "search" else result.data["results"]
        for index, item in enumerate(items, start=1):
            year = f" ({item['year']})" if item.get("year") else ""
            kind = "Series" if item["mediaType"] == "tv" else "Movie"
            print(f"{index:>2}. {item['title']}{year} [{kind}, tmdb:{item['mediaType']}:{item['id']}]")
        if not items:
            print("No titles found.")
    if result.stale:
        print("Showing cached title metadata.")


if __name__ == "__main__":
    raise SystemExit(main())
