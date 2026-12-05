import XCTest
@testable import CargoRemoteKit

final class CargoYouTubeFollowTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func follow(checked: Date? = nil, seen: [String] = []) -> CargoYouTubeFollow {
        CargoYouTubeFollow(
            channelID: "UCHnyfMqiRRG1u-2MsSQLbXA", title: "Veritasium", followedAt: start, lastCheckedAt: checked, seenVideoIDs: seen
        )
    }

    func testDueWhenNeverCheckedOrAfterThreeHours() {
        XCTAssertTrue(CargoYouTubeFollowRules.isDue(follow(), now: start))
        let checked = follow(checked: start)
        XCTAssertFalse(CargoYouTubeFollowRules.isDue(checked, now: start.addingTimeInterval(3 * 3600 - 1)))
        XCTAssertTrue(CargoYouTubeFollowRules.isDue(checked, now: start.addingTimeInterval(3 * 3600)))
    }

    func testNewVideosAreTheUnseenOnesAmongTheFiveNewest() {
        let ids = ["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3", "aaaaaaaaaa4", "aaaaaaaaaa5", "aaaaaaaaaa6"]
        XCTAssertEqual(CargoYouTubeFollowRules.newVideoIDs(latest: ids, follow: follow()), Array(ids.prefix(5)))
        let seen = follow(seen: ["aaaaaaaaaa2"])
        XCTAssertEqual(
            CargoYouTubeFollowRules.newVideoIDs(latest: ids, follow: seen),
            ["aaaaaaaaaa1", "aaaaaaaaaa3", "aaaaaaaaaa4", "aaaaaaaaaa5"]
        )
        XCTAssertEqual(CargoYouTubeFollowRules.newVideoIDs(latest: ["bad"], follow: follow()), [])
    }

    func testLedgerKeepsNewestFirstAndIsCapped() {
        XCTAssertEqual(CargoYouTubeFollowRules.ledger(adding: ["b", "a"], to: ["a", "c"]), ["b", "a", "c"])
        let many = (0..<80).map { "id\($0)" }
        XCTAssertEqual(CargoYouTubeFollowRules.ledger(adding: [], to: many).count, CargoYouTubeFollowRules.seenLimit)
    }

    func testFollowRoundTripsAsJSON() throws {
        let value = follow(checked: start, seen: ["aaaaaaaaaa1"])
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(CargoYouTubeFollow.self, from: encoder.encode(value)), value)
    }
}
