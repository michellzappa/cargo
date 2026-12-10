import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// Seek previews (cargo#497): the job makes the frames, and the stream route
/// lists them in the master playlist and serves them.
final class SeekPreviewTests: XCTestCase {
    func testJobMakesPreviewsAndTheMasterPlaylistNamesThem() async throws {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else {
            throw XCTSkip("FFmpeg is required for the seek preview fixture.")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoSeekPreviewTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let movie = directory.appendingPathComponent("Fixture.mkv")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=25",
            "-c:v", "libx264", "-g", "48", movie.path
        ]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let previews = CargoSeekPreviews(folder: directory.appendingPathComponent("seek-previews"))
        let queued = await previews.request(movie, path: "Fixture.mkv")
        XCTAssertEqual(queued.state, .queued)
        var made: (index: CargoSeekPreviewIndex, media: URL)?
        for _ in 0..<120 {
            made = await previews.preview(for: movie)
            if made != nil { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let preview = try XCTUnwrap(made)
        // Frames at 0, 10 and (when ffmpeg's fps filter keeps the tail) 20 s,
        // 320 px wide with the source aspect.
        XCTAssertTrue((2...3).contains(preview.index.frames.count))
        XCTAssertEqual(preview.index.height, 180)
        // The files can appear before the actor counts the job as made.
        var status = await previews.status()
        for _ in 0..<40 {
            if status.phase == .idle && status.made == 1 { break }
            try await Task.sleep(for: .milliseconds(250))
            status = await previews.status()
        }
        let again = await previews.request(movie, path: "Fixture.mkv")
        XCTAssertEqual(again.state, .ready)
        XCTAssertEqual(status.made, 1)
        XCTAssertEqual(status.phase, .idle)

        let sessions = CargoPlaybackSessionStore(
            mediaEngine: TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache"))
        )
        let session = try await sessions.create(from: CargoRemotePlaybackTarget(
            libraryItemID: "fixture", season: nil, episode: nil, title: "Fixture",
            fileURL: movie, scopeRoot: directory, didStartSecurityScope: false
        ))
        XCTAssertEqual(session.mode.rawValue, "hls")
        let route = CargoPlaybackStreamRoute(sessions: sessions, previews: previews)
        func get(_ uri: String, range: String? = nil) async -> CargoAPIResponse {
            await route.respond(CargoAPIRequest(
                method: "GET", uri: uri, headers: range.map { ["range": $0] } ?? [:], body: Data()
            ))
        }

        let master = String(decoding: await get(session.playbackURL).body, as: UTF8.self)
        XCTAssertTrue(master.contains("#EXT-X-VERSION:4"))
        let line = try XCTUnwrap(master.split(separator: "\n").first { $0.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") })
        XCTAssertTrue(line.contains("RESOLUTION=320x180"))
        let uri = try XCTUnwrap(line.components(separatedBy: "URI=\"").last?.dropLast())

        let playlist = await get(String(uri))
        XCTAssertEqual(playlist.statusCode, 200)
        let text = String(decoding: playlist.body, as: UTF8.self)
        XCTAssertTrue(text.contains("#EXT-X-I-FRAMES-ONLY"))
        let first = preview.index.frames[0]
        XCTAssertTrue(text.contains("#EXT-X-BYTERANGE:\(first.length)@\(first.offset)"))
        let mediaURI = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("/v1/playback/stream/") })

        let frame = await get(String(mediaURI), range: "bytes=\(first.offset)-\(first.offset + first.length - 1)")
        XCTAssertEqual(frame.statusCode, 206)
        XCTAssertEqual(frame.contentType, "video/mp2t")
        XCTAssertEqual(frame.fileSlice?.length, Int64(first.length))
    }
}
