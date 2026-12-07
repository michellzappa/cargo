import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoReturningSeriesTests: XCTestCase {
    private func facts(
        status: String? = "Returning Series", counts: [Int: Int] = [1: 8, 2: 8], next: Int? = nil, last: Int? = nil
    ) -> CargoReturningSeries.Facts {
        .init(showStatus: status, episodeCounts: counts, nextEpisodeSeason: next, lastEpisodeSeason: last)
    }

    func testOffersTheNewestSeasonTheLibraryLacks() {
        XCTAssertEqual(CargoReturningSeries.newSeasonBeyondLibrary(facts(), librarySeasons: [1]), 2)
    }

    func testNextEpisodeSeasonCountsBeforeTmdbListsEpisodes() {
        let announced = facts(counts: [1: 8, 2: 8], next: 3)
        XCTAssertEqual(CargoReturningSeries.newSeasonBeyondLibrary(announced, librarySeasons: [1, 2]), 3)
    }

    func testLibrarySeasonsUpToDateOffersNothing() {
        XCTAssertNil(CargoReturningSeries.newSeasonBeyondLibrary(facts(), librarySeasons: [1, 2]))
    }

    func testEndedSeriesOffersNothing() {
        XCTAssertNil(CargoReturningSeries.newSeasonBeyondLibrary(facts(status: "Ended"), librarySeasons: [1]))
        XCTAssertNil(CargoReturningSeries.newSeasonBeyondLibrary(facts(status: nil), librarySeasons: [1]))
    }

    func testStatusMatchIgnoresCase() {
        XCTAssertEqual(CargoReturningSeries.newSeasonBeyondLibrary(facts(status: "returning series"), librarySeasons: [1]), 2)
    }

    func testEmptyLibraryAndSpecialsOfferNothing() {
        XCTAssertNil(CargoReturningSeries.newSeasonBeyondLibrary(facts(), librarySeasons: [Int]()))
        XCTAssertNil(CargoReturningSeries.newSeasonBeyondLibrary(facts(), librarySeasons: [0]))
    }

    func testSpecialsAndEmptySeasonsAreNotNewest() {
        XCTAssertEqual(CargoReturningSeries.newestSeason(facts(counts: [0: 5, 1: 8, 2: 0])), 1)
        XCTAssertNil(CargoReturningSeries.newestSeason(facts(counts: [:])))
    }

    func testFirstSightingIsABaselineWithNoNotice() {
        let outcome = CargoSeasonNotice.evaluate(
            followed: [.init(tmdbID: 7, title: "Severance", newestSeason: 2)], seen: [:]
        )
        XCTAssertTrue(outcome.due.isEmpty)
        XCTAssertEqual(outcome.seen, ["7": 2])
    }

    func testNewerSeasonGetsOneNotice() {
        let followed = [CargoSeasonNotice.Followed(tmdbID: 7, title: "Severance", newestSeason: 3)]
        let first = CargoSeasonNotice.evaluate(followed: followed, seen: ["7": 2])
        XCTAssertEqual(first.due.map(\.season), [3])
        let again = CargoSeasonNotice.evaluate(followed: followed, seen: first.seen)
        XCTAssertTrue(again.due.isEmpty)
    }

    func testUnfollowedSeriesLeavesTheMapAndUnknownSeasonKeepsIt() {
        let outcome = CargoSeasonNotice.evaluate(
            followed: [.init(tmdbID: 8, title: "Andor", newestSeason: nil)], seen: ["7": 2, "8": 1]
        )
        XCTAssertEqual(outcome.seen, ["8": 1])
    }

    func testNoticeNamesOneOrMoreSeries() {
        let one = CargoSeasonNotice.notice(for: [.init(tmdbID: 7, title: "Severance", season: 3)])
        XCTAssertEqual(one?.title, "New season")
        XCTAssertEqual(one?.body.contains("Severance"), true)
        let two = CargoSeasonNotice.notice(for: [
            .init(tmdbID: 8, title: "Andor", season: 2), .init(tmdbID: 7, title: "Severance", season: 3)
        ])
        XCTAssertEqual(two?.title, "2 followed series have a new season")
        XCTAssertNil(CargoSeasonNotice.notice(for: []))
    }

    func testDiscoverSourcesRoundTripAndAreTvOnly() throws {
        for source in [CargoDiscoverQuerySource.premieres, .onTheAir, .returning] {
            let data = try JSONEncoder().encode(source)
            XCTAssertEqual(try JSONDecoder().decode(CargoDiscoverQuerySource.self, from: data), source)
            XCTAssertTrue(source.isOffered(for: .tv))
            XCTAssertFalse(source.isOffered(for: .movie))
            XCTAssertNil(CargoDiscoverQuery(kind: .movie, source: source).validated())
            XCTAssertNotNil(CargoDiscoverQuery(kind: .tv, source: source).validated())
        }
    }
}
