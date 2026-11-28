"""TMDB v3 provider and title DTOs."""

from __future__ import annotations

import json
import math
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, replace
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable

from .cache import CacheEntry, SQLiteCache

BASE_URL = "https://api.themoviedb.org/3"
MEDIA_TYPES = ("movie", "tv")
DEFAULT_DISCOVERY_TTL = 12 * 60 * 60
DEFAULT_METADATA_TTL = 7 * 24 * 60 * 60


class ProviderError(RuntimeError):
    """A safe-to-display provider or network error."""


@dataclass(frozen=True)
class ProviderResult:
    data: Any
    source: str
    retrieved_at: str
    stale: bool


Transport = Callable[[str, dict[str, str], float], dict[str, Any]]


def _http_json(url: str, headers: dict[str, str], timeout: float) -> dict[str, Any]:
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        raise ProviderError(f"TMDB returned HTTP {error.code}.") from None
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
        raise ProviderError("Could not reach TMDB or read its response.") from None
    if not isinstance(payload, dict):
        raise ProviderError("TMDB returned an unexpected response.")
    return payload


class TMDBClient:
    def __init__(
        self,
        cache: SQLiteCache,
        api_key: str | None = None,
        access_token: str | None = None,
        region: str = "US",
        transport: Transport = _http_json,
        timeout: float = 10,
        metadata_ttl: int = DEFAULT_METADATA_TTL,
        discovery_ttl: int = DEFAULT_DISCOVERY_TTL,
    ):
        self.cache = cache
        self.api_key = api_key if api_key is not None else os.getenv("TMDB_API_KEY", "")
        self.access_token = access_token if access_token is not None else os.getenv("TMDB_READ_ACCESS_TOKEN", "")
        self.region = region.upper()
        self.transport = transport
        self.timeout = timeout
        self.metadata_ttl = metadata_ttl
        self.discovery_ttl = discovery_ttl

    @property
    def configured(self) -> bool:
        return bool(self.api_key or self.access_token)

    def search(self, query: str, media_type: str = "all", refresh: bool = False) -> ProviderResult:
        if not self.configured:
            raise ProviderError("Set TMDB_API_KEY or TMDB_READ_ACCESS_TOKEN to use imdb-lite.")
        query = query.strip()
        if not query:
            raise ProviderError("Search text cannot be empty.")
        if media_type not in ("movie", "tv", "all"):
            raise ProviderError("Type must be movie, tv, or all.")
        endpoint = "search/multi" if media_type == "all" else f"search/{media_type}"
        payload = self._get(endpoint, {"query": query, "include_adult": "false"}, refresh, self.metadata_ttl)
        results = []
        for item in payload.data.get("results", []):
            kind = item.get("media_type") if media_type == "all" else media_type
            if kind not in MEDIA_TYPES:
                continue
            results.append(_summary(item, kind))
        return ProviderResult(results, payload.source, payload.retrieved_at, payload.stale)

    def info(self, identifier: str, refresh: bool = False) -> ProviderResult:
        if not self.configured:
            raise ProviderError("Set TMDB_API_KEY or TMDB_READ_ACCESS_TOKEN to use imdb-lite.")
        identifier = identifier.strip()
        lookup: CacheEntry | None = None
        match = re.fullmatch(r"tmdb:(movie|tv):([1-9][0-9]*)", identifier, flags=re.IGNORECASE)
        if match:
            media_type, tmdb_id = match.group(1).lower(), int(match.group(2))
        elif re.fullmatch(r"tt[0-9]{7,10}", identifier, flags=re.IGNORECASE):
            lookup = self._get(f"find/{identifier.lower()}", {"external_source": "imdb_id"}, refresh, self.metadata_ttl)
            movie_results = lookup.data.get("movie_results", [])
            tv_results = lookup.data.get("tv_results", [])
            if movie_results:
                media_type, tmdb_id = "movie", _positive_id(movie_results[0].get("id"))
            elif tv_results:
                media_type, tmdb_id = "tv", _positive_id(tv_results[0].get("id"))
            else:
                raise ProviderError(f"TMDB has no match for {identifier}.")
        else:
            raise ProviderError("Use an IMDb ID such as tt0133093 or a typed ID such as tmdb:movie:603.")

        details = self._get(
            f"{media_type}/{tmdb_id}",
            {"append_to_response": "credits,external_ids,watch/providers"},
            refresh,
            self.metadata_ttl,
        )
        retrieved_at = min(details.retrieved_at, lookup.retrieved_at) if lookup else details.retrieved_at
        stale = details.stale or (lookup.stale if lookup else False)
        return ProviderResult(_details(details.data, media_type, self.region), details.source, retrieved_at, stale)

    def discover(
        self,
        feed: str = "trending",
        refresh: bool = False,
        days: int = 90,
        min_votes: int = 10,
        min_rating: float = 6.0,
        today: date | None = None,
    ) -> ProviderResult:
        if not self.configured:
            raise ProviderError("Set TMDB_API_KEY or TMDB_READ_ACCESS_TOKEN to use imdb-lite.")
        if feed not in ("trending", "recent", "top"):
            raise ProviderError("Feed must be trending, recent, or top.")
        if days < 1 or min_votes < 0 or not 0 <= min_rating <= 10:
            raise ProviderError("Recent feed limits must use positive days, non-negative votes, and a rating from 0 to 10.")

        payloads: list[tuple[str, dict[str, Any]]] = []
        stale = False
        retrieved_at: list[str] = []
        for kind in MEDIA_TYPES:
            if feed == "trending":
                path, params = f"trending/{kind}/week", {}
            elif feed == "top":
                path, params = f"{kind}/top_rated", {}
            else:
                end = today or date.today()
                start = end - timedelta(days=days)
                date_field = "primary_release_date" if kind == "movie" else "first_air_date"
                path = f"discover/{kind}"
                params = {
                    f"{date_field}.gte": start.isoformat(),
                    f"{date_field}.lte": end.isoformat(),
                    "vote_count.gte": str(min_votes),
                    "vote_average.gte": str(min_rating),
                    "sort_by": "popularity.desc",
                    "include_adult": "false",
                }
            response = self._get(path, params, refresh, self.discovery_ttl)
            payloads.append((kind, response.data))
            stale = stale or response.stale
            retrieved_at.append(response.retrieved_at)

        results: list[dict[str, Any]] = []
        for kind, payload in payloads:
            for item in payload.get("results", []):
                title = _summary(item, kind)
                if feed == "recent" and not _is_recent_and_interesting(title, today or date.today(), days, min_votes, min_rating):
                    continue
                if feed == "trending":
                    title["rankScore"] = round(float(title.get("popularity") or 0), 3)
                elif feed == "top":
                    title["rankScore"] = round(float(title.get("voteAverage") or 0), 3)
                else:
                    title["rankScore"] = round(_bayesian_score(title), 3)
                results.append(title)

        if feed == "trending":
            results.sort(key=lambda item: (-item["rankScore"], item["title"].casefold()))
        elif feed == "top":
            results.sort(key=lambda item: (-item["rankScore"], -(item.get("voteCount") or 0), item["title"].casefold()))
        else:
            results.sort(key=lambda item: (-item["rankScore"], -(item.get("popularity") or 0), item["title"].casefold()))
        return ProviderResult(
            {"feed": feed, "region": self.region, "results": results},
            "TMDB",
            min(retrieved_at) if retrieved_at else _now_string(),
            stale,
        )

    def _get(self, path: str, params: dict[str, str], refresh: bool, ttl_seconds: int) -> CacheEntry:
        query = dict(params)
        query.setdefault("language", "en-US")
        cache_key = json.dumps([path, sorted(query.items())], separators=(",", ":"))
        existing = self.cache.get(cache_key)
        now = datetime.now(timezone.utc)
        if existing and existing.is_fresh(now) and not refresh:
            return replace(existing, stale=False)
        try:
            payload = self._request(path, query)
        except ProviderError:
            if existing:
                return replace(existing, stale=True)
            raise
        return self.cache.put(cache_key, payload, "TMDB", ttl_seconds, now)

    def _request(self, path: str, params: dict[str, str]) -> dict[str, Any]:
        if self.api_key:
            params = {**params, "api_key": self.api_key}
        query = urllib.parse.urlencode(sorted(params.items()))
        url = f"{BASE_URL}/{path}?{query}"
        headers = {"Accept": "application/json"}
        if self.access_token:
            headers["Authorization"] = f"Bearer {self.access_token}"
        return self.transport(url, headers, self.timeout)


