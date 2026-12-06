import XCTest
@testable import CargoRemoteKit

final class CargoTrailerPlayTests: XCTestCase {
    func testTrailerLinkBecomesAYouTubePlayID() {
        let url = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(CargoTrailerPlay.playID(forTrailer: url), "youtube:dQw4w9WgXcQ")
        XCTAssertEqual(CargoTrailerPlay.playID(forTrailer: URL(string: "https://youtu.be/dQw4w9WgXcQ")), "youtube:dQw4w9WgXcQ")
    }

    func testOtherLinksGiveNoPlayID() {
        XCTAssertNil(CargoTrailerPlay.playID(forTrailer: nil))
        XCTAssertNil(CargoTrailerPlay.playID(forTrailer: URL(string: "https://vimeo.com/12345")))
        XCTAssertNil(CargoTrailerPlay.playID(forTrailer: URL(string: "https://www.youtube.com/watch?v=short")))
    }

    func testScreenOffersTheTrailerOnlyWhenYouTubeIsReady() {
        let url = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertNil(CargoTrailerPlay.playID(forTrailer: url, youTubeReady: false))
        XCTAssertEqual(CargoTrailerPlay.playID(forTrailer: url, youTubeReady: true), "youtube:dQw4w9WgXcQ")
    }

    func testArtworkUsesTheWatchTrailerName() {
        XCTAssertEqual(CargoTrailerPlay.item.action, .watchTrailer)
        XCTAssertEqual(CargoTrailerPlay.item.title, "Watch Trailer")
    }
}
