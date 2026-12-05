import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

final class YouTubeStreamTests: XCTestCase {
    /// A small `yt-dlp -J` answer with the fields Cargo reads, hand made from a real one.
    private static func sample(
        liveStatus: String = "not_live",
        availability: String = "public",
        duration: Int? = 212,
        formats: String? = nil
    ) -> Data {
        let defaultFormats = """
        {"format_id":"140","url":"https://rr1.googlevideo.com/audio-low","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":48.0,"tbr":48.0,"protocol":"https"},
        {"format_id":"140-hi","url":"https://rr1.googlevideo.com/audio-high","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":129.5,"tbr":129.5,"protocol":"https"},
        {"format_id":"251","url":"https://rr1.googlevideo.com/opus","ext":"webm","vcodec":"none","acodec":"opus","abr":160.0,"tbr":160.0,"protocol":"https"},
        {"format_id":"137","url":"https://rr1.googlevideo.com/v1080-avc","ext":"mp4","vcodec":"avc1.640028","acodec":"none","width":1920,"height":1080,"tbr":4300.0,"protocol":"https","http_headers":{"User-Agent":"Mozilla/5.0 Test","Accept-Encoding":"gzip, deflate","Accept-Language":"en-us"}},
        {"format_id":"136","url":"https://rr1.googlevideo.com/v720-avc","ext":"mp4","vcodec":"avc1.4d401f","acodec":"none","width":1280,"height":720,"tbr":2300.0,"protocol":"https"},
        {"format_id":"299","url":"https://rr1.googlevideo.com/v1080-60-avc","ext":"mp4","vcodec":"avc1.64002a","acodec":"none","width":1920,"height":1080,"tbr":7400.0,"protocol":"https"},
        {"format_id":"313","url":"https://rr1.googlevideo.com/v2160-vp9","ext":"webm","vcodec":"vp09.00.51.08","acodec":"none","width":3840,"height":2160,"tbr":15000.0,"protocol":"https"},
        {"format_id":"400","url":"https://rr1.googlevideo.com/v1440-av1","ext":"mp4","vcodec":"av01.0.12M.08","acodec":"none","width":2560,"height":1440,"tbr":9000.0,"protocol":"https"},
        {"format_id":"271","url":"https://rr1.googlevideo.com/v1440-avc","ext":"mp4","vcodec":"avc1.640032","acodec":"none","width":2560,"height":1440,"tbr":9500.0,"protocol":"https"},
        {"format_id":"91","url":"https://manifest.googlevideo.com/hls","ext":"mp4","vcodec":"avc1.4d400c","acodec":"mp4a.40.5","height":144,"protocol":"m3u8_native"},
        {"format_id":"18","url":"https://rr1.googlevideo.com/progressive-360","ext":"mp4","vcodec":"avc1.42001E","acodec":"mp4a.40.2","width":640,"height":360,"tbr":600.0,"protocol":"https"}
        """
        let durationText = duration.map { "\"duration\":\($0)," } ?? ""
        return Data("""
        {"id":"dQw4w9WgXcQ","title":"A sample video",\(durationText)"live_status":"\(liveStatus)","is_live":\(liveStatus == "is_live"),"availability":"\(availability)","http_headers":{"User-Agent":"Mozilla/5.0 Root"},"formats":[\(formats ?? defaultFormats)]}
        """.utf8)
    }

