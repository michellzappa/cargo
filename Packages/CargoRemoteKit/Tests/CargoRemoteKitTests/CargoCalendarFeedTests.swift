import XCTest
@testable import CargoRemoteKit

final class CargoCalendarFeedTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext)))
    }

    private func events() throws -> [CargoCalendarEvent] {
        let dune = CargoMovieRelease(
            title: "Dune: Part Two", year: 2024, tmdbID: 693134, digitalDay: "2026-12-10", checkedAt: Date()
        )
        return [
            try XCTUnwrap(CargoCalendarFeed.episode(
                showTMDBID: 95396, show: "Severance", season: 2, episode: 3, name: "Who Is Alive?", airDate: "2026-12-12"
            )),
            try XCTUnwrap(CargoCalendarFeed.digitalRelease(dune)),
            try XCTUnwrap(CargoCalendarFeed.episode(
                showTMDBID: 1, show: "The Long Title Show, Revisited; Again", season: 1, episode: 1,
                name: "A very long episode name that keeps going well past the seventy-five octet line limit",
                airDate: "2026-12-31"
            )),
            // The same episode again: the feed keeps the first.
            try XCTUnwrap(CargoCalendarFeed.episode(
                showTMDBID: 95396, show: "Severance", season: 2, episode: 3, name: "Duplicate", airDate: "2026-12-12"
            ))
        ]
    }

    func testFeedMatchesTheFixture() throws {
        let stamp = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T08:00:00Z"))
        let feed = CargoCalendarFeed.render(try events(), stamp: stamp)
        let expected = String(decoding: try fixture("CalendarFeed", "ics"), as: UTF8.self)
        XCTAssertEqual(feed.replacingOccurrences(of: "\r\n", with: "\n"), expected)
    }

    func testFeedUsesCRLFAndShortLines() throws {
        let feed = CargoCalendarFeed.render(try events(), stamp: Date())
        XCTAssertTrue(feed.hasSuffix("END:VCALENDAR\r\n"))
        XCTAssertFalse(feed.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        for line in feed.components(separatedBy: "\r\n") {
            XCTAssertLessThanOrEqual(line.utf8.count, 75, line)
        }
    }

    func testUIDsAreStable() throws {
        let first = try XCTUnwrap(CargoCalendarFeed.episode(
            showTMDBID: 95396, show: "Severance", season: 2, episode: 3, name: nil, airDate: "2026-12-12"
        ))
        let renamed = try XCTUnwrap(CargoCalendarFeed.episode(
            showTMDBID: 95396, show: "Severance (2022)", season: 2, episode: 3, name: "New name", airDate: "2026-12-19"
        ))
        XCTAssertEqual(first.uid, renamed.uid)
        XCTAssertEqual(first.summary, "Severance S02E03")
    }

    func testEventsNeedARealDay() {
        XCTAssertNil(CargoCalendarFeed.episode(showTMDBID: 1, show: "S", season: 1, episode: 1, name: nil, airDate: "TBA"))
        XCTAssertNil(CargoCalendarFeed.episode(showTMDBID: 1, show: "S", season: 1, episode: 1, name: nil, airDate: "2026-13-40"))
        XCTAssertNil(CargoCalendarFeed.digitalRelease(
            CargoMovieRelease(title: "M", tmdbID: 2, digitalDay: nil, checkedAt: Date())
        ))
    }

    func testEscapingAndFolding() {
        XCTAssertEqual(CargoCalendarFeed.escape("a,b;c\\d\ne"), "a\\,b\\;c\\\\d\\ne")
        let long = String(repeating: "é", count: 60)
        let lines = CargoCalendarFeed.fold("SUMMARY:" + long)
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertTrue(lines.dropFirst().allSatisfy { $0.hasPrefix(" ") })
        XCTAssertTrue(lines.allSatisfy { $0.utf8.count <= 75 })
        XCTAssertEqual(lines.enumerated().map { $0.offset == 0 ? $0.element : String($0.element.dropFirst()) }.joined(), "SUMMARY:" + long)
    }

    func testDigitalDayPrefersTheRegionThenTheUSThenTheEarliest() throws {
        let dates = try JSONDecoder().decode(CargoTMDBReleaseDates.self, from: try fixture("TMDBReleaseDates", "json"))
        XCTAssertEqual(dates.digitalReleaseDay(region: "GB"), "2024-03-25")
        XCTAssertEqual(dates.digitalReleaseDay(region: "NL"), "2024-04-16")
        let noUS = try JSONDecoder().decode(CargoTMDBReleaseDates.self, from: Data("""
        {"results":[{"iso_3166_1":"DE","release_dates":[{"type":4,"release_date":"2024-04-11T00:00:00.000Z"}]},
        {"iso_3166_1":"GB","release_dates":[{"type":4,"release_date":"2024-03-25T00:00:00.000Z"},{"type":3,"release_date":"2024-01-01T00:00:00.000Z"}]}]}
        """.utf8))
        XCTAssertEqual(noUS.digitalReleaseDay(region: "NL"), "2024-03-25")
        let none = try JSONDecoder().decode(CargoTMDBReleaseDates.self, from: Data(#"{"results":[]}"#.utf8))
        XCTAssertNil(none.digitalReleaseDay(region: "US"))
    }

    func testReleaseDayNotice() {
        func release(_ title: String, _ day: String?, noticed: Bool = false) -> CargoMovieRelease {
            CargoMovieRelease(title: title, tmdbID: title.count, digitalDay: day, checkedAt: Date(), noticedAt: noticed ? Date() : nil)
        }
        let releases = [
            release("Today", "2026-12-06"), release("Missed", "2026-12-04"), release("Old", "2026-12-01"),
            release("Told", "2026-12-06", noticed: true), release("Future", "2026-12-07"), release("Unknown", nil)
        ]
        let due = CargoMovieReleaseNotice.due(releases, today: "2026-12-06", earliest: "2026-12-03")
        XCTAssertEqual(due.map(\.title), ["Missed", "Today"])
        XCTAssertEqual(
            CargoMovieReleaseNotice.notice(for: [release("Dune", "2026-12-06")])?.body,
            "Dune from your Watchlist is out digitally."
        )
        XCTAssertEqual(CargoMovieReleaseNotice.notice(for: due)?.title, "2 Watchlist movies are out")
        XCTAssertNil(CargoMovieReleaseNotice.notice(for: []))
    }
}
