import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
final class SourcesTests: XCTestCase {
    private struct FakeDownloader: CargoDownloader {
        let id: String
        let accepts: Set<CargoAcquisitionKind>
        var displayName: String { id }
        func start(_ ref: CargoAcquisitionRef, title: String?) async throws -> CargoDownloadJob? { nil }
    }

    private func registry(_ downloaders: [FakeDownloader]) -> CargoSources {
        CargoSources(searchers: [], downloaders: downloaders)
    }

    func testReferenceGoesToTheDownloaderThatAcceptsIt() throws {
        let sources = registry([
            FakeDownloader(id: "putio", accepts: [.release, .chillEpisode]),
            FakeDownloader(id: "youtube", accepts: [.youtubeVideo])
        ])
        XCTAssertEqual(try sources.downloader(for: .release(url: "magnet:?xt=a")).id, "putio")
        XCTAssertEqual(try sources.downloader(for: .chillEpisode(imdbID: "tt1", season: 1, episode: 2)).id, "putio")
        XCTAssertEqual(try sources.downloader(for: .youtubeVideo(id: "abc")).id, "youtube")
    }

    func testNoDownloaderFailsWithAClearMessage() throws {
        let sources = registry([FakeDownloader(id: "putio", accepts: [.release, .chillEpisode])])
        XCTAssertThrowsError(try sources.downloader(for: .youtubeVideo(id: "abc"))) { error in
            XCTAssertEqual(error as? CargoSourceError, .noDownloader(.youtubeVideo))
            XCTAssertEqual(error.localizedDescription, "No download source takes this item (youtubeVideo).")
        }
    }

    func testStartWithNoDownloaderThrows() async {
        let sources = registry([])
        do {
            _ = try await sources.start(.release(url: "magnet:?xt=a"), title: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? CargoSourceError, .noDownloader(.release))
        }
    }

    func testUnknownSearcherThrows() {
        XCTAssertThrowsError(try registry([]).searcher(id: "youtube")) { error in
            XCTAssertEqual(error as? CargoSourceError, .noSearcher("youtube"))
        }
    }
}