def _positive_id(value: Any) -> int:
    try:
        number = int(value)
    except (TypeError, ValueError):
        raise ProviderError("TMDB returned an invalid title ID.") from None
    if number < 1:
        raise ProviderError("TMDB returned an invalid title ID.")
    return number


def _summary(item: dict[str, Any], media_type: str) -> dict[str, Any]:
    title = item.get("title") or item.get("name") or "Untitled"
    release_date = item.get("release_date") or item.get("first_air_date") or ""
    try:
        year = int(release_date[:4]) if release_date else None
    except ValueError:
        year = None
    return {
        "id": item.get("id"),
        "mediaType": media_type,
        "title": title,
        "year": year,
        "releaseDate": release_date or None,
        "overview": item.get("overview") or None,
        "posterPath": item.get("poster_path") or None,
        "posterUrl": f"https://image.tmdb.org/t/p/w500{item['poster_path']}" if item.get("poster_path") else None,
        "voteAverage": item.get("vote_average"),
        "voteCount": item.get("vote_count"),
        "popularity": item.get("popularity"),
    }


def _details(item: dict[str, Any], media_type: str, region: str) -> dict[str, Any]:
    result = _summary(item, media_type)
    result.update(
        {
            "originalTitle": item.get("original_title") or item.get("original_name"),
            "runtime": item.get("runtime"),
            "episodeRuntime": item.get("episode_run_time") or [],
            "numberOfSeasons": item.get("number_of_seasons"),
            "numberOfEpisodes": item.get("number_of_episodes"),
            "genres": [genre.get("name") for genre in item.get("genres", []) if genre.get("name")],
            "imdbId": (item.get("external_ids") or {}).get("imdb_id"),
            "credits": {
                "cast": [
                    {"id": person.get("id"), "name": person.get("name"), "character": person.get("character")}
                    for person in (item.get("credits") or {}).get("cast", [])[:12]
                ],
                "crew": [
                    {"id": person.get("id"), "name": person.get("name"), "job": person.get("job"), "department": person.get("department")}
                    for person in (item.get("credits") or {}).get("crew", [])[:12]
                ],
            },
            "providers": _region_providers(item, region),
        }
    )
    return result


