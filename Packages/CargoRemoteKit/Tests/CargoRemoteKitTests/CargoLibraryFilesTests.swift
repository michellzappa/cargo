import XCTest
@testable import CargoRemoteKit

final class CargoLibraryFilesTests: XCTestCase {
    private func item(_ kind: CargoRemoteLibraryKind, path: String, videoID: String? = nil) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "\(kind.rawValue):X", kind: kind, title: "X", year: 2020, relativePath: path,
            sizeBytes: 1, addedAt: Date(timeIntervalSince1970: 0), seasonCount: 0, episodeCount: 0, episodes: [:],
            videoID: videoID
        )
    }

    func testFileNameDropsEveryFolder() {
        XCTAssertEqual(CargoLibraryFiles.fileName(ofPath: "Movies/Heat (1995).mkv"), "Heat (1995).mkv")
        XCTAssertEqual(CargoLibraryFiles.fileName(ofPath: "Shelf/Sub/Clip [abc].mp4"), "Clip [abc].mp4")
        XCTAssertEqual(CargoLibraryFiles.fileName(ofPath: "Alone.mp4"), "Alone.mp4")
        XCTAssertNil(CargoLibraryFiles.fileName(ofPath: ""))
        XCTAssertEqual(CargoLibraryFiles.line("Heat (1995).mkv"), "File: Heat (1995).mkv")
    }

    func testTitleFileNameIsForMoviesAndLocalVideosOnly() {
        XCTAssertEqual(CargoLibraryFiles.titleFileName(of: item(.movie, path: "Movies/Heat (1995).mkv")), "Heat (1995).mkv")
        XCTAssertEqual(CargoLibraryFiles.titleFileName(of: item(.video, path: "Practice/Scales.mp4")), "Scales.mp4")
        XCTAssertNil(CargoLibraryFiles.titleFileName(of: item(.video, path: "YouTube/Chan/Talk [id].mp4", videoID: "id")))
        XCTAssertNil(CargoLibraryFiles.titleFileName(of: item(.show, path: "TV Shows/Lost (2004)")))
    }

    func testFilesSortBySeasonAndEpisode() {
        let files = CargoLibraryFiles(libraryItemID: "show:X", files: [
            CargoLibraryFile(season: 2, episode: 1, fileName: "X - S02E01.mkv"),
            CargoLibraryFile(season: 1, episode: 2, fileName: "X - S01E02.mkv"),
            CargoLibraryFile(season: 1, episode: 1, fileName: "X - S01E01.mkv")
        ])
        XCTAssertEqual(files.files.map(\.fileName), ["X - S01E01.mkv", "X - S01E02.mkv", "X - S02E01.mkv"])
    }

    func testEpisodeLookupTakesTheFirstFile() {
        let files = CargoLibraryFiles(libraryItemID: "show:X", files: [
            CargoLibraryFile(season: 1, episode: 1, fileName: "b.mkv"),
            CargoLibraryFile(season: 1, episode: 1, fileName: "a.mkv"),
            CargoLibraryFile(season: 1, episode: 3, fileName: "c.mkv")
        ])
        XCTAssertEqual(files.fileName(season: 1, episode: 1), "a.mkv")
        XCTAssertNil(files.fileName(season: 1, episode: 2))
        XCTAssertEqual(files.episodeFileNames, ["S01E01": "a.mkv", "S01E03": "c.mkv"])
    }

    func testRequestRefusesAnEmptyID() {
        XCTAssertFalse(CargoLibraryFilesRequest(libraryItemID: "").isValid)
        XCTAssertTrue(CargoLibraryFilesRequest(libraryItemID: "show:Lost (2004)").isValid)
    }
}
