import CargoRemoteKit
import XCTest

final class CargoHomeLayoutTests: XCTestCase {
    func testDefaultIncludesEverySectionInOrder() {
        let layout = CargoHomeLayout.default
        XCTAssertEqual(layout.visibleSections, CargoHomeSection.allCases)
        XCTAssertEqual(layout.summaryText, "All")
    }

    func testToggleAndReorderRoundTripsThroughStorageValue() {
        var layout = CargoHomeLayout.default
        layout.toggle(.youtube)
        layout.moveUp(.recentMovies)
        layout.moveDown(.continueWatching)

        let restored = CargoHomeLayout(storageValue: layout.storageValue)
        XCTAssertEqual(restored, layout)
        XCTAssertFalse(restored.isVisible(.youtube))
        XCTAssertEqual(restored.summaryText, "\(CargoHomeSection.allCases.count - 1) of \(CargoHomeSection.allCases.count)")
        XCTAssertEqual(restored.order[0], .upcomingTV)
        XCTAssertEqual(restored.order[1], .continueWatching)
        XCTAssertEqual(restored.order[3], .recentMovies)
    }

    func testNormalizationAppendsMissingSectionsAndDropsDuplicates() {
        let layout = CargoHomeLayout(order: [.recentShows, .recentShows, .continueWatching], hidden: [])
        XCTAssertEqual(layout.order.first, .recentShows)
        XCTAssertEqual(layout.order[1], .continueWatching)
        XCTAssertEqual(layout.order.count, CargoHomeSection.allCases.count)
    }

    func testInvalidStorageFallsBackToDefault() {
        XCTAssertEqual(CargoHomeLayout(storageValue: "not json"), .default)
        XCTAssertEqual(CargoHomeLayout(storageValue: ""), .default)
    }
}
