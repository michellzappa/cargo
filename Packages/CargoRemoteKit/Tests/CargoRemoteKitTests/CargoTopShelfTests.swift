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
        XCTAssertEqual(result.map(\.section), [.continueWatching, .continueWatching, .recentlyAdded, .recentlyAdded])
        XCTAssertEqual(result.first?.episode, 2)
    }

    func testCacheLimit() {
        let many = (0..<30).map { item("t\($0)") }
        XCTAssertEqual(CargoTopShelfCache.ordered(nowPlaying: [], continueWatching: [], recentlyAdded: many).count, 20)
        let both = CargoTopShelfCache.ordered(nowPlaying: [], continueWatching: many, recentlyAdded: many)
        XCTAssertEqual(both.filter { $0.section == .continueWatching }.map(\.libraryItemID), ["t0", "t1"])
        XCTAssertEqual(both.first { $0.section == .recentlyAdded }?.libraryItemID, "t2")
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

    func testSectionsFollowTheList() {
        let result = CargoTopShelfCache.ordered(
            nowPlaying: [item("p")], continueWatching: [item("a")], recentlyAdded: [item("a"), item("r")]
        )
        let cache = CargoTopShelfCache(items: result)
        XCTAssertEqual(cache.items(in: .continueWatching).map(\.libraryItemID), ["p", "a"])
        XCTAssertEqual(cache.items(in: .recentlyAdded).map(\.libraryItemID), ["r"])
    }

    func testBackdropMustBeHTTPS() {
        let secure = CargoTopShelfItem(libraryItemID: "a", title: "a", posterURL: URL(string: "https://x/a.jpg")!, backdropURL: URL(string: "https://x/b.jpg")!)
        let plain = CargoTopShelfItem(libraryItemID: "b", title: "b", posterURL: URL(string: "https://x/a.jpg")!, backdropURL: URL(string: "http://x/b.jpg")!)
        let result = CargoTopShelfCache.ordered(nowPlaying: [], continueWatching: [secure, plain], recentlyAdded: [])
        XCTAssertNotNil(result[0].backdropURL)
        XCTAssertNil(result[1].backdropURL)
    }

    func testDisplayTitleHasEpisodeLabel() {
        XCTAssertEqual(item("Show", season: 2, episode: 4).displayTitle, "Show - S2 E4")
        XCTAssertEqual(item("Movie").displayTitle, "Movie")
    }

    func testOldCacheDecodes() throws {
        let json = """
        {"updatedAt":"2026-01-01T00:00:00Z","items":[
        {"libraryItemID":"a","title":"A","season":1,"episode":2,"posterURL":"https://x/a.jpg","progress":0.4},
        {"libraryItemID":"b","title":"B","posterURL":"https://x/b.jpg"}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let cache = try decoder.decode(CargoTopShelfCache.self, from: Data(json.utf8))
        XCTAssertEqual(cache.items.map(\.section), [.continueWatching, .recentlyAdded])
        XCTAssertNil(cache.items[0].backdropURL)
    }

    // MARK: Videos

    private let now = Date()
    private let thumbnail = "https://i.ytimg.com/vi/abc/hqdefault.jpg"

    private func video(thumbnailURL: String) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "video:Clip", kind: .video, title: "Clip", year: nil, relativePath: "YouTube/Clip.mp4",
            sizeBytes: 1, addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:],
            videoID: "abc", thumbnailURL: thumbnailURL
        )
    }

    private func snapshot(
        library: [CargoRemoteLibraryItem], playbackProgress: [CargoRemotePlaybackProgress] = []
    ) -> CargoRemoteSnapshot {
        CargoRemoteSnapshot(
            generatedAt: now, lastUpdated: now,
            putIO: CargoRemoteConnection(connected: true, status: "OK"),
            chill: CargoRemoteConnection(connected: true, status: "OK"),
            appleTV: nil, disk: nil, remoteFolderID: 0, remoteFolderName: "Root", canGoBackRemoteFolder: false,
            transfers: [], files: [], mediaFiles: [], syncJobs: [], library: library,
            watchlist: [], history: [],
            chillSearch: CargoRemoteSearchState(query: "", status: "", results: []),
            watchlistStatus: "", watchlistURL: nil, playbackProgress: playbackProgress
        )
    }

    func testRecentVideoShowsWithItsThumbnail() {
        let cache = CargoTopShelfCache(snapshot: snapshot(library: [video(thumbnailURL: thumbnail)]), now: now)
        let items = cache.items(in: .recentlyAdded)
        XCTAssertEqual(items.map(\.libraryItemID), ["video:Clip"])
        XCTAssertEqual(items.first?.isVideo, true)
        XCTAssertEqual(items.first?.posterURL.absoluteString, thumbnail)
    }

    func testYouTubeVideoWithSavedProgressStaysOutOfHomeContinueWatching() {
        let progress = CargoRemotePlaybackProgress(
            libraryItemID: "video:Clip", season: nil, episode: nil,
            positionSeconds: 90, durationSeconds: 600, updatedAt: now
        )
        let snap = snapshot(library: [video(thumbnailURL: thumbnail)], playbackProgress: [progress])
        XCTAssertTrue(snap.continueWatching.isEmpty)
        let cache = CargoTopShelfCache(snapshot: snap, now: now)
        XCTAssertTrue(cache.items(in: .continueWatching).isEmpty)
        XCTAssertEqual(cache.items(in: .recentlyAdded).map(\.libraryItemID), ["video:Clip"])
    }

    func testLocalVideoWithSavedProgressStaysInContinueWatching() {
        let localVideo = CargoRemoteLibraryItem(
            id: "video:HomeClip", kind: .video, title: "Home Clip", year: nil, relativePath: "Videos/HomeClip.mp4",
            sizeBytes: 1, addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:],
            videoID: nil, thumbnailURL: thumbnail
        )
        let progress = CargoRemotePlaybackProgress(
            libraryItemID: "video:HomeClip", season: nil, episode: nil,
            positionSeconds: 90, durationSeconds: 600, updatedAt: now
        )
        let snap = snapshot(library: [localVideo], playbackProgress: [progress])
        XCTAssertEqual(snap.continueWatching.map(\.libraryItem.id), ["video:HomeClip"])
        let cache = CargoTopShelfCache(snapshot: snap, now: now)
        XCTAssertEqual(cache.items(in: .continueWatching).map(\.libraryItemID), ["video:HomeClip"])
        XCTAssertEqual(cache.items.first?.isVideo, true)
    }

    func testLocalVideoThumbnailStaysOut() {
        let previous = CargoResidentAddress.baseURL
        CargoResidentAddress.baseURL = URL(string: "http://mini.example.ts.net:39817")
        defer { CargoResidentAddress.baseURL = previous }
        let local = video(thumbnailURL: "/v1/library/thumbnails/abc.jpg")
        XCTAssertTrue(CargoTopShelfCache(snapshot: snapshot(library: [local]), now: now).items.isEmpty)
    }

    func testCacheWithoutVideoFlagDecodes() throws {
        let json = """
        {"updatedAt":"2026-01-01T00:00:00Z","items":[
        {"libraryItemID":"a","title":"A","posterURL":"https://x/a.jpg","section":"recentlyAdded"}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let cache = try decoder.decode(CargoTopShelfCache.self, from: Data(json.utf8))
        XCTAssertEqual(cache.items.first?.isVideo, false)
    }
}
