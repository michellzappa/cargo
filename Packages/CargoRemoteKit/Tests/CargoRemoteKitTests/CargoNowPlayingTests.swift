import XCTest
@testable import CargoRemoteKit

final class CargoNowPlayingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(
        status: CargoRemotePlayerStatus = .playing,
        item: String? = "show:fixture",
        position: Double = 600,
        duration: Double? = 3_000,
        updatedAt: Date? = nil
    ) -> CargoRemotePlayerState {
        CargoRemotePlayerState(
            screenID: UUID(), screenName: "Living Room", platform: "tvOS", status: status,
            libraryItemID: item, title: "Fixture", season: 1, episode: 2,
            positionSeconds: position, durationSeconds: duration, updatedAt: updatedAt ?? now
        )
    }

    func testSleepSettingParsesArguments() {
        XCTAssertEqual(CargoSleepTimerSetting(argument: "30"), .minutes(30))
        XCTAssertEqual(CargoSleepTimerSetting(argument: "end"), .endOfItem)
        XCTAssertEqual(CargoSleepTimerSetting(argument: "OFF"), .off)
        XCTAssertNil(CargoSleepTimerSetting(argument: "0"))
        XCTAssertNil(CargoSleepTimerSetting(argument: "601"))
        XCTAssertNil(CargoSleepTimerSetting(argument: "soon"))
    }

    func testTimedTimerIsDueAfterItsMinutes() throws {
        let timer = try XCTUnwrap(CargoSleepTimer(.minutes(15), now: now))
        XCTAssertFalse(timer.isDue(at: now.addingTimeInterval(899)))
        XCTAssertTrue(timer.isDue(at: now.addingTimeInterval(900)))
        XCTAssertEqual(timer.label(at: now.addingTimeInterval(60)), "14 min left")
        XCTAssertEqual(timer.label(at: now.addingTimeInterval(899.5)), "1 min left")
    }

    func testEndOfItemTimerIsNeverDueByClock() throws {
        let timer = try XCTUnwrap(CargoSleepTimer(.endOfItem, now: now))
        XCTAssertFalse(timer.isDue(at: now.addingTimeInterval(86_400)))
        XCTAssertEqual(timer.label(at: now), "End of episode")
        XCTAssertNil(CargoSleepTimer(.off, now: now))
    }

    func testPlayerStateReportsItsTimer() {
        let timed = CargoRemotePlayerState(
            screenID: UUID(), screenName: "A", platform: "tvOS", status: .playing,
            sleepTimerEndsAt: now, updatedAt: now
        )
        XCTAssertEqual(timed.sleepTimer, CargoSleepTimer(endsAt: now, atEndOfItem: false))
        XCTAssertNil(state().sleepTimer)
    }

    func testOldPlayerStateWithoutTimerFieldsDecodes() throws {
        let json = """
        {"screenID":"\(UUID().uuidString)","screenName":"A","platform":"tvOS","status":"idle","updatedAt":"2026-12-03T10:00:00Z"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(CargoRemotePlayerState.self, from: Data(json.utf8))
        XCTAssertNil(decoded.sleepTimerEndsAt)
        XCTAssertFalse(decoded.sleepAtEndOfItem)
    }

    func testHandoffKeepsPositionAndEpisode() throws {
        let action = try XCTUnwrap(CargoHandoff.playAction(for: state(position: 612.7)))
        XCTAssertEqual(action, .play(libraryItemID: "show:fixture", season: 1, episode: 2, startAt: 612))
    }

    func testHandoffNearTheEndRestartsAtZero() throws {
        let action = try XCTUnwrap(CargoHandoff.playAction(for: state(position: 2_990)))
        XCTAssertEqual(action, .play(libraryItemID: "show:fixture", season: 1, episode: 2, startAt: 0))
    }

    func testHandoffNeedsAnItemAndAnActiveStatus() {
        XCTAssertNil(CargoHandoff.playAction(for: state(item: nil)))
        XCTAssertNil(CargoHandoff.playAction(for: state(status: .idle)))
        XCTAssertNil(CargoHandoff.playAction(for: state(status: .ended)))
        XCTAssertNotNil(CargoHandoff.playAction(for: state(status: .paused)))
    }

    func testEstimatedPositionAdvancesOnlyWhilePlaying() {
        let later = now.addingTimeInterval(10)
        XCTAssertEqual(CargoHandoff.estimatedPosition(of: state(), at: later), 610)
        XCTAssertEqual(CargoHandoff.estimatedPosition(of: state(status: .paused), at: later), 600)
        XCTAssertEqual(CargoHandoff.estimatedPosition(of: state(position: 2_995), at: later.addingTimeInterval(100)), 3_000)
    }

    func testTargetsExcludeTheSource() {
        let source = state()
        let other = state()
        XCTAssertEqual(CargoHandoff.targets(from: source, among: [source, other]).map(\.screenID), [other.screenID])
    }

    func testPageDestinationResolvesTitleAndYouTubeVideoPages() {
        let library = [
            CargoRemoteLibraryItem(
                id: "movie:Heat", kind: .movie, title: "Heat", year: 1995,
                relativePath: "Movies/Heat (1995).mkv", sizeBytes: 1, addedAt: now,
                seasonCount: 0, episodeCount: 0, episodes: [:]
            ),
            CargoRemoteLibraryItem(
                id: "show:Severance", kind: .show, title: "Severance", year: 2022,
                relativePath: "TV Shows/Severance (2022)", sizeBytes: 1, addedAt: now,
                seasonCount: 1, episodeCount: 1, episodes: [1: [1]]
            ),
            CargoRemoteLibraryItem(
                id: "video:yt", kind: .video, title: "Clip", year: nil,
                relativePath: "YouTube/Clip.mp4", sizeBytes: 1, addedAt: now,
                seasonCount: 0, episodeCount: 0, episodes: [:], videoID: "dQw4w9WgXcQ"
            ),
            CargoRemoteLibraryItem(
                id: "video:local", kind: .video, title: "Practice", year: nil,
                relativePath: "Practice/Drill.mp4", sizeBytes: 1, addedAt: now,
                seasonCount: 0, episodeCount: 0, episodes: [:]
            )
        ]

        XCTAssertEqual(state(item: "movie:Heat").pageDestination(in: library), .title(libraryItemID: "movie:Heat"))
        XCTAssertEqual(state(item: "show:Severance").pageDestination(in: library), .title(libraryItemID: "show:Severance"))
        XCTAssertEqual(state(item: "video:yt").pageDestination(in: library), .youtubeVideo(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(state(item: "youtube:dQw4w9WgXcQ").pageDestination(in: library), .youtubeVideo(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(state(status: .paused, item: "movie:Heat").pageDestination(in: library), .title(libraryItemID: "movie:Heat"))
        XCTAssertEqual(state(status: .loading, item: "movie:Heat").pageDestination(in: library), .title(libraryItemID: "movie:Heat"))
        XCTAssertNil(state(item: "video:local").pageDestination(in: library))
        XCTAssertNil(state(item: "movie:Missing").pageDestination(in: library))
        XCTAssertNil(state(item: nil).pageDestination(in: library))
        XCTAssertNil(state(status: .idle, item: "movie:Heat").pageDestination(in: library))
        XCTAssertNil(state(status: .ended, item: "movie:Heat").pageDestination(in: library))
    }

    func testPageDestinationNamesItsMenuItem() {
        XCTAssertEqual(CargoNowPlayingDestination.title(libraryItemID: "movie:Heat").openTitle, "Open Title Page")
        XCTAssertEqual(CargoNowPlayingDestination.youtubeVideo(videoID: "dQw4w9WgXcQ").openTitle, "Open Video Page")
    }
}
