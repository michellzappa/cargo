import XCTest
@testable import CargoRemoteKit

final class CargoContinueWatchingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func snapshot(
        _ item: CargoRemoteLibraryItem, position: Double, duration: Double = 6_000, played: Double = 0,
        season: Int? = nil, episode: Int? = nil
    ) -> CargoRemoteSnapshot {
        CargoRemoteSnapshot(
            generatedAt: now, lastUpdated: now,
            putIO: CargoRemoteConnection(connected: true, status: "OK"),
            chill: CargoRemoteConnection(connected: true, status: "OK"),
            appleTV: nil, disk: nil, remoteFolderID: 0, remoteFolderName: "Root", canGoBackRemoteFolder: false,
            transfers: [], files: [], mediaFiles: [], syncJobs: [], library: [item],
            watchlist: [], history: [],
            chillSearch: CargoRemoteSearchState(query: "", status: "", results: []),
            watchlistStatus: "", watchlistURL: nil,
            playbackProgress: [CargoRemotePlaybackProgress(
                libraryItemID: item.id, season: season, episode: episode, positionSeconds: position,
                durationSeconds: duration, updatedAt: now.addingTimeInterval(-played * day)
            )]
        )
    }

    private var movie: CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "movie:Alien", kind: .movie, title: "Alien", year: 1979, relativePath: "Movies/Alien (1979).mkv",
            sizeBytes: 1, addedAt: now.addingTimeInterval(-90 * day), seasonCount: 0, episodeCount: 0, episodes: [:]
        )
    }

    private func show(added: Double) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "show:The Bear", kind: .show, title: "The Bear", year: 2022, relativePath: "TV Shows/The Bear",
            sizeBytes: 1, addedAt: now.addingTimeInterval(-added * day), seasonCount: 1, episodeCount: 2,
            episodes: [3: [1, 2]]
        )
    }

    func testAShortStartStaysOffTheList() {
        XCTAssertTrue(snapshot(movie, position: 29).continueWatching(now: now).isEmpty)
        XCTAssertEqual(snapshot(movie, position: 30).continueWatching(now: now).count, 1)
    }

    func testTwoMinutesFromTheEndIsFinished() {
        XCTAssertEqual(snapshot(movie, position: 5_879).continueWatching(now: now).count, 1)
        XCTAssertTrue(snapshot(movie, position: 5_880).continueWatching(now: now).isEmpty)
        XCTAssertTrue(snapshot(movie, position: 5_880).activeProgress(itemID: movie.id).isEmpty)
    }

    func testAShortVideoEndsAtItsLastTenth() {
        XCTAssertFalse(CargoContinueWatching.isAtEnd(position: 60, duration: 180))
        XCTAssertTrue(CargoContinueWatching.isAtEnd(position: 162, duration: 180))
        XCTAssertFalse(CargoContinueWatching.isAtEnd(position: 90, duration: nil))
    }

    func testAnIdleTitleLeavesTheListAndKeepsItsPosition() {
        XCTAssertEqual(snapshot(movie, position: 600, played: 7).continueWatching(now: now).count, 1)
        let idle = snapshot(movie, position: 600, played: 8)
        XCTAssertTrue(idle.continueWatching(now: now).isEmpty)
        XCTAssertEqual(idle.nextUp(for: movie).progress?.positionSeconds, 600)
    }

    func testANewEpisodeBringsAnIdleShowBack() {
        let old = snapshot(show(added: 90), position: 600, played: 20, season: 3, episode: 1)
        XCTAssertTrue(old.continueWatching(now: now).isEmpty)
        let fresh = snapshot(show(added: 1), position: 600, played: 20, season: 3, episode: 1)
        XCTAssertEqual(fresh.continueWatching(now: now).map(\.episode), [1])
    }

    func testTheVideoShelfRowUsesTheSameRules() {
        func video(progress: Double, played: Double) -> CargoVideoShelfVideo {
            CargoVideoShelfVideo(
                id: "v", title: "v", channel: nil, uploadDate: nil, addedAt: now, durationSeconds: 600,
                isWatched: false, progress: progress, lastPlayedAt: now.addingTimeInterval(-played * day)
            )
        }
        XCTAssertTrue(video(progress: 0.4, played: 1).isContinuing(now: now))
        XCTAssertFalse(video(progress: 0.04, played: 1).isContinuing(now: now))
        XCTAssertFalse(video(progress: 0.95, played: 1).isContinuing(now: now))
        XCTAssertFalse(video(progress: 0.4, played: 8).isContinuing(now: now))
    }
}
