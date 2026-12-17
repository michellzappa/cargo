import XCTest
@testable import CargoRemoteKit

final class CargoPlayPauseOverrideTests: XCTestCase {
    private let tap = Date(timeIntervalSince1970: 1000)

    func testOverrideHoldsWhileTheScreenReportsTheOldState() {
        let paused = CargoPlayPauseOverride(status: .paused, position: 75, date: tap)
        XCTAssertFalse(paused.isDone(reported: .playing, now: tap.addingTimeInterval(2)))
        XCTAssertFalse(paused.isDone(reported: .loading, now: tap.addingTimeInterval(2)))
    }

    func testOverrideEndsWhenTheScreenAnswersOrStops() {
        let paused = CargoPlayPauseOverride(status: .paused, position: 75, date: tap)
        XCTAssertTrue(paused.isDone(reported: .paused, now: tap))
        XCTAssertTrue(paused.isDone(reported: .ended, now: tap))
        XCTAssertTrue(paused.isDone(reported: .idle, now: tap))
        XCTAssertTrue(paused.isDone(reported: .playing, now: tap.addingTimeInterval(CargoPlayPauseOverride.lifetime)))
    }

    func testSpoilerRevealShowsOneOrAll() {
        let spoiler = CargoTriviaItem(id: "tr1", text: "A", isSpoiler: true)
        let other = CargoTriviaItem(id: "tr2", text: "B", isSpoiler: true)
        var reveal = CargoSpoilerReveal()
        XCTAssertTrue(reveal.isHidden(spoiler))
        reveal.show(spoiler)
        XCTAssertFalse(reveal.isHidden(spoiler))
        XCTAssertTrue(reveal.isHidden(other))
        reveal.toggleAll()
        XCTAssertFalse(reveal.isHidden(other))
        XCTAssertEqual(reveal.toggleTitle, "Hide Spoilers")
        reveal.toggleAll()
        XCTAssertTrue(reveal.isHidden(spoiler))
    }
}
