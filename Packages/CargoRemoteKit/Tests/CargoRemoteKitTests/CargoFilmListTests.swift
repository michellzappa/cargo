import CargoRemoteKit
import XCTest

final class CargoFilmListTests: XCTestCase {
    func testLetterboxdPageReadsRankSlugTitleAndYear() {
        let html = """
            <div data-item-name="Harakiri (1962)" data-film-id="1" data-item-slug="harakiri"></div>
            <div data-item-name="Schindler&#039;s List (1993)" data-item-slug="schindlers-list"></div>
            """
        XCTAssertEqual(CargoFilmListParsers.letterboxdPage(html, firstRank: 101), [
            .init(rank: 101, slug: "harakiri", title: "Harakiri", year: 1962),
            .init(rank: 102, slug: "schindlers-list", title: "Schindler's List", year: 1993)
        ])
    }

    func testLetterboxdFilmReadsIDs() {
        let html = """
            <body data-tmdb-type="movie" data-tmdb-id="14537"><a href="http://www.imdb.com/title/tt0056058/maindetails">
            """
        let film = CargoFilmListParsers.letterboxdFilm(html)
        XCTAssertEqual(film.tmdbID, 14537)
        XCTAssertEqual(film.imdbID, "tt0056058")
        XCTAssertFalse(film.isTV)
    }

    func testCriterionKeepsOneRowPerSpineAndDropsRowsWithoutIDs() throws {
        let json = """
            {"results":{"bindings":[
              {"spine":{"value":"2"},"imdb":{"value":"tt0047478"},"fLabel":{"value":"Seven Samurai"}},
              {"spine":{"value":"1"},"fLabel":{"value":"No IDs"}},
              {"spine":{"value":"2"},"imdb":{"value":"tt0047478"},"tmdb":{"value":"346"},
               "fLabel":{"value":"Seven Samurai"},"year":{"value":"1954"}}
            ]}}
            """
        let entries = try CargoFilmListParsers.criterion(Data(json.utf8))
        XCTAssertEqual(entries, [
            CargoFilmListEntry(rank: 2, title: "Seven Samurai", year: 1954, tmdbID: 346, imdbID: "tt0047478")
        ])
    }

    func testRefreshIsWeeklyAndRetriesAfterAFailure() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let policy = CargoFilmListRefreshPolicy.self
        XCTAssertTrue(policy.isDue(refreshedAt: nil, attemptedAt: nil, now: now))
        XCTAssertFalse(policy.isDue(refreshedAt: now.addingTimeInterval(-86_400), attemptedAt: nil, now: now))
        let old = now.addingTimeInterval(-8 * 86_400)
        XCTAssertFalse(policy.isDue(refreshedAt: old, attemptedAt: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(policy.isDue(refreshedAt: old, attemptedAt: now.addingTimeInterval(-7 * 3600), now: now))
    }

    func testAShortFetchNeverReplacesTheSavedList() {
        XCTAssertFalse(CargoFilmListRefreshPolicy.accepts(count: 100, savedCount: nil, list: .imdbTop250))
        XCTAssertFalse(CargoFilmListRefreshPolicy.accepts(count: 1000, savedCount: 1274, list: .criterion))
        XCTAssertTrue(CargoFilmListRefreshPolicy.accepts(count: 1270, savedCount: 1274, list: .criterion))
    }

    func testMembershipMatchesEitherIDAndKeepsMoviesAndTVApart() {
        let lists = [CargoFilmListData(
            list: .criterion, entries: [CargoFilmListEntry(rank: 2, title: "Seven Samurai", tmdbID: 346, imdbID: "tt0047478")],
            refreshedAt: Date()
        )]
        let byIMDb = CargoTitleRef(mediaType: .movie, tmdbID: nil, imdbID: "tt0047478")
        let byTMDB = CargoTitleRef(mediaType: .movie, tmdbID: 346, imdbID: nil)
        let series = CargoTitleRef(mediaType: .tv, tmdbID: 346, imdbID: nil)
        XCTAssertEqual(CargoFilmListIndex.memberships(of: byIMDb, in: lists).map(\.line), ["Criterion Collection · Spine 2"])
        XCTAssertEqual(CargoFilmListIndex.memberships(of: byTMDB, in: lists).map(\.rank), [2])
        XCTAssertTrue(CargoFilmListIndex.memberships(of: series, in: lists).isEmpty)
    }

    func testEntryAndSourceRoundTripOnTheWire() throws {
        let entry = CargoFilmListEntry(rank: 1, title: "Harakiri", year: 1962, tmdbID: 14537, imdbID: "tt0056058")
        XCTAssertEqual(try JSONDecoder().decode(CargoFilmListEntry.self, from: JSONEncoder().encode(entry)), entry)
        let source = CargoDiscoverQuerySource.filmList(.letterboxd500)
        XCTAssertEqual(
            try JSONDecoder().decode(CargoDiscoverQuerySource.self, from: JSONEncoder().encode(source)), source
        )
    }
}
