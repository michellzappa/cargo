import XCTest
@testable import CargoRemoteKit

final class CargoYouTubeSearchTests: XCTestCase {
    func testLinkParserReadsEveryLinkForm() {
        let id = "dQw4w9WgXcQ"
        let links = [
            "https://www.youtube.com/watch?v=\(id)",
            "https://youtube.com/watch?feature=share&v=\(id)&t=10s",
            "http://m.youtube.com/watch?v=\(id)",
            "https://music.youtube.com/watch?v=\(id)&list=abc",
            "https://youtu.be/\(id)",
            "https://youtu.be/\(id)?si=xyz",
            "https://www.youtube.com/shorts/\(id)",
            "https://www.youtube.com/live/\(id)?feature=share",
            "youtu.be/\(id)",
            "  www.youtube.com/watch?v=\(id)  "
        ]
        for link in links { XCTAssertEqual(CargoYouTubeLink.videoID(from: link), id, link) }
    }

    func testLinkParserRefusesWhatIsNotAVideoLink() {
        let refused = [
            "", "free solo", "https://www.youtube.com/watch?v=short",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQx",
            "https://www.youtube.com/watch?v=dQw4w9WgX!Q",
            "https://www.youtube.com/watch", "https://www.youtube.com/@channel",
            "https://www.youtube.com/playlist?list=PL1234567890A",
            "https://music.youtube.com/shorts/dQw4w9WgXcQ",
            "https://example.com/watch?v=dQw4w9WgXcQ",
            "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
            "watch https://youtu.be/dQw4w9WgXcQ"
        ]
        for text in refused { XCTAssertNil(CargoYouTubeLink.videoID(from: text), text) }
    }

    func testVideoIDRule() {
        XCTAssertTrue(CargoYouTubeLink.isValidID("a-B_9zZ0aAb"))
        XCTAssertFalse(CargoYouTubeLink.isValidID("a-B_9zZ0aA"))
        XCTAssertFalse(CargoYouTubeLink.isValidID("a-B_9zZ0aAbc"))
        XCTAssertFalse(CargoYouTubeLink.isValidID("a-B_9zZ0a.b"))
    }

    func testDurationParser() {
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "PT1H2M3S"), 3_723)
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "PT4M5S"), 245)
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "PT45S"), 45)
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "PT2H"), 7_200)
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "PT10M"), 600)
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "P1DT1H"), 90_000)
        XCTAssertEqual(CargoYouTubeDuration.seconds(fromISO8601: "P0D"), 0)
        for bad in ["", "P", "PT", "1H", "PT1X", "PT1H2", "PTH", "P1H", "PT1ST"] {
            XCTAssertNil(CargoYouTubeDuration.seconds(fromISO8601: bad), bad)
        }
    }

    func testClock() {
        XCTAssertEqual(CargoYouTubeDuration.clock(seconds: 245), "4:05")
        XCTAssertEqual(CargoYouTubeDuration.clock(seconds: 3_723), "1:02:03")
    }

    func testQuotaResetIsNextMidnightPacific() throws {
        let formatter = ISO8601DateFormatter()
        // 2026-12-05 20:00 Pacific (UTC-8) resets at 2026-12-06 00:00 Pacific = 08:00 UTC.
        let evening = try XCTUnwrap(formatter.date(from: "2026-12-06T04:00:00Z"))
        XCTAssertEqual(CargoYouTubeQuota.nextReset(after: evening), formatter.date(from: "2026-12-06T08:00:00Z"))
        // Just after midnight Pacific waits a full day.
        let early = try XCTUnwrap(formatter.date(from: "2026-12-05T08:00:01Z"))
        XCTAssertEqual(CargoYouTubeQuota.nextReset(after: early), formatter.date(from: "2026-12-06T08:00:00Z"))
        // In summer Pacific is UTC-7.
        let summer = try XCTUnwrap(formatter.date(from: "2026-07-15T12:00:00Z"))
        XCTAssertEqual(CargoYouTubeQuota.nextReset(after: summer), formatter.date(from: "2026-07-16T07:00:00Z"))
        // The day the clocks go forward has 23 hours: 2026-03-08.
        let spring = try XCTUnwrap(formatter.date(from: "2026-03-08T09:00:00Z"))
        XCTAssertEqual(CargoYouTubeQuota.nextReset(after: spring), formatter.date(from: "2026-03-09T07:00:00Z"))
    }

    func testDeepLinkRoundTripsAndRefusesOthers() {
        let id = "dQw4w9WgXcQ"
        let url = CargoYouTubeDeepLink.url(forVideo: id)
        XCTAssertEqual(url?.absoluteString, "cargo://youtube/video/\(id)")
        XCTAssertEqual(url.flatMap(CargoYouTubeDeepLink.videoID(from:)), id)
        XCTAssertNil(CargoYouTubeDeepLink.url(forVideo: "short"))
        for text in ["cargo://youtube/video/short", "cargo://youtube/channel/\(id)", "cargo://pair?url=x", "https://youtube.com/video/\(id)"] {
            XCTAssertNil(CargoYouTubeDeepLink.videoID(from: URL(string: text)!), text)
        }
    }
}
