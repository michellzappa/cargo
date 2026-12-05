import XCTest
@testable import CargoRemoteKit

final class CargoPlayTargetTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()

    private func resolve(
        default defaultID: UUID? = nil, session: CargoPlayTarget? = nil, last: CargoPlayTarget = .thisDevice,
        front: [UUID] = [], known: [UUID] = []
    ) -> CargoPlayTarget {
        CargoPlayTargetRule.resolve(
            defaultScreenID: defaultID, sessionTarget: session, lastTarget: last,
            frontScreenIDs: front, knownScreenIDs: known
        )
    }

    func testNothingOnlineIsThisDevice() {
        XCTAssertEqual(resolve(), .thisDevice)
    }

    func testFrontScreenIsTheTarget() {
        XCTAssertEqual(resolve(front: [a], known: [a]), .screen(a))
    }

    func testFrontScreenBeatsAnEarlierLocalChoice() {
        XCTAssertEqual(resolve(last: .thisDevice, front: [a], known: [a]), .screen(a))
    }

    func testLastUsedAmongSeveralFrontScreens() {
        XCTAssertEqual(resolve(last: .screen(b), front: [a, b], known: [a, b]), .screen(b))
    }

    func testFirstFrontScreenWhenLastUsedIsNotInFront() {
        XCTAssertEqual(resolve(last: .screen(b), front: [a], known: [a, b]), .screen(a))
    }

    func testDefaultScreenWinsOverFrontScreen() {
        XCTAssertEqual(resolve(default: b, front: [a], known: [a, b]), .screen(b))
    }

    func testSessionChoiceOverridesDefault() {
        XCTAssertEqual(resolve(default: b, session: .thisDevice, front: [a]), .thisDevice)
    }

    func testLastScreenStaysWhileListedButNotInFront() {
        XCTAssertEqual(resolve(last: .screen(a), known: [a]), .screen(a))
    }

    func testTargetReturnsToThisDeviceWhenScreenGoesOffline() {
        XCTAssertEqual(resolve(last: .screen(a), front: [], known: []), .thisDevice)
    }

    func testIsFront() {
        XCTAssertTrue(CargoPlayTargetRule.isFront(.screen(a), frontScreenIDs: [a]))
        XCTAssertFalse(CargoPlayTargetRule.isFront(.screen(a), frontScreenIDs: [b]))
        XCTAssertFalse(CargoPlayTargetRule.isFront(.thisDevice, frontScreenIDs: [a]))
    }
}
