import XCTest
@testable import CargoRemoteKit

final class CargoNowPlayingWidgetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func player(
        _ name: String, _ status: CargoRemotePlayerStatus, title: String? = "Heat", season: Int? = nil,
        episode: Int? = nil, position: Double = 0, duration: Double? = nil
    ) -> CargoRemotePlayerState {
        CargoRemotePlayerState(
            screenID: UUID(), screenName: name, platform: "tvOS", status: status, title: title,
            season: season, episode: episode, positionSeconds: position, durationSeconds: duration,
            updatedAt: now
        )
    }

    func testIdleEndedAndFailedScreensDropOut() {
        let snapshot = CargoNowPlayingWidgetSnapshot.make(
            players: [player("A", .idle), player("B", .ended), player("C", .failed), player("D", .paused)], now: now
        )
        XCTAssertEqual(snapshot.rows.map(\.screenName), ["D"])
        XCTAssertEqual(snapshot.updatedAt, now)
    }

    func testPlayingScreensComeFirstThenLoadingThenPausedEachByName() {
        let snapshot = CargoNowPlayingWidgetSnapshot.make(
            players: [
                player("Zed", .paused), player("Bedroom", .playing), player("Attic", .paused),
                player("Den", .loading), player("Living Room", .playing),
            ],
            now: now
        )
        XCTAssertEqual(snapshot.rows.map(\.screenName), ["Bedroom", "Living Room", "Den", "Attic", "Zed"])
    }

    func testEpisodeCodeAndProgress() {
        let snapshot = CargoNowPlayingWidgetSnapshot.make(
            players: [
                player("TV", .playing, title: "  Pilot ", season: 2, episode: 4, position: 1234, duration: 3600),
                player("Phone", .playing, title: "Heat", position: 10, duration: nil),
                player("Odd", .playing, title: " ", position: 99_999, duration: 100),
            ],
            now: now
        )
        let byName = Dictionary(uniqueKeysWithValues: snapshot.rows.map { ($0.screenName, $0) })
        XCTAssertEqual(byName["TV"]?.episode, "S2 E4")
        XCTAssertEqual(byName["TV"]?.title, "Pilot")
        XCTAssertEqual(byName["TV"]?.progress, 0.34)
        XCTAssertNil(byName["Phone"]?.episode)
        XCTAssertNil(byName["Phone"]?.progress)
        XCTAssertNil(byName["Odd"]?.title)
        XCTAssertEqual(byName["Odd"]?.progress, 1)
    }

    func testNothingPlayingGivesNoRows() {
        XCTAssertTrue(CargoNowPlayingWidgetSnapshot.make(players: [], now: now).rows.isEmpty)
    }

    func testJSONRoundTripAndUnreadableFileReadsAsEmpty() throws {
        let snapshot = CargoNowPlayingWidgetSnapshot.make(
            players: [player("TV", .playing, season: 1, episode: 2, position: 5, duration: 50)], now: now
        )
        let data = try snapshot.encoded()
        XCTAssertEqual(CargoNowPlayingWidgetSnapshot.decoded(from: data), snapshot)
        XCTAssertEqual(CargoNowPlayingWidgetSnapshot.decoded(from: Data("not json".utf8)), .empty)
        XCTAssertEqual(CargoNowPlayingWidgetSnapshot.decoded(from: Data()), .empty)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/"), "The file holds no path or URL")
    }

    func testStaleSnapshotShowsNoRows() {
        let snapshot = CargoNowPlayingWidgetSnapshot.make(players: [player("TV", .playing)], now: now)
        XCTAssertEqual(snapshot.visibleRows(at: now.addingTimeInterval(60)).count, 1)
        XCTAssertTrue(
            snapshot.visibleRows(at: now.addingTimeInterval(CargoNowPlayingWidgetSnapshot.staleAfterSeconds + 1)).isEmpty
        )
    }

    func testWriteRules() {
        let playing = CargoNowPlayingWidgetSnapshot.make(players: [player("TV", .playing, position: 10, duration: 100)], now: now)
        let moved = CargoNowPlayingWidgetSnapshot.make(players: [player("TV", .playing, position: 50, duration: 100)], now: now)
        let empty = CargoNowPlayingWidgetSnapshot.make(players: [], now: now)
        let write = CargoNowPlayingWidgetSnapshot.shouldWrite

        // The first publish always writes, also an empty one.
        XCTAssertTrue(write(nil, empty, nil, now))
        // A change inside the minimum gap waits. After it, it writes.
        XCTAssertFalse(write(playing, moved, now, now.addingTimeInterval(2)))
        XCTAssertTrue(write(playing, moved, now, now.addingTimeInterval(CargoNowPlayingWidgetSnapshot.minimumWriteSeconds)))
        // The same rows do not write, but a heartbeat keeps a playing snapshot fresh.
        XCTAssertFalse(write(playing, playing, now, now.addingTimeInterval(60)))
        XCTAssertTrue(write(playing, playing, now, now.addingTimeInterval(CargoNowPlayingWidgetSnapshot.heartbeatSeconds)))
        // An empty snapshot that stays empty never writes again.
        XCTAssertFalse(write(empty, empty, now, now.addingTimeInterval(86_400)))
        // The time of the write alone is no change.
        let later = CargoNowPlayingWidgetSnapshot(updatedAt: now.addingTimeInterval(500), rows: playing.rows)
        XCTAssertTrue(playing.hasSameRows(as: later))
    }

    func testEmptyLineIsShortAndHasNoEmDash() {
        let state = CargoEmptyState.make(.nowPlaying)
        XCTAssertEqual(state.title, "Nothing playing")
        XCTAssertFalse(state.title.contains("\u{2014}"))
    }
}
