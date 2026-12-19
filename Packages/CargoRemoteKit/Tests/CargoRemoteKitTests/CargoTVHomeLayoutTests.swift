import CargoRemoteKit
import XCTest

final class CargoTVHomeLayoutTests: XCTestCase {
    private let sampleShelves = [
        CargoShelf(id: "documentaries", name: "Documentaries", folderName: "Documentaries", media: .both, symbol: "globe.europe.africa"),
        CargoShelf(id: "practice", name: "Practice", folderName: "Practice", media: .video, symbol: "figure.yoga"),
        CargoShelf.youtube
    ]

    func testDefaultVisibilityAndOrder() {
        let layout = CargoTVHomeLayout.default
        XCTAssertTrue(layout.isDefault(shelves: sampleShelves))
        XCTAssertEqual(
            layout.visibleRows(shelves: sampleShelves),
            [.continueWatching, .following, .watchlist, .leavingSoon, .recentlyAdded, .pinnedViews, .youtube]
        )
        XCTAssertFalse(layout.isShown(.movies))
        XCTAssertFalse(layout.isShown(.shows))
        XCTAssertFalse(layout.isShown(.shelf("documentaries")))
        XCTAssertFalse(layout.isShown(.shelf("practice")))
        // YouTube shelf is not duplicated as shelf:youtube.
        XCTAssertEqual(
            layout.normalizedOrder(shelves: sampleShelves),
            CargoTVHomeRow.builtInRows + [.shelf("documentaries"), .shelf("practice")]
        )
    }

    func testHideShowAndOptInRows() {
        var layout = CargoTVHomeLayout.default
        layout.setShown(.youtube, false, shelves: sampleShelves)
        layout.setShown(.leavingSoon, false, shelves: sampleShelves)
        layout.setShown(.movies, true, shelves: sampleShelves)
        layout.setShown(.shows, true, shelves: sampleShelves)
        layout.setShown(.shelf("documentaries"), true, shelves: sampleShelves)

        XCTAssertFalse(layout.isDefault(shelves: sampleShelves))
        XCTAssertFalse(layout.isShown(.youtube))
        XCTAssertFalse(layout.isShown(.leavingSoon))
        XCTAssertTrue(layout.isShown(.movies))
        XCTAssertTrue(layout.isShown(.shows))
        XCTAssertTrue(layout.isShown(.shelf("documentaries")))
        XCTAssertEqual(
            layout.visibleRows(shelves: sampleShelves),
            [.continueWatching, .following, .watchlist, .recentlyAdded, .movies, .shows, .pinnedViews, .shelf("documentaries")]
        )

        layout.setShown(.shelf("documentaries"), false, shelves: sampleShelves)
        XCTAssertFalse(layout.isShown(.shelf("documentaries")))
    }

    func testMoveOffsetsAndDeltaIncludingCustomShelf() {
        var layout = CargoTVHomeLayout.default
        layout.setShown(.shelf("documentaries"), true, shelves: sampleShelves)
        let orderBefore = layout.normalizedOrder(shelves: sampleShelves)
        let docIndex = try! XCTUnwrap(orderBefore.firstIndex(of: .shelf("documentaries")))

        layout.move(fromOffsets: IndexSet(integer: docIndex), toOffset: 1, shelves: sampleShelves)
        XCTAssertEqual(layout.normalizedOrder(shelves: sampleShelves)[0], .continueWatching)
        XCTAssertEqual(layout.normalizedOrder(shelves: sampleShelves)[1], .shelf("documentaries"))

        layout.move(.shelf("documentaries"), by: -1, shelves: sampleShelves)
        XCTAssertEqual(layout.normalizedOrder(shelves: sampleShelves)[0], .shelf("documentaries"))
        XCTAssertEqual(layout.normalizedOrder(shelves: sampleShelves)[1], .continueWatching)
    }

    func testLenientDecodeLegacyAndFutureJSON() throws {
        let legacyJSON = #"{"order":["youtube","futureRow","youtube","watchlist"],"hidden":["futureRow","youtube"]}"#
        let legacy = try JSONDecoder().decode(CargoTVHomeLayout.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.normalizedOrder.prefix(2), [.youtube, .watchlist])
        XCTAssertEqual(legacy.normalizedOrder.count, CargoTVHomeRow.builtInRows.count)
        XCTAssertEqual(legacy.hidden, [.youtube])
        XCTAssertEqual(legacy.enabled, [])
        XCTAssertFalse(legacy.isShown(.youtube))
        XCTAssertFalse(legacy.isShown(.movies))
        XCTAssertTrue(legacy.isShown(.watchlist))

        let withEnabledJSON = #"{"order":["movies","shelf:documentaries","shelf:youtube"],"hidden":[],"enabled":["movies","shelf:documentaries","shelf:youtube","futureRow"]}"#
        let decoded = try JSONDecoder().decode(CargoTVHomeLayout.self, from: Data(withEnabledJSON.utf8))
        XCTAssertTrue(decoded.isShown(.movies))
        XCTAssertTrue(decoded.isShown(.shelf("documentaries")))
        XCTAssertFalse(decoded.normalizedOrder.contains(.shelf("youtube")))
    }

    func testRemovedCustomShelfIsFilteredWhenShelvesProvided() {
        var layout = CargoTVHomeLayout.default
        layout.setShown(.shelf("removed"), true)
        XCTAssertTrue(layout.isShown(.shelf("removed")))
        XCTAssertFalse(layout.visibleRows(shelves: sampleShelves).contains(.shelf("removed")))
    }

    func testCommandWireRoundTrip() throws {
        var layout = CargoTVHomeLayout.default
        layout.setShown(.youtube, false, shelves: sampleShelves)
        layout.setShown(.movies, true, shelves: sampleShelves)
        layout.setShown(.shelf("documentaries"), true, shelves: sampleShelves)
        layout.move(.movies, by: -2, shelves: sampleShelves)

        let command = CargoRemoteCommand.setTVHomeLayout(layout)
        let data = try JSONEncoder().encode(command)
        let decoded = try JSONDecoder().decode(CargoRemoteCommand.self, from: data)
        XCTAssertEqual(decoded, command)
    }

    func testCLINameParsing() {
        XCTAssertEqual(CargoTVHomeRow(cliName: "continue-watching"), .continueWatching)
        XCTAssertEqual(CargoTVHomeRow(cliName: "continueWatching"), .continueWatching)
        XCTAssertEqual(CargoTVHomeRow(cliName: "PINNED-VIEWS"), .pinnedViews)
        XCTAssertEqual(CargoTVHomeRow(cliName: "movies"), .movies)
        XCTAssertEqual(CargoTVHomeRow(cliName: "shows"), .shows)
        XCTAssertEqual(CargoTVHomeRow(cliName: "tv-shows"), .shows)
        XCTAssertEqual(CargoTVHomeRow(cliName: "series"), .shows)
        XCTAssertEqual(CargoTVHomeRow(cliName: "shelf:documentaries", shelves: sampleShelves), .shelf("documentaries"))
        XCTAssertEqual(CargoTVHomeRow(cliName: "Documentaries", shelves: sampleShelves), .shelf("documentaries"))
        XCTAssertNil(CargoTVHomeRow(cliName: "shelf:youtube", shelves: sampleShelves))
        XCTAssertNil(CargoTVHomeRow(cliName: "unknown"))
    }
}