    func testPicksTheBestH264VideoAtOrBelow1080pAndTheBestAACAudio() throws {
        let stream = try CargoYouTubeFormats.select(from: Self.sample(), videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(stream.videoURL.absoluteString, "https://rr1.googlevideo.com/v1080-60-avc")
        XCTAssertEqual(stream.audioURL?.absoluteString, "https://rr1.googlevideo.com/audio-high")
        XCTAssertEqual(stream.height, 1080)
        XCTAssertEqual(stream.title, "A sample video")
        XCTAssertEqual(stream.durationSeconds, 212)
        XCTAssertEqual(stream.videoID, "dQw4w9WgXcQ")
    }

    func testUsesTheHeadersOfTheChosenFormatElseTheRootHeaders() throws {
        let root = try CargoYouTubeFormats.select(from: Self.sample(), videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(root.headers["User-Agent"], "Mozilla/5.0 Root")
        let formats = """
        {"format_id":"140","url":"https://a/audio","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":128.0,"protocol":"https"},
        {"format_id":"137","url":"https://a/video","ext":"mp4","vcodec":"avc1.640028","acodec":"none","height":1080,"tbr":4000.0,"protocol":"https","http_headers":{"User-Agent":"Mozilla/5.0 Test","Accept-Encoding":"gzip"}}
        """
        let own = try CargoYouTubeFormats.select(from: Self.sample(formats: formats), videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(own.headers["User-Agent"], "Mozilla/5.0 Test")
        // ffmpeg does not unpack gzip, so the header text leaves Accept-Encoding out.
        let text = CargoYouTubeSegmenter.headerText(own.headers)
        XCTAssertEqual(text, "User-Agent: Mozilla/5.0 Test\r\n")
    }

    func testFallsBackToTheBestProgressiveMP4() throws {
        let formats = """
        {"format_id":"313","url":"https://a/vp9","ext":"webm","vcodec":"vp09.00.51.08","acodec":"none","height":2160,"protocol":"https"},
        {"format_id":"140","url":"https://a/audio","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":128.0,"protocol":"https"},
        {"format_id":"91","url":"https://a/hls","ext":"mp4","vcodec":"avc1.4d400c","acodec":"mp4a.40.5","height":144,"protocol":"m3u8_native"},
        {"format_id":"18","url":"https://a/p360","ext":"mp4","vcodec":"avc1.42001E","acodec":"mp4a.40.2","height":360,"tbr":600.0,"protocol":"https"},
        {"format_id":"22","url":"https://a/p720","ext":"mp4","vcodec":"avc1.64001F","acodec":"mp4a.40.2","height":720,"tbr":1500.0,"protocol":"https"}
        """
        let stream = try CargoYouTubeFormats.select(from: Self.sample(formats: formats), videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(stream.videoURL.absoluteString, "https://a/p720")
        XCTAssertNil(stream.audioURL)
    }

    func testNoPlayableFormatIsAClearError() {
        let formats = """
        {"format_id":"313","url":"https://a/vp9","ext":"webm","vcodec":"vp09.00.51.08","acodec":"none","height":2160,"protocol":"https"}
        """
        XCTAssertThrowsError(try CargoYouTubeFormats.select(from: Self.sample(formats: formats), videoID: "dQw4w9WgXcQ")) {
            XCTAssertEqual($0 as? CargoYouTubeResolveError, .noFormat)
        }
    }

    func testRefusesLiveUpcomingAndLoginOnlyVideos() {
        for status in ["is_live", "is_upcoming"] {
            XCTAssertThrowsError(try CargoYouTubeFormats.select(from: Self.sample(liveStatus: status), videoID: "dQw4w9WgXcQ")) {
                XCTAssertEqual($0 as? CargoYouTubeResolveError, .live, status)
            }
        }
        for availability in ["needs_auth", "subscriber_only", "premium_only"] {
            XCTAssertThrowsError(try CargoYouTubeFormats.select(from: Self.sample(availability: availability), videoID: "dQw4w9WgXcQ")) {
                XCTAssertEqual($0 as? CargoYouTubeResolveError, .loginRequired, availability)
            }
        }
        XCTAssertThrowsError(try CargoYouTubeFormats.select(from: Self.sample(duration: nil), videoID: "dQw4w9WgXcQ"))
    }

    func testYtDlpErrorTextBecomesAClearError() {
        XCTAssertEqual(
            CargoYouTubeFormats.failure(fromStandardError: "ERROR: [youtube] abc: Join this channel to get access to members-only content"),
            .loginRequired
        )
        XCTAssertEqual(
            CargoYouTubeFormats.failure(fromStandardError: "ERROR: [youtube] abc: Video unavailable"),
            .unavailable("YouTube says this video is not available.")
        )
        let failed = CargoYouTubeFormats.failure(fromStandardError: "line one\nERROR: Unable to extract player response")
        XCTAssertEqual(failed, .failed("ERROR: Unable to extract player response"))
        XCTAssertTrue(failed.localizedDescription.contains("brew upgrade yt-dlp"))
        XCTAssertEqual(
            CargoYouTubeResolveError.toolMissing("ffmpeg").localizedDescription,
            "Play now needs ffmpeg on the resident Mac. Install it with: brew install ffmpeg"
        )
    }

    func testFFmpegReadsBothInputsWithSeekAndHeaders() throws {
        let stream = try CargoYouTubeFormats.select(from: Self.sample(), videoID: "dQw4w9WgXcQ")
        let output = URL(fileURLWithPath: "/tmp/seg_00003.ts")
        let args = CargoYouTubeSegmenter.arguments(stream: stream, start: 12, length: 4, output: output, hardwareEncoder: true)
        let inputs = args.indices.filter { args[$0] == "-i" }
        XCTAssertEqual(inputs.count, 2)
        XCTAssertEqual(args[inputs[0] + 1], "https://rr1.googlevideo.com/v1080-60-avc")
        XCTAssertEqual(args[inputs[1] + 1], "https://rr1.googlevideo.com/audio-high")
        for index in inputs {
            XCTAssertEqual(args[index - 2], "-ss")
            XCTAssertEqual(args[index - 1], "12.000")
            XCTAssertEqual(args[index - 4], "-headers")
        }
        XCTAssertTrue(args.joined(separator: " ").contains("-map 0:v:0 -map 1:a:0"))
        XCTAssertTrue(args.contains("h264_videotoolbox"))
        XCTAssertEqual(args.last, output.path)
        let software = CargoYouTubeSegmenter.arguments(stream: stream, start: 0, length: 4, output: output, hardwareEncoder: false)
        XCTAssertTrue(software.contains("libx264"))
    }

    func testRecognizesAnExpiredURLInFFmpegOutput() {
        XCTAssertTrue(CargoYouTubeSegmenter.isForbidden("[http @ 0x1] HTTP error 403 Forbidden"))
        XCTAssertTrue(CargoYouTubeSegmenter.isForbidden("Server returned 403 Forbidden (access denied)"))
        XCTAssertFalse(CargoYouTubeSegmenter.isForbidden("Connection reset by peer"))
    }

    private actor Counter {
        var resolves = 0
        var attempts: [String] = []
        func resolved() -> Int { resolves += 1; return resolves }
        func attempt(_ url: String) { attempts.append(url) }
    }

    private static func stream(_ videoURL: String) -> CargoYouTubeStream {
        CargoYouTubeStream(
            videoID: "dQw4w9WgXcQ", title: "A sample video", durationSeconds: 40,
            videoURL: URL(string: videoURL)!, audioURL: URL(string: "https://a/audio")!,
            headers: [:], width: 1920, height: 1080
        )
    }

    func testExpiredURLsAreResolvedOnceAndTheSegmentIsTriedAgain() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("YouTubeStreamTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let counter = Counter()
        let store = CargoPlaybackSessionStore(
            mediaEngine: TheaterMediaEngine(cacheRoot: cache),
            youtubeResolver: { _ in
                let count = await counter.resolved()
                return Self.stream("https://a/video-\(count)")
            },
            youtubeToolCheck: {},
            youtubeSegmentMaker: { stream, _, _, output in
                await counter.attempt(stream.videoURL.absoluteString)
                if stream.videoURL.absoluteString.hasSuffix("video-1") { return .forbidden }
                try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: output.path, contents: Data("ts".utf8))
                return .made
            }
        )
        let session = try await store.createYouTube(videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(session.title, "A sample video")
        XCTAssertEqual(session.durationSeconds, 40)
        XCTAssertEqual(session.mode, .hls)
        let found = await store.record(for: session.id)
        let record = try XCTUnwrap(found)
        XCTAssertEqual(record.libraryItemID, "youtube:dQw4w9WgXcQ")
        XCTAssertNotNil(record.youtube)

        let text = await store.hlsPlaylist(for: session.id)
        let playlist = try XCTUnwrap(text)
        XCTAssertTrue(playlist.contains("#EXT-X-ENDLIST"))
        XCTAssertTrue(playlist.contains("seg_00009.ts"))

        let first = await store.hlsFileURL(for: session.id, name: "seg_00000.ts")
        XCTAssertNotNil(first)
        var attempts = await counter.attempts
        XCTAssertEqual(attempts, ["https://a/video-1", "https://a/video-2"])
        let resolves = await counter.resolves
        XCTAssertEqual(resolves, 2)

        // The new URLs stay on the session: the next segment needs no resolve.
        let second = await store.hlsFileURL(for: session.id, name: "seg_00001.ts")
        XCTAssertNotNil(second)
        attempts = await counter.attempts
        XCTAssertEqual(attempts.last, "https://a/video-2")
        let after = await counter.resolves
        XCTAssertEqual(after, 2)

        let beyond = await store.hlsFileURL(for: session.id, name: "seg_00010.ts")
        XCTAssertNil(beyond)
    }

    func testAMissingToolStopsTheSession() async {
        let store = CargoPlaybackSessionStore(
            youtubeResolver: { _ in throw CargoYouTubeResolveError.noFormat },
            youtubeToolCheck: { throw CargoYouTubeResolveError.toolMissing("ffmpeg") }
        )
        do {
            _ = try await store.createYouTube(videoID: "dQw4w9WgXcQ")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? CargoYouTubeResolveError, .toolMissing("ffmpeg"))
        }
    }
}
