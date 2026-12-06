import XCTest
@testable import CargoRemoteKit

final class CargoYouTubeSeedsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_504_400)

    func testParseTopicChannelAndPlaylist() {
        XCTAssertEqual(CargoYouTubeSeedText.parse("  synth   repair "), .topic("synth repair"))
        XCTAssertEqual(CargoYouTubeSeedText.parse("@achannel"), .channel(.handle("@achannel")))
        XCTAssertEqual(
            CargoYouTubeSeedText.parse("UCuAXFkgsw1L7xaCfnd5JJOw"), .channel(.id("UCuAXFkgsw1L7xaCfnd5JJOw"))
        )
        XCTAssertEqual(
            CargoYouTubeSeedText.parse("https://www.youtube.com/@achannel/videos"), .channel(.handle("@achannel"))
        )
        XCTAssertEqual(
            CargoYouTubeSeedText.parse("https://www.youtube.com/playlist?list=PLabcdefghijklmnop"),
            .playlist("PLabcdefghijklmnop")
        )
        XCTAssertEqual(CargoYouTubeSeedText.parse("PLabcdefghijklmnop"), .playlist("PLabcdefghijklmnop"))
        XCTAssertEqual(CargoYouTubeSeedText.parse("achannel"), .topic("achannel"))
        XCTAssertNil(CargoYouTubeSeedText.parse(""))
        XCTAssertNil(CargoYouTubeSeedText.parse("https://example.com/x"))
    }

    func testDayParsingAndActiveUntilTheEndOfTheDay() throws {
        let day = try XCTUnwrap(CargoYouTubeSeedText.day(from: "2026-12-31"))
        XCTAssertEqual(CargoYouTubeSeedText.isoDay(day), "2026-12-31")
        XCTAssertNil(CargoYouTubeSeedText.day(from: "2026-13-31"))
        XCTAssertNil(CargoYouTubeSeedText.day(from: "tomorrow"))
        let seed = CargoYouTubeSeed(kind: .topic, value: "a", until: day)
        XCTAssertTrue(seed.isActive(now: day.addingTimeInterval(6 * 3_600)))
        XCTAssertFalse(seed.isActive(now: day.addingTimeInterval(13 * 3_600)))
        XCTAssertTrue(CargoYouTubeSeed(kind: .topic, value: "a").isActive(now: now))
    }

    func testDailyCost() {
        let seeds = [
            CargoYouTubeSeed(kind: .topic, value: "a"), CargoYouTubeSeed(kind: .topic, value: "b"),
            CargoYouTubeSeed(kind: .channel, value: "UCuAXFkgsw1L7xaCfnd5JJOw"),
            CargoYouTubeSeed(kind: .playlist, value: "PLabcdefghijklmnop", until: now.addingTimeInterval(-10 * 86_400))
        ]
        let list = CargoYouTubeSeedList(seeds: seeds, now: now)
        XCTAssertEqual(list.dailyUnits, 208)
        XCTAssertEqual(list.costLine, "Seeds cost 208 of 1,500 units a day.")
    }

    func testSummary() throws {
        let seed = CargoYouTubeSeed(
            kind: .channel, value: "x", weight: .boost, until: CargoYouTubeSeedText.day(from: "2026-12-31")
        )
        XCTAssertEqual(seed.summary, "Channel · Boost · until Dec 31, 2026")
        XCTAssertEqual(CargoYouTubeSeed(kind: .topic, value: "x").summary, "Topic")
    }
}
