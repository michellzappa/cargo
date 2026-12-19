import XCTest
@testable import CargoRemoteKit

final class CargoFollowedListSourceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeMatch(
        _ id: Int, title: String, inLibrary: Bool = false, onWatchlist: Bool = false, isWatched: Bool = false
    ) -> CargoListImportMatch {
        CargoListImportMatch(
            extractedTitle: title,
            extractedYear: 2024,
            blurb: nil,
            hit: CargoIMDbLiteSearchHit(
                tmdbID: id, imdbID: nil, mediaType: .movie, title: title, year: 2024,
                overview: nil, posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: onWatchlist
            ),
            confidence: 0.95,
            inLibrary: inLibrary,
            onWatchlist: onWatchlist,
            isWatched: isWatched
        )
    }

    func testDueScheduleRespectsPauseAndInterval() {
        let fresh = CargoFollowedListSource(url: "https://example.com/list", name: "Criterion", interval: .weekly, createdAt: now)
        XCTAssertTrue(fresh.isDue(now: now))

        var paused = fresh
        paused.paused = true
        XCTAssertFalse(paused.isDue(now: now))

        var checked = fresh
        checked.lastCheckedAt = now
        XCTAssertFalse(checked.isDue(now: now.addingTimeInterval(6 * 86_400)))
        XCTAssertTrue(checked.isDue(now: now.addingTimeInterval(7 * 86_400)))
    }

    func testRecordingCheckSurfacesOnlyNewUnseenUnsavedUnwatchedMatches() {
        let source = CargoFollowedListSource(
            url: "https://example.com/list",
            name: "Criterion",
            interval: .weekly,
            createdAt: now,
            seenTitleKeys: ["tmdb:movie:1"]
        )
        let review = CargoListImportReview(
            sourceURL: "https://example.com/list",
            sourceName: "Criterion",
            pageTitle: nil,
            method: .structured,
            matches: [
                makeMatch(1, title: "Already Seen"),
                makeMatch(2, title: "Already Saved", onWatchlist: true),
                makeMatch(3, title: "Already Watched", isWatched: true),
                makeMatch(4, title: "Brand New")
            ],
            unmatched: [],
            truncated: false
        )

        let (updated, newMatches) = source.recordingCheck(review: review, now: now)
        XCTAssertEqual(newMatches.map(\.id), ["tmdb:movie:4"])
        XCTAssertEqual(updated.pendingKeys, ["tmdb:movie:4"])
        XCTAssertEqual(Set(updated.seenTitleKeys), Set(["tmdb:movie:1", "tmdb:movie:2", "tmdb:movie:3", "tmdb:movie:4"]))
        XCTAssertEqual(updated.lastCheckedAt, now)
        XCTAssertNil(updated.lastError)

        let afterReview = updated.markingReviewed(keys: ["tmdb:movie:4"])
        XCTAssertTrue(afterReview.pendingKeys.isEmpty)
        XCTAssertTrue(afterReview.seenTitleKeys.contains("tmdb:movie:4"))
    }
}
