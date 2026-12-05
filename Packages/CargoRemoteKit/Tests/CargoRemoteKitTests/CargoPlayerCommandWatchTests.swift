import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoPlayerCommandWatchTests: XCTestCase {
    private let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func command(to screen: UUID = UUID()) -> CargoRemotePlayerCommand {
        CargoRemotePlayerCommand(targetScreenID: screen, issuedByName: "mz's iPhone", issuedAt: issuedAt, action: .pause)
    }

    func testFirstCheckIsTwoSecondsAfterExpiry() {
        var watch = CargoPlayerCommandWatch()
        XCTAssertNil(watch.nextCheck())
        watch.watch(command())
        XCTAssertEqual(watch.nextCheck(), issuedAt.addingTimeInterval(62))
    }

    func testExpiredCommandIsReportedOnce() {
        var watch = CargoPlayerCommandWatch()
        let sent = command()
        watch.watch(sent)
        let receipt = CargoRemotePlayerCommandReceipt(command: sent, screenName: "Living Room", status: .expired)
        let now = issuedAt.addingTimeInterval(62)
        XCTAssertEqual(watch.resolve([receipt], now: now).map(\.id), [sent.id])
        XCTAssertTrue(watch.resolve([receipt], now: now).isEmpty)
        XCTAssertTrue(watch.isEmpty)
    }

    func testDeliveredCommandIsDroppedWithoutANotice() {
        var watch = CargoPlayerCommandWatch()
        let sent = command()
        watch.watch(sent)
        let receipt = CargoRemotePlayerCommandReceipt(command: sent, screenName: "Living Room", status: .delivered)
        XCTAssertTrue(watch.resolve([receipt], now: issuedAt.addingTimeInterval(62)).isEmpty)
        XCTAssertTrue(watch.isEmpty)
    }

    func testCommandWithNoAnswerIsKeptThenDropped() {
        var watch = CargoPlayerCommandWatch()
        let sent = command()
        watch.watch(sent)
        let pending = CargoRemotePlayerCommandReceipt(command: sent, screenName: "Living Room")
        XCTAssertTrue(watch.resolve([pending], now: issuedAt.addingTimeInterval(62)).isEmpty)
        XCTAssertFalse(watch.isEmpty)
        // An older resident serves no receipts. The watch gives up 30 s after expiry.
        XCTAssertTrue(watch.resolve([], now: issuedAt.addingTimeInterval(70)).isEmpty)
        XCTAssertFalse(watch.isEmpty)
        XCTAssertTrue(watch.resolve([], now: issuedAt.addingTimeInterval(90)).isEmpty)
        XCTAssertTrue(watch.isEmpty)
    }

    func testToastNamesTheScreens() {
        let living = CargoRemotePlayerCommandReceipt(command: command(), screenName: "Living Room", status: .expired)
        let bedroom = CargoRemotePlayerCommandReceipt(command: command(), screenName: "Bedroom", status: .expired)
        XCTAssertNil(CargoPlayerCommandWatch.toast(for: []))
        let one = CargoPlayerCommandWatch.toast(for: [living, living])
        XCTAssertEqual(one?.message, "Living Room did not respond")
        XCTAssertEqual(one?.kind, CargoToast.Kind.error)
        XCTAssertEqual(one?.dismissal, CargoToast.Dismissal.after(5))
        XCTAssertEqual(CargoPlayerCommandWatch.toast(for: [living, bedroom])?.message, "Living Room and Bedroom did not respond")
    }
}
