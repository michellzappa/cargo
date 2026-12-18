import CargoRemoteKit
import XCTest

final class CargoTVHomeLayoutTests: XCTestCase {
    func testDefaultShowsAllRowsInCanonicalOrder() {
        let layout = CargoTVHomeLayout.default
        XCTAssertEqual(layout.visibleRows, CargoTVHomeRow.allCases)
        for row in CargoTVHomeRow.allCases {
            XCTAssertTrue(layout.isShown(row))
        }
    }

    func testHideAndShowRow() {
        var layout = CargoTVHomeLayout.default
        layout.setShown(.youtube, false)
        layout.setShown(.leavingSoon, false)
        XCTAssertFalse(layout.isShown(.youtube))
        XCTAssertFalse(layout.isShown(.leavingSoon))
        XCTAssertEqual(
            layout.visibleRows,
            [.continueWatching, .following, .watchlist, .recentlyAdded, .pinnedViews]
        )

        layout.setShown(.youtube, true)
        XCTAssertTrue(layout.isShown(.youtube))
        XCTAssertEqual(layout.visibleRows.last, .youtube)
    }

    func testMoveOffsetsAndDelta() {
        var layout = CargoTVHomeLayout.default
        layout.move(fromOffsets: IndexSet(integer: 4), toOffset: 1) // recentlyAdded after continueWatching
        XCTAssertEqual(layout.normalizedOrder[0], .continueWatching)
        XCTAssertEqual(layout.normalizedOrder[1], .recentlyAdded)
        XCTAssertEqual(layout.normalizedOrder[2], .following)

        layout.move(.recentlyAdded, by: -1)
        XCTAssertEqual(layout.normalizedOrder[0], .recentlyAdded)
        XCTAssertEqual(layout.normalizedOrder[1], .continueWatching)
    }

    func testLenientDecodeDropsUnknownAndAppendsMissing() throws {
        let json = #"{"order":["youtube","futureRow","youtube","watchlist"],"hidden":["futureRow","youtube"]}"#
        let decoded = try JSONDecoder().decode(CargoTVHomeLayout.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.normalizedOrder.prefix(2), [.youtube, .watchlist])
        XCTAssertEqual(decoded.normalizedOrder.count, CargoTVHomeRow.allCases.count)
        XCTAssertEqual(decoded.hidden, [.youtube])
        XCTAssertFalse(decoded.isShown(.youtube))
        XCTAssertTrue(decoded.isShown(.watchlist))
    }

    func testCommandWireRoundTrip() throws {
        var layout = CargoTVHomeLayout.default
        layout.setShown(.youtube, false)
        layout.move(.recentlyAdded, by: -2)

        let command = CargoRemoteCommand.setTVHomeLayout(layout)
        let data = try JSONEncoder().encode(command)
        let decoded = try JSONDecoder().decode(CargoRemoteCommand.self, from: data)
        XCTAssertEqual(decoded, command)
    }

    func testCLINameParsing() {
        XCTAssertEqual(CargoTVHomeRow(cliName: "continue-watching"), .continueWatching)
        XCTAssertEqual(CargoTVHomeRow(cliName: "continueWatching"), .continueWatching)
        XCTAssertEqual(CargoTVHomeRow(cliName: "PINNED-VIEWS"), .pinnedViews)
        XCTAssertNil(CargoTVHomeRow(cliName: "unknown"))
    }
}
