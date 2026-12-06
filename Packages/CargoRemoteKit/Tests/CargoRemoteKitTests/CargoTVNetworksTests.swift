import XCTest
@testable import CargoRemoteKit

final class CargoTVNetworksTests: XCTestCase {
    func testEveryNetworkHasAUniquePositiveIDAndAName() {
        let all = CargoTVNetworks.all
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        for network in all {
            XCTAssertGreaterThan(network.id, 0, network.name)
            XCTAssertFalse(network.name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    func testUnitedKingdomAndBrazilComeFirst() {
        XCTAssertEqual(CargoTVNetworks.countries.map(\.code), ["GB", "BR", "US"])
        XCTAssertTrue(CargoTVNetworks.countries.allSatisfy { !$0.networks.isEmpty })
    }

    func testRegionMovesItsCountryFirst() {
        XCTAssertEqual(CargoTVNetworks.countries(region: "us").map(\.code), ["US", "GB", "BR"])
        XCTAssertEqual(CargoTVNetworks.countries(region: "BR").map(\.code), ["BR", "GB", "US"])
        XCTAssertEqual(CargoTVNetworks.countries(region: "NL").map(\.code), ["GB", "BR", "US"])
        XCTAssertEqual(CargoTVNetworks.countries(region: nil).map(\.code), ["GB", "BR", "US"])
    }

    func testNetworkSourceIsTVOnly() {
        let source = CargoTVNetwork(id: 4, name: "BBC One").source
        XCTAssertEqual(source, .network(id: 4, name: "BBC One"))
        XCTAssertTrue(source.isOffered(for: .tv))
        XCTAssertFalse(source.isOffered(for: .movie))
        XCTAssertNotNil(CargoDiscoverQuery(kind: .tv, source: source).validated())
        XCTAssertNil(CargoDiscoverQuery(kind: .movie, source: source).validated())
        XCTAssertNil(CargoDiscoverQuery(kind: .tv, source: .network(id: 0, name: "")).validated())
    }

    func testNetworkSourceJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(CargoDiscoverQuerySource.network(id: 60, name: "TV Globo")), as: UTF8.self)
        XCTAssertEqual(json, #"{"id":60,"name":"TV Globo","type":"network"}"#)
        XCTAssertEqual(
            try JSONDecoder().decode(CargoDiscoverQuerySource.self, from: Data(json.utf8)),
            .network(id: 60, name: "TV Globo")
        )
    }

    func testSplitPutsMyServicesFirstInMyOrder() {
        let streamers = [
            CargoDiscoverStreamer(providerID: 2, name: "Apple TV+", logoURL: nil),
            CargoDiscoverStreamer(providerID: 8, name: "Netflix", logoURL: nil),
            CargoDiscoverStreamer(providerID: 337, name: "Disney+", logoURL: nil)
        ]
        let mine = [
            CargoMyService(providerID: 8, name: "Netflix"),
            CargoMyService(providerID: 9999, name: "Gone"),
            CargoMyService(providerID: 2, name: "Apple TV+")
        ]
        let split = CargoServicesConfig.split(streamers, mine: mine)
        XCTAssertEqual(split.mine.map(\.providerID), [8, 2])
        XCTAssertEqual(split.others.map(\.providerID), [337])
        XCTAssertEqual(CargoServicesConfig.split(streamers, mine: []).others.count, 3)
    }
}
