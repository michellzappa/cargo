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

    func testFormatLinesTakeTheFirstFileOfAnEpisode() {
        let hd = CargoMediaFormat(width: 1920, height: 1080, videoCodec: "h264", audioCodec: "aac", audioChannels: 2)
        let uhd = CargoMediaFormat(width: 3840, height: 2160, videoCodec: "hevc", dynamicRange: .hdr10)
        let files = CargoLibraryFiles(libraryItemID: "show:X", files: [
            CargoLibraryFile(season: 1, episode: 1, fileName: "b.mkv", format: uhd),
            CargoLibraryFile(season: 1, episode: 1, fileName: "a.mkv", format: hd),
            CargoLibraryFile(season: 1, episode: 2, fileName: "c.mkv"),
            CargoLibraryFile(season: 1, episode: 3, fileName: "d.mkv", format: uhd)
        ])
        XCTAssertEqual(files.formatLines, ["S01E01": "1080p · H.264 · AAC 2.0", "S01E03": "4K · HEVC · HDR10"])
        XCTAssertEqual(files.formatLine(season: 1, episode: 1), "1080p · H.264 · AAC 2.0")
        XCTAssertNil(files.formatLine(season: 1, episode: 2))
        XCTAssertNil(files.titleFormatLine)

        let movie = CargoLibraryFiles(libraryItemID: "movie:X", files: [CargoLibraryFile(fileName: "X.mkv", format: uhd)])
        XCTAssertEqual(movie.titleFormatLine, "4K · HEVC · HDR10")
        XCTAssertTrue(movie.formatLines.isEmpty)
    }

    func testFileDecodesWithAndWithoutFormat() throws {
        // An older resident sends no format.
        let old = try JSONDecoder().decode(CargoLibraryFile.self, from: Data(#"{"fileName":"Heat (1995).mkv","sizeBytes":12}"#.utf8))
        XCTAssertNil(old.format)
        XCTAssertEqual(old.fileName, "Heat (1995).mkv")

        let json = #"{"season":1,"episode":2,"fileName":"X - S01E02.mkv","format":{"width":3840,"height":1600,"#
            + #""videoCodec":"hevc","dynamicRange":"dolbyVision","dolbyVisionProfile":8,"audioCodec":"eac3","audioChannels":6}}"#
        let new = try JSONDecoder().decode(CargoLibraryFile.self, from: Data(json.utf8))
        XCTAssertEqual(new.format?.dolbyVisionProfile, 8)
        XCTAssertEqual(new.format?.line, "4K · HEVC · Dolby Vision · Dolby Digital Plus 5.1")
    }

    func testRequestRefusesAnEmptyID() {
        XCTAssertFalse(CargoLibraryFilesRequest(libraryItemID: "").isValid)
        XCTAssertTrue(CargoLibraryFilesRequest(libraryItemID: "show:Lost (2004)").isValid)
    }
}
