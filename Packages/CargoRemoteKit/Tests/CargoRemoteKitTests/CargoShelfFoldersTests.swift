import XCTest
@testable import CargoRemoteKit

final class CargoShelfFoldersTests: XCTestCase {
    /// The layout of the Music shelf on mz-mini, by relative path.
    private let music = [
        "Music/Zappa/Eat That Question (2016).mp4",
        "Music/Zappa/Roxy The Movie (2015).mkv",
        "Music/Performing Arts/Akhnaten (Met Opera, 2019)/Act 1.mkv",
        "Music/Performing Arts/Akhnaten (Met Opera, 2019)/Act 2.mkv",
        "Music/Performing Arts/Akhnaten (Met Opera, 2019)/Act 3.mkv",
        "Music/Stop Making Sense (1984).mkv",
        "Music/Heat (1995)/Heat (1995).mkv"
    ]

    private func listing(_ paths: [String], at path: String) -> CargoShelfFolders.Listing<String> {
        CargoShelfFolders.listing(paths, at: path) { CargoShelfFolders.folders(relativePath: $0) }
    }

    func testFoldersOfAPath() {
        XCTAssertEqual(CargoShelfFolders.folders(relativePath: "Music/Performing Arts/Akhnaten/Act 1.mkv"), ["Performing Arts", "Akhnaten"])
        XCTAssertEqual(CargoShelfFolders.folders(relativePath: "Music/Stop Making Sense (1984).mkv"), [])
        XCTAssertEqual(CargoShelfFolders.folders(relativePath: "Documentaries/Planet Earth (2006)"), [])
        XCTAssertEqual(CargoShelfFolders.folders(relativePath: "Practice/Yoga/THOY 30min/Day 1.mp4"), ["Yoga", "THOY 30min"])
        XCTAssertEqual(CargoShelfFolders.folders(relativePath: "loose.mkv"), [])
    }

    func testShelfRootShowsFoldersAndLooseTitles() {
        let root = listing(music, at: "")
        XCTAssertEqual(root.folders.map(\.name), ["Performing Arts", "Zappa"])
        XCTAssertEqual(root.folders.map(\.titleCount), [3, 2])
        // A folder with one title shows as that title, in the input order.
        XCTAssertEqual(root.items, ["Music/Stop Making Sense (1984).mkv", "Music/Heat (1995)/Heat (1995).mkv"])
    }

    func testNestedFolders() {
        let arts = listing(music, at: "Performing Arts")
        XCTAssertEqual(
            arts.folders,
            [.init(path: "Performing Arts/Akhnaten (Met Opera, 2019)", name: "Akhnaten (Met Opera, 2019)", titleCount: 3)]
        )
        XCTAssertTrue(arts.items.isEmpty)
        let opera = listing(music, at: "Performing Arts/Akhnaten (Met Opera, 2019)")
        XCTAssertTrue(opera.folders.isEmpty)
        XCTAssertEqual(opera.items.count, 3)
    }

    func testFolderWithOneTitleDeeperStaysAFolder() {
        let practice = ["Practice/Yoga/THOY 30min/Day 1.mp4"]
        // At the root, Yoga holds the title two levels down, so it stays a folder.
        XCTAssertEqual(listing(practice, at: "").folders.map(\.path), ["Yoga"])
        XCTAssertEqual(listing(practice, at: "").items, [])
        // Inside Yoga, THOY 30min holds one title and no subfolder, so it shows as that title.
        XCTAssertEqual(listing(practice, at: "Yoga").items, ["Practice/Yoga/THOY 30min/Day 1.mp4"])
        XCTAssertEqual(listing(practice, at: "Yoga").folders, [])
    }

    func testUnknownPathIsEmpty() {
        let gone = listing(music, at: "Nowhere")
        XCTAssertTrue(gone.folders.isEmpty)
        XCTAssertTrue(gone.items.isEmpty)
    }

    func testTrailParentAndYouTube() {
        XCTAssertEqual(CargoShelfFolders.trail("Performing Arts/Akhnaten"), "Performing Arts › Akhnaten")
        XCTAssertNil(CargoShelfFolders.trail(""))
        XCTAssertEqual(CargoShelfFolders.parent(of: "Performing Arts/Akhnaten"), "Performing Arts")
        XCTAssertEqual(CargoShelfFolders.parent(of: "Zappa"), "")
        XCTAssertFalse(CargoShelfFolders.browses(.youtube))
        XCTAssertTrue(CargoShelfFolders.browses(.documentaries))
    }
}
