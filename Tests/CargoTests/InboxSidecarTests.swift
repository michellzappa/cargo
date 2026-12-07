import Foundation
import XCTest
@testable import Cargo

/// The subtitle handoff of ADR 0004: sidecars move and take the video's new name (#395).
final class InboxSidecarTests: XCTestCase {
    func testSuffixAcceptsTheFourShapesOfTheADR() {
        XCTAssertEqual(InboxSidecars.suffix(of: "Movie.srt", videoStem: "Movie"), ".srt")
        XCTAssertEqual(InboxSidecars.suffix(of: "Movie.vtt", videoStem: "Movie"), ".vtt")
        XCTAssertEqual(InboxSidecars.suffix(of: "Movie.en.srt", videoStem: "Movie"), ".en.srt")
        XCTAssertEqual(InboxSidecars.suffix(of: "Movie.pt-BR.vtt", videoStem: "Movie"), ".pt-BR.vtt")
        XCTAssertEqual(InboxSidecars.suffix(of: "Movie.en.forced.srt", videoStem: "Movie"), ".en.forced.srt")
    }

    func testSuffixIgnoresCaseOfStemAndExtension() {
        XCTAssertEqual(InboxSidecars.suffix(of: "MOVIE.EN.SRT", videoStem: "movie"), ".EN.SRT")
    }

    func testSuffixRefusesOtherFiles() {
        XCTAssertNil(InboxSidecars.suffix(of: "Movie.mkv", videoStem: "Movie"))
        XCTAssertNil(InboxSidecars.suffix(of: "Movie.nfo", videoStem: "Movie"))
        XCTAssertNil(InboxSidecars.suffix(of: "Movie2.srt", videoStem: "Movie"))
        XCTAssertNil(InboxSidecars.suffix(of: "Other.srt", videoStem: "Movie"))
        XCTAssertNil(InboxSidecars.suffix(of: "Movie.srt", videoStem: "Movie.srt"))
        XCTAssertNil(InboxSidecars.suffix(of: "Movie.a.b.c.srt", videoStem: "Movie"))
        XCTAssertNil(InboxSidecars.suffix(of: "Movie.some label.srt", videoStem: "Movie"))
        XCTAssertNil(InboxSidecars.suffix(of: "Movie..srt", videoStem: "Movie"))
    }

    func testALongerVideoStemClaimsItsOwnSidecars() {
        let names = ["Show S01E01.en.srt", "Show S01E01 Extended.en.srt"]
        let plain = InboxSidecars.sidecars(among: names, videoStem: "Show S01E01", otherVideoStems: ["Show S01E01 Extended"])
        XCTAssertEqual(plain.map(\.fileName), ["Show S01E01.en.srt"])
        let extended = InboxSidecars.sidecars(among: names, videoStem: "Show S01E01 Extended")
        XCTAssertEqual(extended.map(\.fileName), ["Show S01E01 Extended.en.srt"])
    }

    func testDestinationNameFollowsTheVideo() {
        XCTAssertEqual(
            InboxSidecars.destinationName(suffix: ".en.srt", videoDestinationName: "Movie (2001).mkv"),
            "Movie (2001).en.srt"
        )
    }

    func testMoveRenamesSidecarsBesideTheOrganizedVideo() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("sidecar-\(UUID().uuidString)")
        let inbox = root.appendingPathComponent("_Inbox/Release.2001.1080p", isDirectory: true)
        let library = root.appendingPathComponent("Movies/Movie (2001)", isDirectory: true)
        try fileManager.createDirectory(at: inbox, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let video = inbox.appendingPathComponent("Release.2001.1080p.mkv")
        for name in ["Release.2001.1080p.mkv", "Release.2001.1080p.en.srt", "Release.2001.1080p.vtt", "Release.2001.1080p.nfo", "Other.srt"] {
            try Data(name.utf8).write(to: inbox.appendingPathComponent(name))
        }
        let destination = library.appendingPathComponent("Movie (2001).mkv")
        try fileManager.moveItem(at: video, to: destination)

        let moved = InboxSidecars.move(sidecarsOf: video, to: destination)

        XCTAssertEqual(Set(moved.map(\.lastPathComponent)), ["Movie (2001).en.srt", "Movie (2001).vtt"])
        XCTAssertTrue(fileManager.fileExists(atPath: library.appendingPathComponent("Movie (2001).en.srt").path))
        XCTAssertFalse(fileManager.fileExists(atPath: inbox.appendingPathComponent("Release.2001.1080p.en.srt").path))
        // Files that are not subtitles of this video stay.
        XCTAssertTrue(fileManager.fileExists(atPath: inbox.appendingPathComponent("Release.2001.1080p.nfo").path))
        XCTAssertTrue(fileManager.fileExists(atPath: inbox.appendingPathComponent("Other.srt").path))
    }

    func testMoveNeverOverwritesAnExistingSubtitle() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("sidecar-\(UUID().uuidString)")
        try fileManager.createDirectory(at: root.appendingPathComponent("in"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: root.appendingPathComponent("out"), withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let video = root.appendingPathComponent("in/A.mkv")
        try Data("new".utf8).write(to: root.appendingPathComponent("in/A.srt"))
        try Data("old".utf8).write(to: root.appendingPathComponent("out/B.srt"))
        let moved = InboxSidecars.move(sidecarsOf: video, to: root.appendingPathComponent("out/B.mkv"))

        XCTAssertTrue(moved.isEmpty)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("out/B.srt"), encoding: .utf8), "old")
        XCTAssertTrue(fileManager.fileExists(atPath: root.appendingPathComponent("in/A.srt").path))
    }
}
