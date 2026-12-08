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

    func testSelectsLiveVideoAndAudioPlaylists() throws {
        let formats = """
        {"format_id":"233","url":"https://m/a48","ext":"mp4","vcodec":"none","protocol":"m3u8_native"},
        {"format_id":"234","url":"https://m/a128","ext":"mp4","vcodec":"none","protocol":"m3u8_native"},
        {"format_id":"230","url":"https://m/v360","ext":"mp4","vcodec":"avc1.4D401E","acodec":"none","width":640,"height":360,"tbr":962.0,"protocol":"m3u8_native"},
        {"format_id":"311","url":"https://m/v720","ext":"mp4","vcodec":"avc1.4D4020","acodec":"none","width":1280,"height":720,"tbr":2922.0,"protocol":"m3u8_native"}
        """
        let stream = try CargoYouTubeFormats.select(
            from: Self.sample(liveStatus: "is_live", duration: nil, formats: formats), videoID: "dQw4w9WgXcQ"
        )
        XCTAssertTrue(stream.isLive)
        XCTAssertEqual(stream.videoURL.absoluteString, "https://m/v720")
        XCTAssertEqual(stream.audioURL?.absoluteString, "https://m/a128")
        XCTAssertEqual(stream.height, 720)
        XCTAssertEqual(stream.bitsPerSecond, 2_922_000)
    }

    func testLivePlaylistRewriteKeepsStableNames() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:100
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:2.0,
        https://m.example/seg/100
        #EXTINF:2.0,
        seg/101
        """
        let base = URL(string: "https://m.example/pl/video.m3u8")!
        let result = CargoYouTubeLive.rewrite(playlist, base: base, track: "v", sessionID: "S1")
        XCTAssertTrue(result.text.contains("URI=\"/v1/playback/stream/live-v-init.mp4?session=S1\""))
        XCTAssertTrue(result.text.contains("/v1/playback/stream/live-v-100.seg?session=S1"))
        XCTAssertTrue(result.text.contains("/v1/playback/stream/live-v-101.seg?session=S1"))
        XCTAssertEqual(result.segments["live-v-100.seg"]?.absoluteString, "https://m.example/seg/100")
        XCTAssertEqual(result.segments["live-v-101.seg"]?.absoluteString, "https://m.example/pl/seg/101")
        XCTAssertEqual(result.segments["live-v-init.mp4"]?.absoluteString, "https://m.example/pl/init.mp4")
        XCTAssertEqual(CargoYouTubeLive.track(ofSegmentName: "live-a-7.seg"), "a")
        XCTAssertNil(CargoYouTubeLive.track(ofSegmentName: "../x"))
    }

    func testLiveSessionServesProxiedPlaylistAndRefreshesOn403() async throws {
        let stale = CargoYouTubeStream(
            videoID: "dQw4w9WgXcQ", title: "Live", durationSeconds: 0, videoURL: URL(string: "https://m/old/v")!,
            audioURL: URL(string: "https://m/old/a")!, headers: [:], width: 1280, height: 720, isLive: true
        )
        let fresh = CargoYouTubeStream(
            videoID: "dQw4w9WgXcQ", title: "Live", durationSeconds: 0, videoURL: URL(string: "https://m/new/v")!,
            audioURL: URL(string: "https://m/new/a")!, headers: [:], width: 1280, height: 720, isLive: true
        )
        let resolves = LiveCounter()
        let store = CargoPlaybackSessionStore(
            youtubeResolver: { _ in resolves.next() == 0 ? stale : fresh },
            youtubeToolCheck: {},
            liveFetch: { url, _ in
                if url.absoluteString.contains("/old/") { return CargoYouTubeLiveResponse(data: Data(), status: 403, contentType: nil) }
                if url.path.hasSuffix("/v") {
                    let text = "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:5\n#EXTINF:2.0,\nhttps://m/new/s5\n"
                    return CargoYouTubeLiveResponse(data: Data(text.utf8), status: 200, contentType: nil)
                }
                return CargoYouTubeLiveResponse(data: Data([1, 2, 3]), status: 200, contentType: "video/mp4")
            }
        )
        let session = try await store.createYouTube(videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(session.isLive, true)
        XCTAssertNil(session.durationSeconds)
        let masterText = await store.liveMasterPlaylist(for: session.id)
        let master = try XCTUnwrap(masterText)
        XCTAssertTrue(master.contains("live-v.m3u8"))
        XCTAssertTrue(master.contains("live-a.m3u8"))
        let playlistText = await store.livePlaylist(for: session.id, track: "v")
        let playlist = try XCTUnwrap(playlistText)
        XCTAssertTrue(playlist.contains("live-v-5.seg"))
        XCTAssertEqual(resolves.value, 2)
        let segment = await store.liveSegment(for: session.id, name: "live-v-5.seg")
        XCTAssertEqual(segment?.data, Data([1, 2, 3]))
        XCTAssertEqual(segment?.contentType, "video/mp4")
        let missing = await store.liveSegment(for: session.id, name: "live-v-99.seg")
        XCTAssertNil(missing)
    }

    /// The HLS formats of a normal video, hand made from the `yt-dlp -J` answer of a real trailer.
    private static let relayFormats = """
    {"format_id":"233","url":"https://m/a48","ext":"mp4","vcodec":"none","protocol":"m3u8_native"},
    {"format_id":"234","url":"https://m/a128","ext":"mp4","vcodec":"none","protocol":"m3u8_native"},
    {"format_id":"232","url":"https://m/v720","ext":"mp4","vcodec":"avc1.64001F","acodec":"none","width":1280,"height":720,"tbr":2486.9,"protocol":"m3u8_native"},
    {"format_id":"270","url":"https://m/v1080","ext":"mp4","vcodec":"avc1.640028","acodec":"none","width":1920,"height":1080,"tbr":4394.2,"protocol":"m3u8_native"},
    {"format_id":"614","url":"https://m/v1080-vp9","ext":"mp4","vcodec":"vp09.00.40.08","acodec":"none","width":1920,"height":1080,"tbr":2076.2,"protocol":"m3u8_native"},
    {"format_id":"140","url":"https://a/audio","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":129.5,"tbr":129.5,"protocol":"https"},
    {"format_id":"137","url":"https://a/v1080","ext":"mp4","vcodec":"avc1.640028","acodec":"none","width":1920,"height":1080,"tbr":4300.0,"protocol":"https"}
    """

    func testAVideoWithYouTubeHLSGetsTheRelayWithTheSegmenterAsFallback() throws {
        let stream = try CargoYouTubeFormats.select(from: Self.sample(formats: Self.relayFormats), videoID: "dQw4w9WgXcQ")
        XCTAssertTrue(stream.isRelay)
        XCTAssertTrue(stream.isHLSProxy)
        XCTAssertFalse(stream.isLive)
        XCTAssertEqual(stream.videoURL.absoluteString, "https://m/v1080")
        XCTAssertEqual(stream.audioURL?.absoluteString, "https://m/a128")
        XCTAssertEqual(stream.durationSeconds, 212)
        XCTAssertEqual(stream.height, 1080)
        XCTAssertEqual(stream.bitsPerSecond, 4_394_200)

        let segmented = try XCTUnwrap(stream.segmented())
        XCTAssertFalse(segmented.isRelay)
        XCTAssertFalse(segmented.isHLSProxy)
        XCTAssertEqual(segmented.videoURL.absoluteString, "https://a/v1080")
        XCTAssertEqual(segmented.audioURL?.absoluteString, "https://a/audio")
        XCTAssertEqual(segmented.durationSeconds, 212)
    }

    func testAMuxedHLSFormatAloneKeepsTheSegmenter() throws {
        // The default sample has only a muxed 144p HLS format: no relay.
        let stream = try CargoYouTubeFormats.select(from: Self.sample(), videoID: "dQw4w9WgXcQ")
        XCTAssertFalse(stream.isRelay)
        XCTAssertNil(stream.segmentedFallback)
    }

    func testARelayWithNoProgressiveFormatHasNoFallback() throws {
        let formats = """
        {"format_id":"234","url":"https://m/a128","ext":"mp4","vcodec":"none","protocol":"m3u8_native"},
        {"format_id":"270","url":"https://m/v1080","ext":"mp4","vcodec":"avc1.640028","acodec":"none","width":1920,"height":1080,"tbr":4394.2,"protocol":"m3u8_native"}
        """
        let stream = try CargoYouTubeFormats.select(from: Self.sample(formats: formats), videoID: "dQw4w9WgXcQ")
        XCTAssertTrue(stream.isRelay)
        XCTAssertNil(stream.segmented())
    }

    func testAFinishedPlaylistIsComplete() {
        let base = URL(string: "https://m.example/pl/video.m3u8")!
        let vod = "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:5.005,\nhttps://m.example/s0\n#EXT-X-ENDLIST\n"
        let finished = CargoYouTubeLive.rewrite(vod, base: base, track: "v", sessionID: "S1")
        XCTAssertTrue(finished.isComplete)
        XCTAssertTrue(finished.text.contains("#EXT-X-ENDLIST"))
        XCTAssertEqual(finished.segments["live-v-0.seg"]?.absoluteString, "https://m.example/s0")
        let live = CargoYouTubeLive.rewrite("#EXTM3U\n#EXTINF:2.0,\ns1\n", base: base, track: "v", sessionID: "S1")
        XCTAssertFalse(live.isComplete)
    }

    func testSegmentContentTypeReplacesOctetStream() {
        XCTAssertEqual(CargoYouTubeLive.segmentContentType(name: "live-v-3.seg", upstream: "application/octet-stream"), "video/mp2t")
        XCTAssertEqual(CargoYouTubeLive.segmentContentType(name: "live-a-3.seg", upstream: "application/octet-stream"), "audio/aac")
        XCTAssertEqual(CargoYouTubeLive.segmentContentType(name: "live-v-init.mp4", upstream: nil), "video/mp4")
        XCTAssertEqual(CargoYouTubeLive.segmentContentType(name: "live-v-3.seg", upstream: "video/mp4"), "video/mp4")
    }

    func testRelaySessionKeepsTheLengthAndEverySegmentName() async throws {
        let stream = try CargoYouTubeFormats.select(from: Self.sample(formats: Self.relayFormats), videoID: "dQw4w9WgXcQ")
        let store = CargoPlaybackSessionStore(
            youtubeResolver: { _ in stream },
            youtubeToolCheck: {},
            youtubeSegmentMaker: { _, _, _, _ in
                XCTFail("the relay runs no ffmpeg")
                return .failed
            },
            liveFetch: { url, _ in
                if url.host == "m" {
                    var lines = ["#EXTM3U", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-TARGETDURATION:6"]
                    for index in 0..<700 { lines += ["#EXTINF:5.005,", "https://g/\(url.path.dropFirst())/s\(index)"] }
                    lines.append("#EXT-X-ENDLIST")
                    return CargoYouTubeLiveResponse(data: Data(lines.joined(separator: "\n").utf8), status: 200, contentType: nil)
                }
                return CargoYouTubeLiveResponse(data: Data([7]), status: 200, contentType: "application/octet-stream")
            }
        )
        let session = try await store.createYouTube(videoID: "dQw4w9WgXcQ")
        XCTAssertEqual(session.durationSeconds, 212)
        XCTAssertNotEqual(session.isLive, true)
        let found = await store.record(for: session.id)
        let record = try XCTUnwrap(found)
        XCTAssertEqual(record.youtube?.isRelay, true)
        XCTAssertNil(record.hlsPlan)
        let masterText = await store.liveMasterPlaylist(for: session.id)
        let master = try XCTUnwrap(masterText)
        XCTAssertTrue(master.contains("BANDWIDTH=4394200"))
        XCTAssertTrue(master.contains("live-a.m3u8"))
        let video = await store.livePlaylist(for: session.id, track: "v")
        XCTAssertTrue(try XCTUnwrap(video).contains("#EXT-X-ENDLIST"))
        _ = await store.livePlaylist(for: session.id, track: "a")
        // More names than the live limit: the first segment still answers after both playlists.
        let first = await store.liveSegment(for: session.id, name: "live-v-0.seg")
        XCTAssertEqual(first?.data, Data([7]))
        XCTAssertEqual(first?.contentType, "video/mp2t")
        let audio = await store.liveSegment(for: session.id, name: "live-a-699.seg")
        XCTAssertEqual(audio?.contentType, "audio/aac")
    }

    func testARelayThatDoesNotAnswerFallsBackToTheSegmenter() async throws {
        let stream = try CargoYouTubeFormats.select(from: Self.sample(formats: Self.relayFormats), videoID: "dQw4w9WgXcQ")
        let store = CargoPlaybackSessionStore(
            youtubeResolver: { _ in stream },
            youtubeToolCheck: {},
            liveFetch: { _, _ in CargoYouTubeLiveResponse(data: Data(), status: 403, contentType: nil) }
        )
        let session = try await store.createYouTube(videoID: "dQw4w9WgXcQ")
        let found = await store.record(for: session.id)
        let record = try XCTUnwrap(found)
        XCTAssertEqual(record.youtube?.isRelay, false)
        XCTAssertEqual(record.youtube?.videoURL.absoluteString, "https://a/v1080")
        XCTAssertNotNil(record.hlsPlan)
        let text = await store.hlsPlaylist(for: session.id)
        XCTAssertTrue(try XCTUnwrap(text).contains("seg_00000.ts"))
    }

    func testRefusesUpcomingAndLoginOnlyVideos() {
        for status in ["is_upcoming"] {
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
            XCTAssertEqual(args[index - 4], "-ss")
            XCTAssertEqual(args[index - 3], "12.000")
            XCTAssertEqual(args[index - 2], "-t")
            XCTAssertEqual(args[index - 1], "4.000")
            XCTAssertEqual(args[index - 6], "-headers")
        }
        let line = args.joined(separator: " ")
        XCTAssertTrue(line.contains("-c:a copy -copypriorss:a 0"))
        XCTAssertFalse(line.contains("-c:a aac"))
        XCTAssertTrue(line.contains("-avoid_negative_ts disabled"))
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

    private final class LiveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        func next() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count - 1 }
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
