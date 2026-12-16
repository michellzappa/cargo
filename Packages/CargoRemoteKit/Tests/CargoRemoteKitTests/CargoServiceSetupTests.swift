import XCTest
@testable import CargoRemoteKit

final class CargoServiceSetupTests: XCTestCase {
    private let chill = CargoServiceSetup.chill

    func testChillHasThreeStepsInOrder() {
        XCTAssertEqual(chill.steps.map(\.kind), [.get, .enter, .test])
        XCTAssertEqual(Set(chill.steps.map(\.id)).count, chill.steps.count)
        XCTAssertEqual(chill.steps[1].fields.map(\.id), ["token"])
        XCTAssertTrue(chill.steps[1].fields.allSatisfy(\.isSecret))
    }

    func testAStepIsDoneCurrentOrLocked() {
        XCTAssertEqual((0..<3).map { chill.state(ofStep: $0, completed: 0) }, [.current, .locked, .locked])
        XCTAssertEqual((0..<3).map { chill.state(ofStep: $0, completed: 2) }, [.done, .done, .current])
        XCTAssertEqual((0..<3).map { chill.state(ofStep: $0, completed: 3) }, [.done, .done, .done])
    }

    func testCompletedNeverCountsPastTheEndOrBelowZero() {
        XCTAssertEqual((0..<3).map { chill.state(ofStep: $0, completed: 99) }, [.done, .done, .done])
        XCTAssertEqual((0..<3).map { chill.state(ofStep: $0, completed: -4) }, [.current, .locked, .locked])
    }

    func testTheHeaderWord() {
        XCTAssertEqual(chill.status(completed: 0, testFailed: false), .notSetUp)
        XCTAssertEqual(chill.status(completed: 1, testFailed: false), .needsAttention)
        XCTAssertEqual(chill.status(completed: 2, testFailed: false), .needsAttention)
        XCTAssertEqual(chill.status(completed: 2, testFailed: true), .cantReach)
        XCTAssertEqual(chill.status(completed: 3, testFailed: false), .connected)
        // A passed test wins over an old failure.
        XCTAssertEqual(chill.status(completed: 3, testFailed: true), .connected)
    }

    func testTheWordsAndTones() {
        XCTAssertEqual(CargoStatusLabel.notSetUp.tone, .neutral)
        XCTAssertEqual(CargoStatusLabel.connected.tone, .success)
        XCTAssertEqual(CargoStatusLabel.cantReach.tone, .failure)
        XCTAssertFalse(chill.steps.contains { $0.title.isEmpty || $0.detail.isEmpty || $0.actionTitle.isEmpty })
        XCTAssertFalse((chill.steps.map(\.title) + chill.steps.map(\.detail) + [chill.blurb]).contains { $0.contains("\u{2014}") })
    }
}
