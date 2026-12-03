import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

final class ShelfTests: XCTestCase {
    func testDefaultSettingsHaveOneDocumentariesShelf() throws {
        XCTAssertEqual(CargoSettings().shelves, CargoShelf.defaults)
        // State saved before shelves existed gets the default.
        let data = Data(#"{"moviesDirectoryName":"Movies"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(CargoSettings.self, from: data).shelves, CargoShelf.defaults)
        // A saved empty list stays empty.
        var empty = CargoSettings()
        empty.shelves = []
        let roundTrip = try JSONDecoder().decode(CargoSettings.self, from: JSONEncoder().encode(empty))
        XCTAssertEqual(roundTrip.shelves, [])
    }

    func testPreviewKeepsLayoutInsideShelf() {
        let settings = CargoSettings()
        let shelf = CargoShelf.documentaries
        let movie = LibraryOrganizer.preview(for: "Free.Solo.2018.1080p.BluRay.x264-GRP.mkv", settings: settings, shelf: shelf)
        XCTAssertEqual(movie.relativePath, "Documentaries/Free Solo (2018).mkv")
        let episode = LibraryOrganizer.preview(for: "Planet.Earth.2006.S01E02.1080p.mkv", settings: settings, shelf: shelf)
        XCTAssertEqual(episode.relativePath, "Documentaries/Planet Earth (2006)/Season 01/Planet Earth (2006) - S01E02.mkv")
        XCTAssertEqual(LibraryOrganizer.preview(for: "Free.Solo.2018.mkv", settings: settings).relativePath, "Movies/Free Solo (2018).mkv")
    }

    func testPreviewIgnoresShelfThatDoesNotTakeTheMedia() {
        let tvOnly = CargoShelf(id: "t", name: "T", folderName: "TVOnly", media: .tv, genreIDs: [1])
        let movie = LibraryOrganizer.preview(for: "Free.Solo.2018.mkv", settings: CargoSettings(), shelf: tvOnly)
        XCTAssertEqual(movie.relativePath, "Movies/Free Solo (2018).mkv")
    }

    func testScanReadsShelfFoldersAndTagsItems() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfScan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in [
            "Movies/Arrival (2016).mkv",
            "Documentaries/Free Solo (2018).mkv",
            "Documentaries/Planet Earth (2006)/Season 01/Planet Earth (2006) - S01E01.mkv"
        ] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let items = LibraryIndex.scan(root: root, settings: CargoSettings())
        XCTAssertEqual(items.first { $0.id == "movie:Arrival (2016)" }?.shelfID, nil)
        let solo = try XCTUnwrap(items.first { $0.id == "movie:Free Solo (2018)" })
        XCTAssertEqual(solo.shelfID, "documentaries")
        XCTAssertEqual(solo.relativePath, "Documentaries/Free Solo (2018).mkv")
        XCTAssertEqual(items.first { $0.kind == .show }?.shelfID, "documentaries")
        // Episode files of a show on a mixed shelf are not movies.
        XCTAssertEqual(items.filter { $0.relativePath.hasPrefix("Documentaries/Planet Earth") }.map(\.kind), [.show])
    }

    func testMovePlanBetweenBuiltInAndShelf() throws {
        let item = LibraryItem(id: "movie:Free Solo (2018)", kind: .movie, title: "Free Solo", year: 2018,
                               relativePath: "Movies/Free Solo (2018).mkv", sizeBytes: 1, addedAt: Date(), episodes: [:])
        let plan = try CargoShelfPlanner.movePlan(item: item, shelfID: "documentaries", settings: CargoSettings())
        XCTAssertEqual(plan.from, "Movies/Free Solo (2018).mkv")
        XCTAssertEqual(plan.to, "Documentaries/Free Solo (2018).mkv")
        var moved = item
        moved.relativePath = plan.to
        moved.shelfID = "documentaries"
        XCTAssertEqual(try CargoShelfPlanner.movePlan(item: moved, shelfID: nil, settings: CargoSettings()).to, "Movies/Free Solo (2018).mkv")
        XCTAssertThrowsError(try CargoShelfPlanner.movePlan(item: moved, shelfID: "documentaries", settings: CargoSettings()))
        XCTAssertThrowsError(try CargoShelfPlanner.movePlan(item: item, shelfID: "missing", settings: CargoSettings()))
    }

    func testRemoteItemCarriesShelfIDAndNoAbsolutePath() throws {
        var item = LibraryItem(id: "movie:Free Solo (2018)", kind: .movie, title: "Free Solo", year: 2018,
                               relativePath: "Documentaries/Free Solo (2018).mkv", sizeBytes: 1, addedAt: Date(), episodes: [:])
        item.shelfID = "documentaries"
        let data = try JSONEncoder().encode(CargoRemoteLibraryItem(item))
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains(#""shelfID":"documentaries""#))
        XCTAssertFalse(json.contains("/Volumes"))
    }

    func testShelfCommandsRoundTrip() throws {
        let commands: [CargoRemoteCommand] = [
            .saveShelf(.documentaries),
            .removeShelf(id: "documentaries"),
            .moveToShelf(libraryItemID: "movie:Free Solo (2018)", shelfID: "documentaries"),
            .moveToShelf(libraryItemID: "movie:Free Solo (2018)", shelfID: nil)
        ]
        for command in commands {
            let data = try JSONEncoder().encode(command)
            XCTAssertEqual(try JSONDecoder().decode(CargoRemoteCommand.self, from: data), command)
        }
    }
}
