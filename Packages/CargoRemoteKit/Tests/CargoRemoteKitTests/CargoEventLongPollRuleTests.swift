import XCTest
@testable import CargoRemoteKit

final class CargoEventLongPollRuleTests: XCTestCase {
    func testAHeldAnswerWithNoChangeCallsAgainAtOnce() {
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 25, changed: false, fallback: 5), 0)
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 1, changed: false, fallback: 5), 0)
    }

    func testAQuickAnswerWithNoChangeWaitsTheOldInterval() {
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 0.05, changed: false, fallback: 5), 5)
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 0.99, changed: false, fallback: 30), 30)
    }

    func testAChangeCallsAgainAfterTheMinimumSpacing() {
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 0.1, changed: true, fallback: 5), 0.4, accuracy: 0.0001)
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 12, changed: true, fallback: 5), 0)
    }

    func testAFailureWaitsTheOldInterval() {
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 0.01, changed: nil, fallback: 5), 5)
        XCTAssertEqual(CargoEventLongPoll.pause(afterAnswerIn: 35, changed: nil, fallback: 5), 5)
    }

    func testTheWaitMatchesTheResidentLimit() {
        XCTAssertEqual(CargoEventLongPoll.waitSeconds, 25)
    }
}
