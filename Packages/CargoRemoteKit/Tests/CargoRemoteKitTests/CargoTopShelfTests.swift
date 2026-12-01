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

    private func item(_ id: String, season: Int? = nil, episode: Int? = nil, poster: String? = nil) -> CargoTopShelfItem {
        CargoTopShelfItem(libraryItemID: id, title: id, season: season, episode: episode, posterURL: URL(string: poster ?? "https://image.tmdb.org/t/p/w500/\(id).jpg")!)
    }

    func testCacheOrderAndDeduplication() {
        let result = CargoTopShelfCache.ordered(
            nowPlaying: [item("b", season: 1, episode: 2)],
            continueWatching: [item("a"), item("b", season: 1, episode: 3), item("c")],
            recentlyAdded: [item("c"), item("d"), item("e", poster: "http://example.com/e.jpg")]
        )
        XCTAssertEqual(result.map(\.libraryItemID), ["b", "a", "c", "d"])
        XCTAssertEqual(result.first?.episode, 2)
    }

    func testCacheLimit() {
        let many = (0..<30).map { item("t\($0)") }
        XCTAssertEqual(CargoTopShelfCache.ordered(nowPlaying: [], continueWatching: many, recentlyAdded: []).count, 20)
    }

    func testCacheStoreRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("topshelf-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CargoTopShelfCacheStore(fileURL: url)
        let cache = CargoTopShelfCache(items: [item("a", season: 1, episode: 2)])
        XCTAssertTrue(store.write(cache))
        XCTAssertFalse(store.write(cache))
        XCTAssertEqual(store.read()?.items, cache.items)
        XCTAssertEqual(store.read()?.items.first?.play, .play(id: "a", season: 1, episode: 2))
        store.clear()
        XCTAssertNil(store.read())
    }
}
