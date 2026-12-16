import CargoRemoteKit
import XCTest
@testable import Cargo

/// A test result belongs to one credential (cargo#206). These tests write no Keychain item: the
/// Keychain service is the one of the installed app.
@MainActor
final class ServiceCheckTests: XCTestCase {
    private func coordinator() -> CargoCoordinator {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cargo-checks-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
    }

    private let id = CargoServiceSetup.openSubtitles.id

    func testAChangedUsernameDropsTheResult() throws {
        let coordinator = coordinator()
        coordinator.serviceChecks[id] = CargoServiceCheck(outcome: .failed, line: "No")

        try coordinator.updateSettings { $0.openSubtitlesUsername = "other" }

        XCTAssertNil(coordinator.serviceChecks[id])
    }

    func testAnotherSettingKeepsTheResult() throws {
        let coordinator = coordinator()
        let passed = CargoServiceCheck(outcome: .passed, line: "Yes")
        coordinator.serviceChecks[id] = passed

        try coordinator.updateSettings { $0.subtitleLanguage = "pt" }

        XCTAssertEqual(coordinator.serviceChecks[id], passed)
    }

    func testForgettingCountsOneChange() {
        let coordinator = coordinator()
        let before = coordinator.serviceCheckGenerations[id, default: 0]

        coordinator.forgetServiceCheck(id)

        XCTAssertEqual(coordinator.serviceCheckGenerations[id], before + 1)
    }
}
