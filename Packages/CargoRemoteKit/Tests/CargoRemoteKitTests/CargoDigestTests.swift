import XCTest
@testable import CargoRemoteKit

final class CargoDigestTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * day) }
    private func dayString(_ offset: Double) -> String { CargoDigestBuilder.dayString(now.addingTimeInterval(offset * day)) }

    private func digest(onMyServices: [CargoDigestServiceTitle]? = nil) -> CargoDigest {
        CargoDigestBuilder.build(
            days: 7, now: now,
            library: [
                CargoDigestTitle(libraryItemID: "movie:Old", title: "Old", kind: "movie", addedAt: ago(30)),
                CargoDigestTitle(libraryItemID: "movie:New", title: "New", kind: "movie", addedAt: ago(1)),
                CargoDigestTitle(libraryItemID: "show:Mid", title: "Mid", kind: "show", addedAt: ago(3))
            ],
            downloadedEpisodes: [
                CargoDigestEpisode(show: "Show", season: 2, episode: 1, at: ago(2)),
                CargoDigestEpisode(show: "Show", season: 1, episode: 8, at: ago(40))
            ],
            airings: [
                CargoDigestAiring(show: "Show", season: 2, episode: 1, airDate: dayString(-3)),
                CargoDigestAiring(show: "Show", season: 2, episode: 1, airDate: dayString(-3)),
                CargoDigestAiring(show: "Other", season: 4, episode: 6, airDate: dayString(-2)),
                CargoDigestAiring(show: "Other", season: 4, episode: 7, name: "Next", airDate: dayString(2)),
                CargoDigestAiring(show: "Far", season: 1, episode: 1, airDate: dayString(30))
            ],
            waiting: [
                CargoTonightCandidate(libraryItemID: "movie:A", kind: .movie, title: "A", addedAt: ago(10)),
                CargoTonightCandidate(libraryItemID: "movie:B", kind: .movie, title: "B", addedAt: ago(1))
            ],
            onMyServices: onMyServices
        )
    }

    func testWindowKeepsOnlyRecentArrivals() {
        let result = digest()
        XCTAssertEqual(result.landed.map(\.title), ["New", "Mid"])
        XCTAssertEqual(result.newEpisodes.map(\.code), ["S02E01"])
    }

    func testSeasonStartsAndComingUp() {
        let result = digest()
        XCTAssertEqual(result.seasonStarts.map(\.show), ["Show"])
        XCTAssertEqual(result.comingUp.map(\.code), ["S04E07"])
    }

    func testWaitingIsNewestFirstAndSummaryCountsEverything() {
        let result = digest(onMyServices: [CargoDigestServiceTitle(key: "tmdb:movie:1", title: "Streamed")])
        XCTAssertEqual(result.waiting.map(\.title), ["B", "A"])
        XCTAssertEqual(result.waitingCount, 2)
        XCTAssertEqual(
            result.summary,
            "Last 7 days: 2 titles landed, 1 new episode, 1 season started, 1 Watchlist title on your services, 2 unwatched titles on the SSD."
        )
        XCTAssertFalse(digest().summary.contains("services"))
    }
}
