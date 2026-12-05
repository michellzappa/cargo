import XCTest
@testable import CargoRemoteKit

final class CargoVideoFoldersTests: XCTestCase {
    private struct Video { let title: String; let folder: String? }

    func testGroupsByFolderSortedLikeFinder() {
        let items = [
            Video(title: "Mariah Releasing Worry", folder: "THOY 30min"),
            Video(title: "01 Crosstraining", folder: "Yoga"),
            Video(title: "16 Katiza Unlocking THE Breath", folder: "THOY 15min"),
            Video(title: "Erica FLOW State", folder: "THOY 30min")
        ]
        let groups = CargoVideoFolders.group(items, folder: \.folder)
        XCTAssertEqual(groups.map(\.name), ["THOY 15min", "THOY 30min", "Yoga"])
        XCTAssertEqual(groups[1].items.map(\.title), ["Mariah Releasing Worry", "Erica FLOW State"])
    }

    func testOneFolderHasNoHeader() {
        let groups = CargoVideoFolders.group([Video(title: "A", folder: "Yoga"), Video(title: "B", folder: "Yoga")], folder: \.folder)
        XCTAssertEqual(groups.count, 1)
        XCTAssertNil(groups[0].name)
        XCTAssertTrue(CargoVideoFolders.group([Video](), folder: \.folder).isEmpty)
    }

    func testResidentPathResolvesAgainstTheAddress() {
        CargoResidentAddress.baseURL = URL(string: "http://mini.tail.ts.net:39817")
        XCTAssertEqual(
            CargoResidentAddress.resolve("/v1/library/thumbnails/ab.jpg")?.absoluteString,
            "http://mini.tail.ts.net:39817/v1/library/thumbnails/ab.jpg"
        )
        XCTAssertEqual(CargoResidentAddress.resolve("https://i.ytimg.com/vi/x/hq.jpg")?.host, "i.ytimg.com")
        CargoResidentAddress.baseURL = nil
        XCTAssertNil(CargoResidentAddress.resolve("/v1/library/thumbnails/ab.jpg"))
    }
}
