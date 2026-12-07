import Foundation
import XCTest
@testable import Cargo

/// The Theater metadata and artwork precedence of ADR 0004 (#395).
final class TheaterLocalMetadataTests: XCTestCase {
    func testContainerTagsReadTitleDescriptionAndYear() {
        let tags = TheaterContainerTags(formatTags: [
            "TITLE": "  Studio Tour ", "comment": "A walk through the studio.", "creation_time": "2019-04-02T10:00:00.000000Z"
        ])
        XCTAssertEqual(tags, TheaterContainerTags(title: "Studio Tour", overview: "A walk through the studio.", year: 2019))
    }

    func testDescriptionBeatsCommentAndDateBeatsCreationTime() {
        let tags = TheaterContainerTags(formatTags: [
            "description": "Real text", "comment": "Encoder note", "date": "2015", "creation_time": "2020-01-01T00:00:00Z"
        ])
        XCTAssertEqual(tags.overview, "Real text")
        XCTAssertEqual(tags.year, 2015)
    }

    func testEmptyAndNonsenseTagsGiveNothing() {
        XCTAssertEqual(TheaterContainerTags(formatTags: nil), TheaterContainerTags())
        XCTAssertEqual(TheaterContainerTags(formatTags: ["title": "   ", "date": "0000-00-00", "comment": 5]), TheaterContainerTags())
        XCTAssertNil(TheaterContainerTags.year(from: "99"))
        XCTAssertNil(TheaterContainerTags.year(from: "1700-01-01"))
    }

    func testTagsAreCappedAndStripControlCharacters() {
        let tags = TheaterContainerTags(formatTags: ["title": "A\u{0}B" + String(repeating: "x", count: 500)])
        XCTAssertEqual(tags.title?.count, TheaterContainerTags.maximumTitleLength)
        XCTAssertTrue(tags.title?.hasPrefix("AB") == true)
    }

    func testTagsFillOnlyWhatEarlierStepsLeftEmpty() {
        let tags = TheaterContainerTags(title: "Tag title", overview: "Tag text", year: 2001)
        // Your title wins over the tag. An empty overview and year take the tags.
        var result = TheaterLocalMetadata.filled(.init(title: "Mine", overview: nil, year: nil), with: tags, titleIsDefault: false)
        XCTAssertEqual(result, .init(title: "Mine", overview: "Tag text", year: 2001))
        // The file name fallback gives way to the tag title.
        result = TheaterLocalMetadata.filled(.init(title: "IMG_0042", overview: nil, year: nil), with: tags, titleIsDefault: true)
        XCTAssertEqual(result.title, "Tag title")
        // Library metadata that is there stays.
        result = TheaterLocalMetadata.filled(.init(title: "Library", overview: "Library text", year: 1999), with: tags, titleIsDefault: false)
        XCTAssertEqual(result, .init(title: "Library", overview: "Library text", year: 1999))
    }

    func testArtworkNamesPutTheFilesOwnImageFirst() {
        XCTAssertEqual(
            TheaterLocalMetadata.artworkFileNames(videoStem: "Clip"),
            ["Clip.jpg", "Clip.jpeg", "Clip.png", "poster.jpg", "poster.jpeg", "poster.png", "cover.jpg", "cover.jpeg", "cover.png"]
        )
        XCTAssertEqual(TheaterLocalMetadata.artworkFileNames(videoStem: nil).first, "poster.jpg")
    }

    func testImageTypeComesFromTheBytesNotTheName() {
        XCTAssertEqual(TheaterLocalMetadata.imageContentType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        XCTAssertEqual(TheaterLocalMetadata.imageContentType(of: Data([0x89, 0x50, 0x4E, 0x47, 0x0D])), "image/png")
        XCTAssertNil(TheaterLocalMetadata.imageContentType(of: Data("<html>".utf8)))
    }

    func testSidecarArtworkOrderAndSafety() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("art-\(UUID().uuidString)")
        let season = root.appendingPathComponent("Season 1", isDirectory: true)
        try fileManager.createDirectory(at: season, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01])
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D])
        let video = season.appendingPathComponent("E01.mkv")

        XCTAssertNil(TheaterLocalMetadata.sidecarArtwork(video: video, collectionRoot: root))

        // The show folder's poster serves every episode.
        try jpeg.write(to: root.appendingPathComponent("poster.jpg"))
        XCTAssertEqual(TheaterLocalMetadata.sidecarArtwork(video: video, collectionRoot: root)?.contentType, "image/jpeg")
        // A single file share ignores the folder above its own.
        XCTAssertNil(TheaterLocalMetadata.sidecarArtwork(video: video, collectionRoot: nil))

        // The file's own image beats a shared one.
        try png.write(to: season.appendingPathComponent("E01.png"))
        XCTAssertEqual(TheaterLocalMetadata.sidecarArtwork(video: video, collectionRoot: root)?.contentType, "image/png")

        // A text file with an image name never serves.
        try Data("not an image".utf8).write(to: season.appendingPathComponent("E01.png"))
        try Data("not an image".utf8).write(to: season.appendingPathComponent("E01.jpg"))
        XCTAssertEqual(TheaterLocalMetadata.sidecarArtwork(video: video, collectionRoot: root)?.contentType, "image/jpeg")
    }

    func testASymlinkThatLeavesTheFolderIsNotRead() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("art-\(UUID().uuidString)")
        let outside = fileManager.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).jpg")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root); try? fileManager.removeItem(at: outside) }
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: outside)
        try fileManager.createSymbolicLink(at: root.appendingPathComponent("Clip.jpg"), withDestinationURL: outside)

        XCTAssertNil(TheaterLocalMetadata.sidecarArtwork(video: root.appendingPathComponent("Clip.mp4"), collectionRoot: nil))
    }
}
