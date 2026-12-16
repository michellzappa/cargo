import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The MCP tools for agents map to the cargoctl verbs.
final class AgentToolsTests: XCTestCase {
    func testDigestAndTonightMapToTheCLI() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_digest", input: [:]), ["digest"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_digest", input: ["days": 14]), ["digest", "--days", "14"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_tonight", input: ["minutes": 90, "mood": "light", "limit": 3]),
            ["tonight", "--minutes", "90", "--mood", "light", "--limit", "3"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_tonight", input: [:]))
    }

    func testDiaryToolMapsToTheCLI() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "list"]), ["diary"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "list", "year": 2026, "limit": 5]),
            ["diary", "--year", "2026", "--limit", "5"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "year", "year": 2025]), ["diary", "year", "2025"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "note", "key": "tmdb:movie:603", "text": "Still holds up."]),
            ["diary", "note", "tmdb:movie:603", "Still holds up."]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "note", "key": "tmdb:movie:603", "clear": true]),
            ["diary", "note", "tmdb:movie:603", "--clear"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "export", "format": "letterboxd"]),
            ["diary", "export", "--format", "letterboxd"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_diary", input: ["action": "note", "key": "tmdb:movie:603"]))
    }

    func testHistoryToolMapsToWatched() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_history", input: [:]), ["watched"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_history", input: ["since": "30d", "limit": 5]),
            ["watched", "--since", "30d", "--limit", "5"]
        )
    }

    func testViewingHistoryIsNewestFirstAndHonorsSince() {
        let now = Date()
        let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 7, imdbID: "tt7", title: "Show", year: 2020)
        let movie = CargoPersonalTitle(mediaType: .movie, tmdbID: 8, imdbID: nil, title: "Film", year: 2001)
        let catalog = CargoPersonalCatalog(viewingHistory: [
            CargoViewingEvent(id: UUID(), title: movie, episode: nil, watchedAt: now.addingTimeInterval(-10 * 86_400), source: .manual),
            CargoViewingEvent(
                id: UUID(), title: show, episode: CargoPersonalEpisode(season: 1, episode: 2),
                watchedAt: now.addingTimeInterval(-3600), source: .playback
            )
        ])
        let all = CargoCLI.viewingHistory(catalog, library: [], libraryAvailable: true, since: nil)
        XCTAssertEqual(all.map { $0["title"] as? String }, ["Show", "Film"])
        XCTAssertEqual(all[0]["season"] as? Int, 1)
        XCTAssertEqual(all[0]["episode"] as? Int, 2)
        XCTAssertEqual(all[0]["key"] as? String, "tmdb:tv:7")
        XCTAssertEqual(all[0]["onSSD"] as? Bool, false)
        let recent = CargoCLI.viewingHistory(catalog, library: [], libraryAvailable: true, since: now.addingTimeInterval(-86_400))
        XCTAssertEqual(recent.map { $0["title"] as? String }, ["Show"])
    }

    private func libraryItem(_ id: String, _ title: String, kind: CargoRemoteLibraryKind = .movie,
                             episodes: [Int: [Int]] = [:], tmdbID: Int? = nil) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: id, kind: kind, title: title, year: 2020, relativePath: title, sizeBytes: 1, addedAt: Date(),
            seasonCount: episodes.count, episodeCount: episodes.values.map(\.count).reduce(0, +), episodes: episodes,
            metadata: tmdbID.map {
                CargoRemoteTitleMetadata(
                    tmdbID: $0, mediaType: kind == .show ? "tv" : "movie", posterURL: nil, overview: nil, rating: nil,
                    externalURL: "", episodeCounts: [:]
                )
            }
        )
    }

    func testPlayLookupFindsOneTitleOrReturnsCandidates() {
        let alien = libraryItem("movie:alien", "Alien", tmdbID: 348)
        let aliens = libraryItem("movie:aliens", "Aliens")
        let dune = libraryItem("movie:dune-1984", "Dune")
        let dune2 = libraryItem("movie:dune-2021", "Dune")
        let library = [alien, aliens, dune, dune2]
        XCTAssertEqual(CargoCLI.lookUpPlayTitle("movie:aliens", in: library), .item(aliens))
        XCTAssertEqual(CargoCLI.lookUpPlayTitle("tmdb:movie:348", in: library), .item(alien))
        XCTAssertEqual(CargoCLI.lookUpPlayTitle("alien", in: library), .item(alien))
        XCTAssertEqual(CargoCLI.lookUpPlayTitle("dune", in: library), .candidates([dune, dune2]))
        XCTAssertEqual(CargoCLI.lookUpPlayTitle("ali", in: library), .candidates([alien, aliens]))
        XCTAssertEqual(CargoCLI.lookUpPlayTitle("matrix", in: library), .notFound)
    }

    func testPlayActionPicksTheNextEpisodeAndTheResumePoint() throws {
        let show = libraryItem("show:s", "Show", kind: .show, episodes: [1: [1, 2, 3]], tmdbID: 9)
        let title = try XCTUnwrap(show.personalTitle)
        let catalog = CargoPersonalCatalog(entries: [
            CargoPersonalMediaEntry(
                title: title, episode: CargoPersonalEpisode(season: 1, episode: 1), isWatched: true, updatedAt: Date()
            )
        ])
        XCTAssertEqual(
            try CargoCLI.playAction(for: show, season: nil, episode: nil, startAt: nil, playbackProgress: [], personalCatalog: catalog),
            .play(libraryItemID: "show:s", season: 1, episode: 2, startAt: nil)
        )
        let progress = CargoRemotePlaybackProgress(
            libraryItemID: "show:s", season: 1, episode: 3, positionSeconds: 600, durationSeconds: 3000,
            updatedAt: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(
            try CargoCLI.playAction(
                for: show, season: nil, episode: nil, startAt: nil, playbackProgress: [progress], personalCatalog: catalog
            ),
            .play(libraryItemID: "show:s", season: 1, episode: 3, startAt: 600)
        )
        XCTAssertEqual(
            try CargoCLI.playAction(for: show, season: 1, episode: 1, startAt: nil, playbackProgress: [progress], personalCatalog: catalog),
            .play(libraryItemID: "show:s", season: 1, episode: 1, startAt: nil)
        )
        let movie = libraryItem("movie:m", "Movie")
        let saved = CargoRemotePlaybackProgress(
            libraryItemID: "movie:m", season: nil, episode: nil, positionSeconds: 1200, durationSeconds: 6000, updatedAt: Date()
        )
        XCTAssertEqual(
            try CargoCLI.playAction(for: movie, season: nil, episode: nil, startAt: nil, playbackProgress: [saved], personalCatalog: .init()),
            .play(libraryItemID: "movie:m", season: nil, episode: nil, startAt: 1200)
        )
    }

    func testDigestAndTonightParseTheirFlags() throws {
        XCTAssertEqual(try CargoCLI.parseDigestDays([]), 7)
        XCTAssertEqual(try CargoCLI.parseDigestDays(["--days", "30"]), 30)
        XCTAssertThrowsError(try CargoCLI.parseDigestDays(["--days", "0"]))
        XCTAssertEqual(
            try CargoCLI.parseTonight(["--minutes", "45", "--mood", "Scary"], limit: 2),
            CargoTonightRequest(minutes: 45, mood: .scary, limit: 2)
        )
        XCTAssertEqual(try CargoCLI.parseTonight(["--minutes", "120"], limit: nil), CargoTonightRequest(minutes: 120))
        XCTAssertThrowsError(try CargoCLI.parseTonight([], limit: nil))
        XCTAssertThrowsError(try CargoCLI.parseTonight(["--minutes", "90", "--mood", "solo"], limit: nil))
        XCTAssertThrowsError(try CargoCLI.parseTonight(["--minutes", "5"], limit: nil))
    }

    func testGetPreviewAndConfirm() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_get", input: ["key": "tt35511966"]), ["get", "tt35511966"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_discover_networks", input: [:]), ["discover", "networks"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_get", input: [
                "key": "tmdb:tv:1396", "season": 2, "episode": 5, "pick": 3, "confirm": true
            ]),
            ["get", "tmdb:tv:1396", "--season", "2", "--episode", "5", "--pick", "3", "--confirm"]
        )
    }

    func testLibraryActivityPlayback() throws {
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_library", input: ["action": "find", "text": "bola", "limit": 3]),
            ["library", "find", "bola", "--limit", "3"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_library", input: ["action": "show", "id": "movie:X (2020)"]),
            ["library", "show", "movie:X (2020)"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_library", input: ["action": "files", "id": "show:Y (2021)"]),
            ["library", "files", "show:Y (2021)"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_activity", input: ["since": "12h", "warnings_only": true]),
            ["activity", "--since", "12h", "--warnings"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "check", "id": "show:S", "season": 1, "episode": 2]),
            ["playback", "check", "show:S", "--season", "1", "--episode", "2"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "check"]))
    }

    func testMarkersToolBuildsTheCommand() throws {
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_markers", input: ["id": "show:S", "season": 1, "episode": 2, "fresh": true]),
            ["markers", "show:S", "--season", "1", "--episode", "2", "--fresh"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_markers", input: ["id": "movie:M"]), ["markers", "movie:M"])
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_markers", input: [:]))
    }

    func testWritesNeedTheirArguments() throws {
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_watched", input: ["key": "tmdb:tv:1", "season": 1, "episode": 3, "watched": false]),
            ["watched", "set", "tmdb:tv:1", "1", "3", "--unwatched"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_viewing_entry", input: ["action": "date", "id": "E", "date": "2026-11-30"]),
            ["watched", "date", "E", "2026-11-30"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_viewing_entry", input: ["action": "remove", "id": "E"]), ["watched", "remove", "E"])
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_viewing_entry", input: ["action": "date", "id": "E"]))
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_trash", input: ["action": "prepare", "id": "movie:X"]), ["trash", "movie:X"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_trash", input: ["action": "confirm", "id": "P"]), ["trash", "confirm", "P"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "retry", "id": 7]), ["transfer", "retry", "7"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "add", "url": "magnet:?x"]), ["transfer", "add", "magnet:?x"])
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "retry"]))
    }

    func testPlaybackReportArguments() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "report"]), ["playback", "report"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "report", "since": "24h"]),
            ["playback", "report", "--since", "24h"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(
                forTool: "cargo_playback",
                input: ["action": "soak", "ids": ["movie:A", "movie:B"], "capabilities": "legacy", "paced": 10]
            ),
            ["playback", "soak", "movie:A", "movie:B", "--capabilities", "legacy", "--paced", "10"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "soak"]), ["playback", "soak"])
    }

    func testSinceParsing() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(CargoCLI.parseSince("12h", now: now), now.addingTimeInterval(-12 * 3600))
        XCTAssertEqual(CargoCLI.parseSince("3d", now: now), now.addingTimeInterval(-3 * 86_400))
        XCTAssertEqual(CargoCLI.parseSince("30m", now: now), now.addingTimeInterval(-1800))
        XCTAssertNotNil(CargoCLI.parseSince("2026-12-05T10:00:00Z", now: now))
        XCTAssertNil(CargoCLI.parseSince("soon", now: now))
    }
}
