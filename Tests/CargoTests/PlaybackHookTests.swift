import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The playback hooks of cargo.ext.v1 (#428): one `started` per session, debounced `paused` and
/// `stopped`, nothing for a seek or a resume.
final class PlaybackHookTests: XCTestCase {
    private let screen = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let movie = CargoPlaybackHookSubject(libraryItemID: "movie:A (2020)", season: nil, episode: nil)
    private let episode = CargoPlaybackHookSubject(libraryItemID: "show:B (2020)", season: 1, episode: 2)

    private func event(_ kind: CargoPlaybackHookKind, _ subject: CargoPlaybackHookSubject) -> CargoPlaybackHookEvent {
        CargoPlaybackHookEvent(kind: kind, subject: subject)
    }

    func testOpeningASessionSendsStartedOnce() {
        var tracker = CargoPlaybackHookTracker()
        XCTAssertEqual(tracker.sessionOpened(screen: screen, subject: movie, now: t0), [event(.started, movie)])
        tracker.observe(screen: screen, status: .playing, libraryItemID: movie.libraryItemID, now: t0 + 1)
        XCTAssertEqual(tracker.due(now: t0 + 60), [])
    }

    func testPauseWaitsForTheDebounceAndSeekSendsNothing() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: movie, now: t0)
        tracker.observe(screen: screen, status: .paused, libraryItemID: movie.libraryItemID, now: t0 + 10)
        XCTAssertEqual(tracker.due(now: t0 + 11), [])
        tracker.observe(screen: screen, status: .playing, libraryItemID: movie.libraryItemID, now: t0 + 12)
        XCTAssertEqual(tracker.due(now: t0 + 30), [])

        tracker.observe(screen: screen, status: .paused, libraryItemID: movie.libraryItemID, now: t0 + 40)
        tracker.observe(screen: screen, status: .paused, libraryItemID: movie.libraryItemID, now: t0 + 42)
        let paused = tracker.due(now: t0 + 40 + CargoPlaybackHookTracker.debounceSeconds)
        XCTAssertEqual(paused, [event(.paused, movie)])
        XCTAssertEqual(tracker.due(now: t0 + 60), [], "a pause sends once")
    }

    func testResumeSendsNothingAndAnotherPauseSendsAgain() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: movie, now: t0)
        tracker.observe(screen: screen, status: .paused, libraryItemID: movie.libraryItemID, now: t0)
        XCTAssertEqual(tracker.due(now: t0 + 5), [event(.paused, movie)])
        tracker.observe(screen: screen, status: .playing, libraryItemID: movie.libraryItemID, now: t0 + 6)
        XCTAssertEqual(tracker.due(now: t0 + 7), [])
        tracker.observe(screen: screen, status: .paused, libraryItemID: movie.libraryItemID, now: t0 + 20)
        XCTAssertEqual(tracker.due(now: t0 + 25), [event(.paused, movie)])
    }

    func testStopWaitsForTheDebounceAndEndsTheSession() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: movie, now: t0)
        tracker.observe(screen: screen, status: .idle, libraryItemID: nil, now: t0 + 10)
        tracker.observe(screen: screen, status: .playing, libraryItemID: movie.libraryItemID, now: t0 + 11)
        XCTAssertEqual(tracker.due(now: t0 + 30), [], "a player that plays again did not stop")
        tracker.observe(screen: screen, status: .ended, libraryItemID: movie.libraryItemID, now: t0 + 40)
        XCTAssertEqual(tracker.due(now: t0 + 45), [event(.stopped, movie)])
        XCTAssertFalse(tracker.hasOpenSessions)
        XCTAssertEqual(tracker.due(now: t0 + 90), [])
    }

    func testAStateAboutAnotherItemIsIgnored() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: episode, now: t0)
        tracker.observe(screen: screen, status: .ended, libraryItemID: movie.libraryItemID, now: t0 + 1)
        XCTAssertEqual(tracker.due(now: t0 + 10), [])
        XCTAssertTrue(tracker.hasOpenSessions)
    }

    func testANewSessionOnTheSameScreenStopsTheOldOneFirst() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: episode, now: t0)
        let next = CargoPlaybackHookSubject(libraryItemID: episode.libraryItemID, season: 1, episode: 3)
        XCTAssertEqual(
            tracker.sessionOpened(screen: screen, subject: next, now: t0 + 600),
            [event(.stopped, episode), event(.started, next)]
        )
    }

    func testWithdrawAndLostConnectionStop() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: movie, now: t0)
        XCTAssertEqual(tracker.screenGone(screen), [event(.stopped, movie)])
        XCTAssertEqual(tracker.screenGone(screen), [])

        _ = tracker.sessionOpened(screen: screen, subject: movie, now: t0)
        XCTAssertEqual(tracker.reconcile(connected: []), [], "a screen that never posted state is not judged by presence")
        tracker.observe(screen: screen, status: .playing, libraryItemID: movie.libraryItemID, now: t0 + 1)
        XCTAssertEqual(tracker.reconcile(connected: [screen]), [])
        XCTAssertEqual(tracker.reconcile(connected: []), [event(.stopped, movie)])
    }

    func testASessionWithoutAnyStateEndsAfterTheSilenceLimit() {
        var tracker = CargoPlaybackHookTracker()
        _ = tracker.sessionOpened(screen: screen, subject: movie, now: t0)
        XCTAssertEqual(tracker.due(now: t0 + CargoPlaybackHookTracker.silenceSeconds - 1), [])
        XCTAssertEqual(tracker.due(now: t0 + CargoPlaybackHookTracker.silenceSeconds), [event(.stopped, movie)])
    }
}
