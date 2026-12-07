import XCTest
@testable import CargoRemoteKit

final class CargoUpdateRelaunchTests: XCTestCase {
    private let held = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { held.addingTimeInterval(seconds) }

    func testIdleFromTheStartRelaunchesAtOnce() {
        XCTAssertEqual(CargoUpdateRelaunch.decide(playing: false, heldSince: held, lastActiveAt: nil, now: at(0)), .relaunch)
    }

    func testPlayingPostpones() {
        let decision = CargoUpdateRelaunch.decide(playing: true, heldSince: held, lastActiveAt: at(10), now: at(10))
        XCTAssertEqual(decision, .postpone(checkAt: at(40)))
    }

    func testQuietPeriodAfterTheLastStream() {
        let early = CargoUpdateRelaunch.decide(playing: false, heldSince: held, lastActiveAt: at(100), now: at(115))
        XCTAssertEqual(early, .postpone(checkAt: at(130)))
        let later = CargoUpdateRelaunch.decide(playing: false, heldSince: held, lastActiveAt: at(100), now: at(130))
        XCTAssertEqual(later, .relaunch)
    }

    func testCapRelaunchesAtTheNextIdleMomentWithoutQuietPeriod() {
        let cap = CargoUpdateRelaunch.maximumWait
        let idle = CargoUpdateRelaunch.decide(playing: false, heldSince: held, lastActiveAt: at(cap - 1), now: at(cap))
        XCTAssertEqual(idle, .relaunch)
    }

    func testCapDoesNotInterruptAPlayingStream() {
        let cap = CargoUpdateRelaunch.maximumWait
        let busy = CargoUpdateRelaunch.decide(playing: true, heldSince: held, lastActiveAt: at(cap), now: at(cap + 5))
        XCTAssertEqual(busy, .postpone(checkAt: at(cap + 35)))
    }

    func testCheckNeverLiesBeyondTheCap() {
        let cap = CargoUpdateRelaunch.maximumWait
        let decision = CargoUpdateRelaunch.decide(playing: true, heldSince: held, lastActiveAt: at(cap - 10), now: at(cap - 10))
        XCTAssertEqual(decision, .postpone(checkAt: at(cap)))
    }

    func testLogLine() {
        let line = CargoUpdateRelaunch.logLine(version: "1.4", playing: true, checkAt: at(30), now: at(0))
        XCTAssertEqual(line, "Holding the relaunch for update 1.4: a screen plays, next check in 30 s")
    }
}
