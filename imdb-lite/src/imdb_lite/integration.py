"""Read-only integration with Cargo's resident snapshot.

The bridge accepts the existing ``cargoctl state`` snapshot and exposes a
small, versioned title DTO. It never persists Cargo state or returns local
library paths.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import unicodedata
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

API_VERSION = "v1"
_REQUIRED_SNAPSHOT_LISTS = ("library", "watchlist", "syncJobs", "transfers")
_ACTIVE_JOB_STATES = {"queued", "downloading", "importing", "needsreview"}
_ACTIVE_TRANSFER_STATES = {"waiting", "downloading"}


class CargoIntegrationError(RuntimeError):
    """A safe-to-display local Cargo integration error."""


Runner = Callable[..., subprocess.CompletedProcess[str]]


class CargoCtlClient:
    """Read Cargo through its existing CLI, which owns its Keychain access."""

    def __init__(
        self,
        executable: str | Path | None = None,
        timeout: float = 10,
        runner: Runner = subprocess.run,
    ):
        self.executable = str(executable or os.getenv("IMDB_LITE_CARGOCTL", "cargoctl"))
        self.timeout = timeout
        self.runner = runner

    def snapshot(self) -> dict[str, Any]:
        return self._read(["state"], "local snapshot", self.timeout)

    def title(self, identifier: str) -> dict[str, Any]:
        """Read title details from the same authenticated API as Cargo for iPhone."""
        result = self._read(["imdb-lite", identifier], "title details", max(self.timeout, 40))
        if (not _positive_int(result.get("tmdbID")) or result.get("mediaType") not in ("movie", "tv")
                or not isinstance(result.get("title"), str)):
            raise CargoIntegrationError("Cargo returned invalid title details.")
        title = {
            "id": result["tmdbID"],
            "mediaType": result["mediaType"],
            "title": result["title"],
            "year": result.get("year"),
            "imdbId": result.get("imdbID"),
            "overview": result.get("overview"),
            "posterUrl": result.get("posterURL"),
            "voteAverage": result.get("tmdbRating"),
            "imdbRating": result.get("imdbRating"),
            "numberOfSeasons": result.get("seasons"),
            "directorOrCreator": result.get("directorOrCreator", []),
            "credits": {"cast": [
                {"id": person.get("id"), "name": person.get("name"), "character": person.get("role")}
                for person in result.get("cast", []) if isinstance(person, dict)
            ]},
        }
        if result["mediaType"] == "movie":
            title["runtime"] = result.get("runtimeMinutes")
        elif runtime := result.get("runtimeMinutes"):
            title["episodeRuntime"] = [runtime]
        return title

    def _read(self, arguments: list[str], label: str, timeout: float) -> dict[str, Any]:
        try:
            completed = self.runner(
                [self.executable, *arguments],
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            raise CargoIntegrationError(f"Could not read Cargo's {label}.") from None
        if completed.returncode != 0:
            raise CargoIntegrationError(f"Cargo could not provide {label}.")
        try:
            snapshot = json.loads(completed.stdout)
        except (TypeError, json.JSONDecodeError):
            raise CargoIntegrationError(f"Cargo returned invalid {label}.") from None
        if not isinstance(snapshot, dict):
            raise CargoIntegrationError(f"Cargo returned invalid {label}.")
        return snapshot


def integrate_title_v1(
    title: Mapping[str, Any],
    snapshot: Mapping[str, Any] | None,
    watchlist_source: str = "resident",
) -> dict[str, Any]:
    """Add read-only Cargo status to an IMDb Lite title details object.

    Status uses stable TMDB identity first, then a unique normalized title and
    year. A valid snapshot with no match means ``not_saved``; a missing or
    incomplete snapshot means ``unknown``.
    """

    if watchlist_source not in {"resident", "personal"}:
        raise ValueError("Watchlist source must be resident or personal.")

    safe_title = dict(title)
    media_type = title.get("mediaType")
    tmdb_id = _positive_int(title.get("id"))
    title_name = title.get("title") if isinstance(title.get("title"), str) else ""
    year = _positive_int(title.get("year"))
    imdb_id = _normalized_imdb_id(title.get("imdbId"))
    if media_type in ("movie", "tv") and tmdb_id:
        safe_title["titleKey"] = f"tmdb:{media_type}:{tmdb_id}"
    if imdb_id:
        pages = {"trivia": "trivia", "connections": "movieconnections"}
        safe_title["imdbEnrichment"] = {
            kind: {"status": "unavailable", "url": f"https://www.imdb.com/title/{imdb_id}/{page}/"}
            for kind, page in pages.items()
        }

    checked_at = snapshot.get("generatedAt") if isinstance(snapshot, Mapping) else None
    lists = _snapshot_lists(snapshot)
    if lists is None:
        status: dict[str, Any] = {
            "state": "unknown",
            "isWatchlisted": False,
            "watchlistKnown": False,
            "watchlistSource": watchlist_source,
            "checkedAt": None,
        }
    else:
        library, watchlist, sync_jobs, transfers = lists
        library_match = _find_title_match(library, title_name, year, media_type, tmdb_id)
        is_watchlisted = any(_identity_match(item, imdb_id, media_type, tmdb_id) for item in watchlist)
        if not is_watchlisted:
            is_watchlisted = _find_title_match(watchlist, title_name, year, media_type, tmdb_id) is not None
        watchlist_known = _watchlist_is_known(snapshot)
        queued = _has_active_request(sync_jobs, transfers, title_name, year)

        if library_match is not None:
            state = "in_library"
        elif queued:
            state = "queued"
        elif is_watchlisted:
            state = "watchlisted"
        elif not watchlist_known:
            state = "unknown"
        else:
            state = "not_saved"
        status = {
            "state": state,
            "isWatchlisted": is_watchlisted,
            "watchlistKnown": watchlist_known,
            "watchlistSource": watchlist_source,
            "checkedAt": checked_at,
        }
        if library_match is not None and isinstance(library_match.get("id"), str):
            status["libraryItemId"] = library_match["id"]
        if library_match is not None:
            status["matchMethod"] = _match_method(library_match, title_name, year, media_type, tmdb_id)

    return {
        "apiVersion": API_VERSION,
        "title": safe_title,
        "cargoStatus": status,
    }


def cached_title_from_cargo(identifier: str, snapshot: Mapping[str, Any] | None) -> dict[str, Any] | None:
    """Return only resident-safe title metadata for an IMDb or typed TMDB ID."""

    lists = _snapshot_lists(snapshot)
    if lists is None or snapshot is None:
        return None
    library, watchlist, _, _ = lists
    typed_id = re.fullmatch(r"tmdb:(movie|tv):([1-9][0-9]*)", identifier.strip().lower())
    imdb_id = _normalized_imdb_id(identifier)
    media_type, tmdb_id = (typed_id[1], int(typed_id[2])) if typed_id else (None, None)
    subscriptions = snapshot.get("subscriptions", [])
    if not isinstance(subscriptions, list):
        subscriptions = []
    if imdb_id:
        for entry in subscriptions:
            if not isinstance(entry, Mapping):
                continue
            kind = entry.get("kind")
            if isinstance(kind, Mapping) and kind.get("type") == "series" and kind.get("imdbID") == imdb_id:
                media_type, tmdb_id = "tv", _positive_int(kind.get("tmdbID"))
                break

    for item in (*library, *watchlist):
        metadata = item.get("metadata")
        if not isinstance(metadata, Mapping):
            continue
        item_imdb_id = _normalized_imdb_id(metadata.get("imdbID") or item.get("id"))
        if not ((imdb_id and imdb_id == item_imdb_id) or _tmdb_match(item, media_type, tmdb_id)):
            continue
        if not isinstance(item.get("title"), str) or metadata.get("mediaType") not in ("movie", "tv"):
            continue
        if not (known_id := _positive_int(metadata.get("tmdbID"))):
            continue
        return {
            "id": known_id,
            "mediaType": metadata["mediaType"],
            "title": item["title"],
            "year": item.get("year"),
            "imdbId": imdb_id or item_imdb_id,
            "overview": metadata.get("overview"),
            "posterUrl": metadata.get("posterURL"),
            "voteAverage": metadata.get("rating"),
        }
    return None


def _snapshot_lists(snapshot: Mapping[str, Any] | None) -> tuple[list[dict[str, Any]], ...] | None:
    if not isinstance(snapshot, Mapping):
        return None
    lists: list[list[dict[str, Any]]] = []
    for key in _REQUIRED_SNAPSHOT_LISTS:
        value = snapshot.get(key)
        if not isinstance(value, list) or any(not isinstance(item, dict) for item in value):
            return None
        lists.append(value)
    return tuple(lists)


def _watchlist_is_known(snapshot: Mapping[str, Any] | None) -> bool:
    if not isinstance(snapshot, Mapping):
        return False
    status = snapshot.get("watchlistStatus")
    return isinstance(status, str) and (status.startswith("Updated ") or status == "No Watchlist URL")


def _find_title_match(
    items: list[dict[str, Any]],
    title: str,
    year: int | None,
    media_type: Any,
    tmdb_id: int | None,
) -> dict[str, Any] | None:
    stable = [item for item in items if _tmdb_match(item, media_type, tmdb_id)]
    if stable:
        return stable[0]
    if not title or year is None or media_type not in ("movie", "tv"):
        return None
    matches = [item for item in items if _title_year_match(item, title, year, media_type)]
    return matches[0] if len(matches) == 1 else None


def _identity_match(item: Mapping[str, Any], imdb_id: str | None, media_type: Any, tmdb_id: int | None) -> bool:
    if imdb_id and _normalized_imdb_id(item.get("id")) == imdb_id:
        return True
    return _tmdb_match(item, media_type, tmdb_id)


def _tmdb_match(item: Mapping[str, Any], media_type: Any, tmdb_id: int | None) -> bool:
    metadata = item.get("metadata")
    return (
        tmdb_id is not None
        and isinstance(metadata, Mapping)
        and _positive_int(metadata.get("tmdbID")) == tmdb_id
        and metadata.get("mediaType") == media_type
    )


def _title_year_match(item: Mapping[str, Any], title: str, year: int, media_type: str) -> bool:
    kind = item.get("kind")
    title_type = item.get("titleType")
    metadata = item.get("metadata")
    metadata_type = metadata.get("mediaType") if isinstance(metadata, Mapping) else None
    type_values = (kind, title_type, metadata_type)
    if not any(_maps_to_media_type(value, media_type) for value in type_values if isinstance(value, str)):
        return False
    item_year = _positive_int(item.get("year"))
    names = [item.get("title"), item.get("displayName")]
    return item_year == year and any(isinstance(name, str) and _normalize_title(name) == _normalize_title(title) for name in names)


def _maps_to_media_type(value: str, media_type: str) -> bool:
    normalized = value.strip().casefold()
    if media_type == "tv":
        return normalized in {"tv", "show", "series", "tv series", "tvseries", "miniseries", "tvminiseries"}
    return normalized in {"movie", "film", "feature", "tvmovie"}


def _has_active_request(
    jobs: list[dict[str, Any]], transfers: list[dict[str, Any]], title: str, year: int | None
) -> bool:
    if not title:
        return False
    normalized = _normalize_title(title)
    year_text = str(year) if year else None
    for item in jobs:
        if str(item.get("status", "")).casefold() not in _ACTIVE_JOB_STATES:
            continue
        if _matches_display_name(item, normalized, year_text):
            return True
    for item in transfers:
        if str(item.get("status", "")).casefold() not in _ACTIVE_TRANSFER_STATES:
            continue
        if _matches_display_name(item, normalized, year_text):
            return True
    return False


def _matches_display_name(item: Mapping[str, Any], wanted: str, year: str | None) -> bool:
    for key in ("displayName", "name"):
        value = item.get(key)
        if not isinstance(value, str):
            continue
        candidate = _normalize_title(value)
        if candidate == (f"{wanted} {year}" if year else wanted):
            return True
    return False


def _match_method(item: Mapping[str, Any], title: str, year: int | None, media_type: Any, tmdb_id: int | None) -> str:
    if _tmdb_match(item, media_type, tmdb_id):
        return "tmdb_id"
    return "title_year"


def _normalize_title(value: str) -> str:
    folded = unicodedata.normalize("NFKD", value).encode("ascii", "ignore").decode("ascii").casefold()
    return re.sub(r"[^a-z0-9]+", " ", folded).strip()


def _normalized_imdb_id(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    normalized = value.strip().casefold()
    return normalized if re.fullmatch(r"tt[0-9]{7,10}", normalized) else None


def _positive_int(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    try:
        number = int(value)
    except (TypeError, ValueError):
        return None
    return number if number > 0 else None
