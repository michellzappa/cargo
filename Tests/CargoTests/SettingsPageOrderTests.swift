import XCTest
@testable import Cargo

final class SettingsPageOrderTests: XCTestCase {
    func testTitlesAreUnique() {
        let titles = CargoSettingsPage.allCases.map(\.title)
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    /// A group title shows above its first page, so a group must not come back later in the list.
    func testGroupsAreContiguous() {
        var seen: [String] = []
        for page in CargoSettingsPage.allCases where seen.last != page.group {
            XCTAssertFalse(seen.contains(page.group), "\(page.group) comes back after another group")
            seen.append(page.group)
        }
        XCTAssertEqual(seen.count, 4)
    }

    func testIndexMatchesPosition() {
        for (position, page) in CargoSettingsPage.allCases.enumerated() {
            XCTAssertEqual(page.index, position)
        }
        XCTAssertEqual(CargoSettingsPage.allCases.first, .general)
    }
}
