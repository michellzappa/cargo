import XCTest
@testable import CargoRemoteKit

final class CargoTheaterHoldTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func path(_ value: String) -> [String] { URL(fileURLWithPath: value).pathComponents }

    private func link(
        _ value: String, collection: Bool = false, expires: TimeInterval? = 3_600, revoked: Bool = false
    ) -> CargoTheaterHold.Link {
        CargoTheaterHold.Link(
            pathComponents: path(value), isCollection: collection,
            expiresAt: expires.map { now.addingTimeInterval($0) }, revokedAt: revoked ? now : nil
        )
    }

    func testMovieLinkHoldsItsFile() {
        XCTAssertTrue(CargoTheaterHold.holds(link("/lib/Movies/Heat.mkv"), target: path("/lib/Movies/Heat.mkv"), now: now))
    }

    func testEpisodeLinkHoldsItsShowFolder() {
        let episode = link("/lib/TV Shows/Severance/Season 1/S01E01.mkv")
        XCTAssertTrue(CargoTheaterHold.holds(episode, target: path("/lib/TV Shows/Severance"), now: now))
    }

    func testSeriesLinkHoldsEachEpisode() {
        let series = link("/lib/TV Shows/Severance", collection: true)
        XCTAssertTrue(CargoTheaterHold.holds(series, target: path("/lib/TV Shows/Severance/Season 1/S01E01.mkv"), now: now))
    }

    func testFileLinkDoesNotHoldItsNeighbour() {
        let episode = link("/lib/TV Shows/Severance/Season 1/S01E01.mkv")
        XCTAssertFalse(CargoTheaterHold.holds(episode, target: path("/lib/TV Shows/Severance/Season 1/S01E02.mkv"), now: now))
    }

    func testUnrelatedLinkDoesNotHold() {
        XCTAssertFalse(CargoTheaterHold.holds(link("/lib/Movies/Heat.mkv"), target: path("/lib/Movies/Alien.mkv"), now: now))
        // Whole components: "Heat 2" is not inside "Heat".
        XCTAssertFalse(CargoTheaterHold.holds(
            link("/lib/Movies/Heat 2/Heat 2.mkv"), target: path("/lib/Movies/Heat"), now: now
        ))
        XCTAssertFalse(CargoTheaterHold.holds(
            link("/lib/Movies/Heat", collection: true), target: path("/lib/Movies/Heat 2/Heat 2.mkv"), now: now
        ))
    }

    func testRevokedAndEndedLinksRelease() {
        XCTAssertFalse(CargoTheaterHold.holds(link("/lib/a.mkv", revoked: true), target: path("/lib/a.mkv"), now: now))
        XCTAssertFalse(CargoTheaterHold.holds(link("/lib/a.mkv", expires: 0), target: path("/lib/a.mkv"), now: now))
        XCTAssertFalse(CargoTheaterHold.holds(link("/lib/a.mkv", expires: -1), target: path("/lib/a.mkv"), now: now))
    }

    func testLinkWithoutEndDateHoldsUntilRevoked() {
        let open = link("/lib/a.mkv", expires: nil)
        XCTAssertTrue(CargoTheaterHold.holds(open, target: path("/lib/a.mkv"), now: now.addingTimeInterval(86_400 * 365)))
        XCTAssertNil(CargoTheaterHold.nextCheck(of: [open]))
        let summary = CargoTheaterHold.summary(of: [open, link("/lib/a.mkv")])
        XCTAssertEqual(summary, CargoTheaterHold.Summary(links: 2, releasesAt: nil, untilRevoked: true))
        XCTAssertEqual(summary?.detail, "2 Theater links · held until revoked")
    }

    func testHoldReleasesAtTheLastEndAndChecksAtTheFirst() {
        let early = link("/lib/a.mkv", expires: 10)
        let late = link("/lib/a.mkv", expires: 20)
        XCTAssertEqual(CargoTheaterHold.nextCheck(of: [late, early]), now.addingTimeInterval(10))
        XCTAssertEqual(
            CargoTheaterHold.summary(of: [early, late]),
            CargoTheaterHold.Summary(links: 2, releasesAt: now.addingTimeInterval(20), untilRevoked: false)
        )
        XCTAssertNil(CargoTheaterHold.summary(of: []))
        XCTAssertTrue(CargoTheaterHold.holds(late, target: path("/lib/a.mkv"), now: now.addingTimeInterval(15)))
        XCTAssertFalse(CargoTheaterHold.holds(early, target: path("/lib/a.mkv"), now: now.addingTimeInterval(15)))
    }

    func testEmptyPathsNeverHold() {
        XCTAssertFalse(CargoTheaterHold.depends(link("/lib/a.mkv"), onTarget: []))
        let empty = CargoTheaterHold.Link(pathComponents: [], isCollection: true, expiresAt: nil, revokedAt: nil)
        XCTAssertFalse(CargoTheaterHold.depends(empty, onTarget: path("/lib/a.mkv")))
    }

    func testRequestFromOlderStateDecodesWithoutHold() throws {
        let json = """
        {"id":"11111111-1111-1111-1111-111111111111","libraryItemID":"movie:a","title":"A",
         "requestedAt":"2026-12-01T00:00:00Z","status":"waitingForShares"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let request = try decoder.decode(CargoLibraryTrashRequest.self, from: Data(json.utf8))
        XCTAssertNil(request.hold)
        XCTAssertEqual(request.statusDetail, "Trash Pending · Theater Shares")
    }

    func testRequestDetailNamesTheHold() throws {
        var request = CargoLibraryTrashRequest(
            id: UUID(), libraryItemID: "movie:a", title: "A", requestedAt: now, status: .waitingForShares,
            hold: CargoTheaterHold.Summary(links: 1, releasesAt: nil, untilRevoked: true)
        )
        XCTAssertEqual(request.statusDetail, "Trash Pending · 1 Theater link · held until revoked")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(CargoLibraryTrashRequest.self, from: encoder.encode(request)), request)
        request.status = .targetChanged
        XCTAssertEqual(request.statusDetail, CargoLibraryTrashRequest.Status.targetChanged.label)
    }
}
