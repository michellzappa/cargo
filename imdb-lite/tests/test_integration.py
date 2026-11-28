from __future__ import annotations

import json
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch

from imdb_lite import cli
from imdb_lite.integration import CargoCtlClient, CargoIntegrationError, cached_title_from_cargo, integrate_title_v1
from imdb_lite.tmdb import ProviderError, ProviderResult


FIXTURES = Path(__file__).parent / "fixtures"


def fixture(name: str) -> dict:
    return json.loads((FIXTURES / name).read_text(encoding="utf-8"))


def matrix_title() -> dict:
    return {
        "id": 603,
        "mediaType": "movie",
        "title": "The Matrix",
        "year": 1999,
        "imdbId": "tt0133093",
        "overview": "A fixture title.",
    }


class CargoTitleBridgeTests(unittest.TestCase):
    def test_v1_matches_library_by_typed_tmdb_id_and_omits_paths(self) -> None:
        result = integrate_title_v1(matrix_title(), fixture("cargo_snapshot.json"))

        self.assertEqual(result["apiVersion"], "v1")
        self.assertEqual(result["title"]["titleKey"], "tmdb:movie:603")
        self.assertEqual(result["cargoStatus"]["state"], "in_library")
        self.assertEqual(result["cargoStatus"]["libraryItemId"], "movie:The Matrix (1999)")
        self.assertEqual(result["cargoStatus"]["matchMethod"], "tmdb_id")
        self.assertTrue(result["cargoStatus"]["isWatchlisted"])
        self.assertTrue(result["cargoStatus"]["watchlistKnown"])
        self.assertEqual(result["cargoStatus"]["checkedAt"], "2026-11-28T12:00:00Z")
        self.assertNotIn("relativePath", json.dumps(result))
        self.assertNotIn("Movies/The Matrix", json.dumps(result))

    def test_unique_title_and_year_can_match_without_metadata(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["library"][0]["metadata"] = None

        result = integrate_title_v1(matrix_title(), snapshot)

        self.assertEqual(result["cargoStatus"]["state"], "in_library")
        self.assertEqual(result["cargoStatus"]["matchMethod"], "title_year")

    def test_queued_state_takes_priority_over_watchlist(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["library"] = []
        snapshot["syncJobs"] = [
            {
                "status": "downloading",
                "displayName": "The Matrix (1999)",
                "name": "The.Matrix.1999.1080p.mkv",
            }
        ]

        result = integrate_title_v1(matrix_title(), snapshot)

        self.assertEqual(result["cargoStatus"]["state"], "queued")
        self.assertTrue(result["cargoStatus"]["isWatchlisted"])

    def test_finished_transfer_is_not_reported_as_queued(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["library"] = []
        snapshot["transfers"] = [{"status": "completed", "displayName": "The Matrix (1999)"}]
        self.assertEqual(integrate_title_v1(matrix_title(), snapshot)["cargoStatus"]["state"], "watchlisted")

    def test_cached_title_uses_subscription_identity_and_omits_paths(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["watchlist"] = []
        snapshot["library"][0].update(title="Abbott Elementary", metadata={"mediaType": "tv", "tmdbID": 125935})
        snapshot["subscriptions"] = [{"kind": {"type": "series", "imdbID": "tt14218830", "tmdbID": 125935}}]
        title = cached_title_from_cargo("tt14218830", snapshot)
        self.assertEqual(title["id"], 125935)
        self.assertEqual(title["imdbId"], "tt14218830")
        self.assertNotIn("relativePath", title)
        enrichment = integrate_title_v1(title, snapshot)["title"]["imdbEnrichment"]
        self.assertEqual(enrichment["trivia"]["status"], "unavailable")
        self.assertTrue(enrichment["connections"]["url"].endswith("/tt14218830/movieconnections/"))

    def test_watchlisted_and_not_saved_states(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["library"] = []
        result = integrate_title_v1(matrix_title(), snapshot)
        self.assertEqual(result["cargoStatus"]["state"], "watchlisted")

        snapshot["watchlist"] = []
        result = integrate_title_v1(matrix_title(), snapshot)
        self.assertEqual(result["cargoStatus"]["state"], "not_saved")
        self.assertFalse(result["cargoStatus"]["isWatchlisted"])

    def test_failed_watchlist_refresh_does_not_claim_not_saved(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["library"] = []
        snapshot["watchlist"] = []
        snapshot["watchlistStatus"] = "Temporary network error"

        result = integrate_title_v1(matrix_title(), snapshot)

        self.assertEqual(result["cargoStatus"]["state"], "unknown")
        self.assertFalse(result["cargoStatus"]["watchlistKnown"])

    def test_missing_or_incomplete_snapshot_returns_unknown(self) -> None:
        for snapshot in (None, {"library": [], "watchlist": []}):
            with self.subTest(snapshot=snapshot):
                result = integrate_title_v1(matrix_title(), snapshot)
                self.assertEqual(result["cargoStatus"]["state"], "unknown")
                self.assertIsNone(result["cargoStatus"]["checkedAt"])

    def test_watchlist_source_is_explicit_for_other_consumers(self) -> None:
        result = integrate_title_v1(
            matrix_title(), fixture("cargo_snapshot.json"), watchlist_source="personal"
        )
        self.assertEqual(result["cargoStatus"]["watchlistSource"], "personal")
        with self.assertRaisesRegex(ValueError, "resident or personal"):
            integrate_title_v1(matrix_title(), fixture("cargo_snapshot.json"), watchlist_source="other")

    def test_ambiguous_title_year_match_is_not_claimed(self) -> None:
        snapshot = fixture("cargo_snapshot.json")
        snapshot["library"].append({**snapshot["library"][0], "id": "movie:duplicate"})
        snapshot["library"][0]["metadata"] = None
        snapshot["library"][1]["metadata"] = None

        result = integrate_title_v1(matrix_title(), snapshot)

        self.assertEqual(result["cargoStatus"]["state"], "watchlisted")
        self.assertNotIn("libraryItemId", result["cargoStatus"])

    def test_cargoctl_client_invokes_state_and_hides_subprocess_errors(self) -> None:
        calls: list[tuple[list[str], dict]] = []

        def successful_runner(command: list[str], **options) -> CompletedProcess[str]:
            calls.append((command, options))
            return CompletedProcess(command, 0, json.dumps(fixture("cargo_snapshot.json")), "")

        snapshot = CargoCtlClient("/mock/cargoctl", runner=successful_runner).snapshot()
        self.assertIn("library", snapshot)
        self.assertEqual(calls[0][0], ["/mock/cargoctl", "state"])
        self.assertEqual(calls[0][1]["timeout"], 10)

        def failing_runner(command: list[str], **options) -> CompletedProcess[str]:
            return CompletedProcess(command, 1, "", "credential must stay private")

        with self.assertRaises(CargoIntegrationError) as raised:
            CargoCtlClient("/mock/cargoctl", runner=failing_runner).snapshot()
        self.assertNotIn("credential", str(raised.exception))

    def test_cli_returns_versioned_details_when_cargo_is_unavailable(self) -> None:
        provider_result = ProviderResult(matrix_title(), "TMDB", "2026-11-28T12:00:00Z", False)

        class FakeTMDBClient:
            def __init__(self, *_args, **_kwargs):
                pass

            def info(self, _identifier, _refresh):
                return provider_result

        with tempfile.TemporaryDirectory() as temporary, patch.dict(
            "os.environ", {"IMDB_LITE_CACHE_DB": str(Path(temporary) / "cache.db")}
        ), patch("imdb_lite.cli.TMDBClient", FakeTMDBClient), patch(
            "imdb_lite.cli.CargoCtlClient"
        ) as cargo_client, redirect_stdout(StringIO()) as output:
            cargo_client.return_value.snapshot.side_effect = CargoIntegrationError("unavailable")
            exit_code = cli.main(["cargo", "info", "tt0133093", "--json"])

        response = json.loads(output.getvalue())
        self.assertEqual(exit_code, 0)
        self.assertEqual(response["apiVersion"], "v1")
        self.assertEqual(response["result"]["title"]["titleKey"], "tmdb:movie:603")
        self.assertEqual(response["result"]["cargoStatus"]["state"], "unknown")

    def test_cli_uses_cargo_cache_when_tmdb_is_unavailable(self) -> None:
        with tempfile.TemporaryDirectory() as temporary, patch.dict(
            "os.environ", {"IMDB_LITE_CACHE_DB": str(Path(temporary) / "cache.db")}
        ), patch("imdb_lite.cli.TMDBClient") as tmdb_client, patch(
            "imdb_lite.cli.CargoCtlClient"
        ) as cargo_client, redirect_stdout(StringIO()) as output:
            tmdb_client.return_value.info.side_effect = ProviderError("provider unavailable")
            cargo_client.return_value.snapshot.return_value = fixture("cargo_snapshot.json")
            cargo_client.return_value.title.side_effect = CargoIntegrationError("resident title unavailable")
            exit_code = cli.main(["cargo", "info", "tmdb:movie:603", "--json"])

        response = json.loads(output.getvalue())
        self.assertEqual(exit_code, 0)
        self.assertEqual(response["source"], "Cargo TMDB cache")
        self.assertTrue(response["stale"])
        self.assertEqual(response["result"]["cargoStatus"]["state"], "in_library")

    def test_cli_can_get_live_metadata_from_resident(self) -> None:
        def runner(command: list[str], **_options) -> CompletedProcess[str]:
            if command[1:] == ["state"]:
                data = fixture("cargo_snapshot.json")
            else:
                self.assertEqual(command[1:], ["imdb-lite", "tt0133093"])
                data = {
                    "tmdbID": 603, "mediaType": "movie", "title": "The Matrix",
                    "imdbID": "tt0133093", "runtimeMinutes": 136,
                    "cast": [{"id": 6384, "name": "Keanu Reeves", "role": "Neo"}],
                }
            return CompletedProcess(command, 0, json.dumps(data), "")

        with tempfile.TemporaryDirectory() as temporary, patch.dict(
            "os.environ", {"IMDB_LITE_CACHE_DB": str(Path(temporary) / "cache.db")}
        ), patch("imdb_lite.cli.TMDBClient") as tmdb_client, patch(
            "imdb_lite.cli.CargoCtlClient", return_value=CargoCtlClient("/mock/cargoctl", runner=runner)
        ), redirect_stdout(StringIO()) as output:
            tmdb_client.return_value.info.side_effect = ProviderError("provider unavailable")
            exit_code = cli.main(["cargo", "info", "tt0133093", "--json"])

        response = json.loads(output.getvalue())
        self.assertEqual(exit_code, 0)
        self.assertFalse(response["stale"])
        self.assertEqual(response["source"], "TMDB via Cargo")
        self.assertEqual(response["result"]["title"]["credits"]["cast"][0]["character"], "Neo")
        self.assertEqual(response["result"]["cargoStatus"]["state"], "in_library")


if __name__ == "__main__":
    unittest.main()
