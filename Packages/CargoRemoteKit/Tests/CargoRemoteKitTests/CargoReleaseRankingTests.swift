import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoReleaseRankingTests: XCTestCase {
    private func release(
        _ id: String, _ title: String, seeders: Int64, gigabytes: Double, imdbID: String? = nil
    ) -> CargoRemoteSearchResult {
        CargoRemoteSearchResult(
            id: id, title: title, indexer: "x", link: "magnet:\(id)", imdbID: imdbID, peers: 0, seeders: seeders,
            size: Int64(gigabytes * 1_000_000_000), source: "", uploadedAt: "", releaseInfo: nil
        )
    }

    func testQuery() {
        XCTAssertEqual(CargoReleaseRanking.query(title: " Dune ", year: 2021), "Dune 2021")
        XCTAssertEqual(CargoReleaseRanking.query(title: "Dune"), "Dune")
        XCTAssertEqual(CargoReleaseRanking.query(title: "Severance", year: 2022, season: 2), "Severance S02")
        XCTAssertEqual(CargoReleaseRanking.query(title: "Severance", season: 2, episode: 5), "Severance S02E05")
    }

    func testRankingPutsSaneHighDefinitionFirst() {
        let ranked = CargoReleaseRanking.ranked([
            release("sd", "Dune 2021 720p", seeders: 900, gigabytes: 1),
            release("remux", "Dune 2021 2160p REMUX", seeders: 500, gigabytes: 60),
            release("fewer", "Dune 2021 1080p WEB", seeders: 100, gigabytes: 3),
            release("best", "Dune 2021 1080p BluRay", seeders: 300, gigabytes: 8),
            release("sample", "Dune 2021 1080p", seeders: 900, gigabytes: 0.05)
        ])
        XCTAssertEqual(ranked.map(\.id), ["best", "fewer", "sample", "remux", "sd"])
    }

    func testSmallerFileWinsATie() {
        let ranked = CargoReleaseRanking.ranked([
            release("big", "A 1080p", seeders: 10, gigabytes: 9),
            release("small", "A 1080p", seeders: 10, gigabytes: 2)
        ])
        XCTAssertEqual(ranked.map(\.id), ["small", "big"])
    }

    func testOtherTitleIDIsDropped() {
        let ranked = CargoReleaseRanking.ranked([
            release("a", "A 1080p", seeders: 1, gigabytes: 2, imdbID: "tt1"),
            release("b", "B 1080p", seeders: 2, gigabytes: 2, imdbID: "tt2"),
            release("c", "C 1080p", seeders: 3, gigabytes: 2)
        ], imdbID: "tt1")
        XCTAssertEqual(ranked.map(\.id), ["c", "a"])
    }

    func testStageMatcher() {
        func match(_ name: String, _ title: String, _ year: Int?) -> Bool {
            CargoTitleStageMatcher.matches(releaseName: name, displayName: nil, title: title, year: year)
        }
        XCTAssertTrue(match("Dune.2021.1080p.WEB-DL.x264-GRP", "Dune", 2021))
        XCTAssertFalse(match("Dune.Part.Two.2024.1080p.WEB-DL.x264-GRP", "Dune", 2021))
        XCTAssertFalse(match("Dune.1984.1080p.BluRay.x264", "Dune", 2021))
        XCTAssertTrue(match("Severance.S02E05.1080p.WEB.h264-GRP", "Severance", 2022))
        XCTAssertTrue(match("Severance.S02.1080p.WEB.h264-GRP", "Severance", nil))
        XCTAssertFalse(match("Severance.Behind.the.Scenes.1080p", "Severance", nil))
    }
}
