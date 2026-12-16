import XCTest
@testable import Cargo

final class SidecarDiscoveryTests: XCTestCase {
    func testAVideoListsItsOwnSubtitlesNewestFirstWithForcedLast() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let subs = directory.appendingPathComponent("Subs", isDirectory: true)
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        func make(_ url: URL, age: TimeInterval = 0) throws {
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        }
        let video = directory.appendingPathComponent("Movie (2020).mkv")
        try make(video)
        try make(directory.appendingPathComponent("Other (2021).mkv"))
        try make(directory.appendingPathComponent("Other (2021).srt"))
        try make(directory.appendingPathComponent("Movie (2020).srt"), age: 100)
        try make(directory.appendingPathComponent("Movie (2020).en.Release.srt"), age: 10)
        try make(directory.appendingPathComponent("Movie (2020).en.forced.srt"))
        try make(subs.appendingPathComponent("Movie (2020) - nl.srt"), age: 50)

        let tracks = TheaterMediaEngine.discoverSidecarSubtitles(for: video)

        XCTAssertEqual(tracks.map(\.detail), [
            "Movie (2020).en.Release.srt", "Movie (2020) - nl.srt", "Movie (2020).srt", "Movie (2020).en.forced.srt"
        ])
        XCTAssertEqual(tracks.map(\.label), ["English", "Dutch", "English", "English Forced"])
    }
}
