import XCTest
@testable import CargoRemoteKit

final class CargoLibraryTrashTests: XCTestCase {
    func testPendingMessageNamesTheTitleAndEverySeasonOfASeries() {
        XCTAssertEqual(CargoLibraryTrashPlan.pendingMessage(title: "Dune", isSeries: false), "Moving Dune to Trash…")
        XCTAssertEqual(
            CargoLibraryTrashPlan.pendingMessage(title: "Severance", isSeries: true),
            "Moving Severance, all seasons, to Trash…"
        )
    }
}
