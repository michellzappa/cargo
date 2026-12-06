import XCTest
@testable import CargoRemoteKit

final class CargoTonightTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func movie(
        _ id: String, runtime: Int?, genres: [Int] = [], rating: Double? = nil, addedDaysAgo: Double = 100
    ) -> CargoTonightCandidate {
        CargoTonightCandidate(
            libraryItemID: "movie:\(id)", kind: .movie, title: id, genreIDs: genres, rating: rating,
            runtimeMinutes: runtime, addedAt: now.addingTimeInterval(-addedDaysAgo * day)
        )
    }

    private func series(
        _ id: String, runtime: Int?, unwatched: Int, inProgress: Bool = false, genres: [Int] = []
    ) -> CargoTonightCandidate {
        CargoTonightCandidate(
            libraryItemID: "show:\(id)", kind: .series, title: id, genreIDs: genres, runtimeMinutes: runtime,
            nextEpisode: CargoPersonalEpisode(season: 1, episode: 3), unwatchedEpisodes: unwatched,
            isInProgress: inProgress, addedAt: now.addingTimeInterval(-100 * day)
        )
    }

    func testTitlesLongerThanTheTimeAreLeftOut() {
        let result = CargoTonight.pick(
            [movie("Long", runtime: 170), movie("Short", runtime: 95)], minutes: 120, mood: nil, now: now
        )
        XCTAssertEqual(result.picks.map(\.title), ["Short"])
        XCTAssertEqual(result.tooLongCount, 1)
        XCTAssertEqual(result.consideredCount, 2)
    }

    func testMoodRanksMatchingGenresFirstAndAvoidedGenresLast() {
        let candidates = [
            movie("Horror", runtime: 90, genres: [27], rating: 8),
            movie("Comedy", runtime: 90, genres: [35], rating: 6),
            movie("Drama", runtime: 90, genres: [18], rating: 7)
        ]
        let result = CargoTonight.pick(candidates, minutes: 100, mood: .light, now: now)
        XCTAssertEqual(result.picks.map(\.title), ["Comedy", "Drama", "Horror"])
        XCTAssertTrue(result.picks[0].reasons.contains("Fits a light mood: Comedy"))
        XCTAssertEqual(result.picks[0].genres, ["Comedy"])
    }

    func testSeriesCountsTheEpisodesThatFit() throws {
        let result = CargoTonight.pick([series("Show", runtime: 25, unwatched: 6)], minutes: 60, mood: nil, now: now)
        let pick = try XCTUnwrap(result.picks.first)
        XCTAssertEqual(pick.episodesThatFit, 2)
        XCTAssertEqual(pick.episode, "S01E03")
        XCTAssertTrue(pick.reasons.contains("2 episodes of 25 min fit"))
        let few = CargoTonight.pick([series("Show", runtime: 25, unwatched: 1)], minutes: 120, mood: nil, now: now)
        XCTAssertEqual(few.picks.first?.episodesThatFit, 1)
    }

    func testUnknownRuntimeStaysButRanksBelowAGoodFit() {
        let result = CargoTonight.pick(
            [movie("Unknown", runtime: nil), movie("Fits", runtime: 110)], minutes: 120, mood: nil, now: now
        )
        XCTAssertEqual(result.picks.map(\.title), ["Fits", "Unknown"])
        XCTAssertTrue(result.picks[1].reasons.contains("Runtime unknown"))
    }

    func testSeriesInProgressAndNewTitlesRankHigher() {
        let result = CargoTonight.pick(
            [series("Fresh", runtime: 30, unwatched: 4), series("Going", runtime: 30, unwatched: 4, inProgress: true)],
            minutes: 60, mood: nil, now: now
        )
        XCTAssertEqual(result.picks.first?.title, "Going")
        let new = CargoTonight.score(movie("New", runtime: 90, addedDaysAgo: 2), minutes: 90, mood: nil, now: now)
        XCTAssertEqual(new?.reasons.contains("New on the SSD"), true)
    }

    func testLimitAndSummary() {
        let candidates = (1...8).map { movie("M\($0)", runtime: 90) }
        let result = CargoTonight.pick(candidates, minutes: 100, mood: .tense, limit: 3, now: now)
        XCTAssertEqual(result.picks.count, 3)
        XCTAssertEqual(result.summary, "3 picks for 100 minutes for a tense mood, from 8 unwatched titles on the SSD.")
        XCTAssertEqual(
            CargoTonight.pick([], minutes: 60, mood: nil, now: now).summary, "Nothing unwatched waits on the SSD."
        )
        XCTAssertEqual(
            CargoTonight.pick([movie("Long", runtime: 200)], minutes: 60, mood: nil, now: now).summary,
            "Nothing unwatched on the SSD fits in 60 minutes."
        )
    }

    func testRequestDecodesTheMood() throws {
        let request = try JSONDecoder().decode(
            CargoTonightRequest.self, from: Data(#"{"minutes":90,"mood":"thoughtful"}"#.utf8)
        )
        XCTAssertEqual(request, CargoTonightRequest(minutes: 90, mood: .thoughtful))
        XCTAssertThrowsError(
            try JSONDecoder().decode(CargoTonightRequest.self, from: Data(#"{"minutes":90,"mood":"solo"}"#.utf8))
        )
    }
}
