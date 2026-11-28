from __future__ import annotations

import json
import tempfile
import unittest
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from imdb_lite.cache import SQLiteCache
from imdb_lite.tmdb import ProviderError, TMDBClient


FIXTURES = Path(__file__).parent / "fixtures"


def fixture(name: str) -> dict:
    return json.loads((FIXTURES / name).read_text(encoding="utf-8"))


class FixtureTransport:
    def __init__(self, responses: dict[str, dict] | None = None, fail: bool = False):
        self.responses = responses or {}
        self.fail = fail
        self.calls: list[tuple[str, dict[str, str], float]] = []

    def __call__(self, url: str, headers: dict[str, str], timeout: float) -> dict:
        self.calls.append((url, headers, timeout))
        if self.fail:
            raise ProviderError("fixture network failure")
        path = urlsplit(url).path.removeprefix("/3/")
        for route, payload in self.responses.items():
            if path == route:
                return payload
        raise AssertionError(f"No fixture for {path}")


class TMDBClientTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp_dir.name) / "cache.db"

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    def client(self, transport: FixtureTransport) -> TMDBClient:
        return TMDBClient(SQLiteCache(self.db_path), api_key="fixture-key", transport=transport)

    def test_search_all_uses_multi_and_skips_people(self) -> None:
        transport = FixtureTransport({"search/multi": fixture("search_multi.json")})
        result = self.client(transport).search("matrix", "all")
        self.assertEqual([item["mediaType"] for item in result.data], ["movie", "tv"])
        self.assertEqual(result.data[0]["year"], 1999)
        self.assertIn("api_key=fixture-key", transport.calls[0][0])

    def test_info_resolves_imdb_and_includes_credits_and_region_providers(self) -> None:
        transport = FixtureTransport({"find/tt0133093": fixture("find_matrix.json"), "movie/603": fixture("matrix_details.json")})
        result = self.client(transport).info("tt0133093")
        self.assertEqual(result.data["imdbId"], "tt0133093")
        self.assertEqual(result.data["credits"]["cast"][0]["name"], "Keanu Reeves")
        self.assertEqual(result.data["providers"]["flatrate"], ["Max"])
        self.assertEqual(result.data["providers"]["source"], "JustWatch")
        self.assertEqual(len(transport.calls), 2)

    def test_info_accepts_typed_tmdb_id_without_lookup(self) -> None:
        transport = FixtureTransport({"tv/1396": {"id": 1396, "name": "Breaking Bad", "first_air_date": "2008-01-20"}})
        result = self.client(transport).info("tmdb:tv:1396")
        self.assertEqual(result.data["mediaType"], "tv")
        self.assertEqual(result.data["title"], "Breaking Bad")
        self.assertEqual(len(transport.calls), 1)

    def test_recent_feed_applies_date_vote_rating_filters_and_bayesian_rank(self) -> None:
        transport = FixtureTransport(
            {
                "discover/movie": fixture("discover_recent_movie.json"),
                "discover/tv": fixture("discover_recent_tv.json"),
            }
        )
        result = self.client(transport).discover("recent", days=90, min_votes=10, min_rating=6.0, today=date(2026, 11, 28))
        titles = result.data["results"]
        self.assertEqual([item["title"] for item in titles], ["Good Feature", "Good Series", "Quiet Premiere"])
        self.assertGreater(titles[0]["rankScore"], titles[1]["rankScore"])
        movie_query = parse_qs(urlsplit(transport.calls[0][0]).query)
        self.assertEqual(movie_query["primary_release_date.gte"], ["2026-08-30"])
        self.assertEqual(movie_query["primary_release_date.lte"], ["2026-11-28"])
        tv_query = parse_qs(urlsplit(transport.calls[1][0]).query)
        self.assertEqual(tv_query["first_air_date.gte"], ["2026-08-30"])
        self.assertEqual(movie_query["vote_count.gte"], ["10"])
        self.assertEqual(movie_query["vote_average.gte"], ["6.0"])

    def test_expired_cache_survives_and_is_labeled_stale_after_refresh_failure(self) -> None:
        first_transport = FixtureTransport({"search/movie": fixture("search_movie.json")})
        first_client = self.client(first_transport)
        initial = first_client.search("matrix", "movie")
        self.assertFalse(initial.stale)
        self.assertEqual(len(first_transport.calls), 1)

        failing_transport = FixtureTransport(fail=True)
        cached_client = self.client(failing_transport)
        stale = cached_client.search("matrix", "movie", refresh=True)
        self.assertTrue(stale.stale)
        self.assertEqual(stale.data[0]["title"], "The Matrix")
        self.assertEqual(len(failing_transport.calls), 1)

    def test_typed_id_validation_is_clear(self) -> None:
        with self.assertRaisesRegex(ProviderError, "Use an IMDb ID"):
            self.client(FixtureTransport()).info("603")

    def test_imdb_resolution_stale_state_and_timestamp_include_lookup(self) -> None:
        cache = SQLiteCache(self.db_path)
        cache.put(
            json.dumps(["find/tt0133093", [("external_source", "imdb_id"), ("language", "en-US")]], separators=(",", ":")),
            fixture("find_matrix.json"),
            "TMDB",
            0,
            now=datetime(2026, 1, 1, tzinfo=timezone.utc),
        )
        cache.put(
            json.dumps(["movie/603", [("append_to_response", "credits,external_ids,watch/providers"), ("language", "en-US")]], separators=(",", ":")),
            fixture("matrix_details.json"),
            "TMDB",
            86400,
            now=datetime.now(timezone.utc),
        )
        result = TMDBClient(cache, api_key="fixture-key", transport=FixtureTransport(fail=True)).info("tt0133093")
        self.assertTrue(result.stale)
        self.assertEqual(result.retrieved_at, "2026-01-01T00:00:00Z")

    def test_discover_timestamp_is_oldest_across_merged_feeds(self) -> None:
        cache = SQLiteCache(self.db_path)
        movie_key = json.dumps(["trending/movie/week", [("language", "en-US")]], separators=(",", ":"))
        tv_key = json.dumps(["trending/tv/week", [("language", "en-US")]], separators=(",", ":"))
        now = datetime.now(timezone.utc)
        movie_entry = cache.put(movie_key, {"results": []}, "TMDB", 86400, now=now - timedelta(hours=1))
        cache.put(tv_key, {"results": []}, "TMDB", 86400, now=now)
        result = TMDBClient(cache, api_key="fixture-key", transport=FixtureTransport(fail=True)).discover("trending")
        self.assertEqual(result.retrieved_at, movie_entry.retrieved_at)
        self.assertFalse(result.stale)

    def test_memory_cache_keeps_data_between_operations(self) -> None:
        cache = SQLiteCache(":memory:")
        self.addCleanup(cache.close)
        cache.put("one", {"title": "The Matrix"}, "TMDB", 60)
        self.assertEqual(cache.get("one").data["title"], "The Matrix")


if __name__ == "__main__":
    unittest.main()
