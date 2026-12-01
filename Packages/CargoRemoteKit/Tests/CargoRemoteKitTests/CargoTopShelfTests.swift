import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoTopShelfTests: XCTestCase {
    func testDeepLinksRoundTrip() {
        let links: [CargoDeepLink] = [
            .title(id: "movie:a b&c"),
            .play(id: "show:x", season: 2, episode: 5),
            .play(id: "movie:y", season: nil, episode: nil)
        ]
        for link in links { XCTAssertEqual(CargoDeepLink(parsing: link.url), link) }
        XCTAssertNil(CargoDeepLink(parsing: URL(string: "cargo://pair?url=a&token=b")!))
        XCTAssertNil(CargoDeepLink(parsing: URL(string: "cargo://play?id=x&season=1")!))
        XCTAssertNil(CargoDeepLink(parsing: URL(string: "cargo://title")!))
    }

    func testPairingLinkIsNotADeepLink() {
        let pairing = CargoPairingLink(serverURL: "http://mac:8080", token: "t").urlString
        XCTAssertNil(CargoDeepLink(parsing: URL(string: pairing)!))
    }
}