def _region_providers(item: dict[str, Any], region: str) -> dict[str, Any] | None:
    region_data = (((item.get("watch/providers") or {}).get("results") or {}).get(region))
    if not isinstance(region_data, dict):
        return None
    return {
        "region": region,
        "source": "JustWatch",
        "link": region_data.get("link"),
        "flatrate": _provider_names(region_data.get("flatrate")),
        "rent": _provider_names(region_data.get("rent")),
        "buy": _provider_names(region_data.get("buy")),
    }


def _provider_names(items: Any) -> list[str]:
    if not isinstance(items, list):
        return []
    return [item["provider_name"] for item in items if isinstance(item, dict) and item.get("provider_name")]


def _is_recent_and_interesting(item: dict[str, Any], today: date, days: int, min_votes: int, min_rating: float) -> bool:
    release_date = item.get("releaseDate")
    if not release_date:
        return False
    try:
        aired = date.fromisoformat(release_date)
    except ValueError:
        return False
    votes = int(item.get("voteCount") or 0)
    rating = float(item.get("voteAverage") or 0)
    return today - timedelta(days=days) <= aired <= today and votes >= min_votes and rating >= min_rating


def _bayesian_score(item: dict[str, Any], prior_mean: float = 6.5, prior_votes: int = 100) -> float:
    rating = float(item.get("voteAverage") or 0)
    votes = max(0, int(item.get("voteCount") or 0))
    return (votes / (votes + prior_votes)) * rating + (prior_votes / (votes + prior_votes)) * prior_mean


def _now_string() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")
