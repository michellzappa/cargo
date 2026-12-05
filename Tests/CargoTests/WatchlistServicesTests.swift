import Foundation
import XCTest
import CargoRemoteKit
@testable import Cargo

final class WatchlistServicesTests: XCTestCase {
    private func offer(_ id: Int, _ name: String, _ kind: CargoOfferKind = .stream) -> CargoTitleOffer {
        CargoTitleOffer(providerID: id, name: name, kind: kind)
    }

    private func report(mine: [CargoMyService]) -> CargoWatchlistServiceReport {
        let netflix = offer(8, "Netflix"), disney = offer(337, "Disney Plus"), max = offer(1899, "Max")
        return CargoWatchlistServices.report(
            region: "NL",
            titles: [
                .init(key: "tmdb:movie:1", offers: [netflix]),
                .init(key: "tmdb:movie:2", offers: [netflix, max]),
                .init(key: "tmdb:tv:3", offers: [max]),
                .init(key: "tmdb:tv:4", offers: [max, disney]),
                .init(key: "tmdb:movie:5", offers: [])
            ],
            unchecked: 1,
            mine: mine
        )
    }

    func testStatuses() {
        let result = report(mine: [CargoMyService(providerID: 8, name: "Netflix")])
        XCTAssertEqual(result.statuses["tmdb:movie:1"], .onMine)
        XCTAssertEqual(result.statuses["tmdb:tv:3"], .notOnMine)
        XCTAssertEqual(result.statuses["tmdb:movie:5"], .notStreaming)
    }

    func testCountsCheckedAndUnchecked() {
        XCTAssertEqual(report(mine: []).watchlistCount, 6)
        XCTAssertEqual(report(mine: []).statuses["tmdb:movie:1"], .notOnMine)
    }

    func testSummaryText() {
        let netflix = offer(8, "Netflix"), max = offer(1899, "Max"), pluto = offer(300, "Pluto TV", .free)
        XCTAssertEqual(
            CargoTitleAvailability(key: "k", region: "NL", offers: [max, netflix], mineProviderIDs: [8]).summary,
            "On Netflix (yours), Max"
        )
        XCTAssertEqual(CargoTitleAvailability(key: "k", region: "NL", offers: [], mineProviderIDs: []).summary, "Not streaming in NL")
        XCTAssertEqual(
            CargoTitleAvailability(key: "k", region: "NL", offers: [pluto], mineProviderIDs: []).summary,
            "On Pluto TV (free)"
        )
    }

    func testSanitizedServices() {
        let cleaned = CargoMyService.sanitized([
            CargoMyService(providerID: 8, name: " Netflix "),
            CargoMyService(providerID: 8, name: "Dupe"),
            CargoMyService(providerID: 0, name: "Bad ID"),
            CargoMyService(providerID: 9, name: "Prime Video")
        ])
        XCTAssertEqual(cleaned.map(\.providerID), [8, 9])
        XCTAssertEqual(cleaned[0].name, "Netflix")
    }

    func testCLIAndMCPNames() throws {
        XCTAssertTrue(CargoMCP.toolNames.contains("cargo_services"))
        XCTAssertTrue(CargoMCP.toolNames.contains("cargo_availability"))
        XCTAssertFalse(CargoMCP.toolNames.contains("cargo_advisor"))
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_services", input: ["action": "set", "provider_id": 8]),
            ["services", "set", "8"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_watchlist_services", input: [:]), ["watchlist-services"])
    }
}
