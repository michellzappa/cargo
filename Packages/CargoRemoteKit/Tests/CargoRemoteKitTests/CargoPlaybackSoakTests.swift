import XCTest
@testable import CargoRemoteKit

final class CargoPlaybackSoakTests: XCTestCase {
    private typealias Soak = CargoPlaybackSoak

    func testClientsSendTheirDecoderLists() {
        XCTAssertEqual(Soak.Client.appletv.capabilities, .appleDevice)
        XCTAssertEqual(Soak.Client.iphone.capabilities, .appleDevice)
        XCTAssertNil(Soak.Client.legacy.capabilities)
        XCTAssertFalse(Soak.Client.legacy.sampleModes.contains("vod-hls-fmp4"))
        XCTAssertEqual(Soak.Client.appletv.sampleModes.count, 5)
    }

    func testModeNamesMatchThePlannerAndTheStreamPlanLine() {
        XCTAssertEqual(Soak.modeName(.copyTS), "vod-hls")
        XCTAssertEqual(Soak.modeName(.copyFMP4), "vod-hls-fmp4")
        XCTAssertEqual(Soak.modeName(.copyDolbyVision), "vod-hls-dovi")
        XCTAssertEqual(Soak.modeName(fromPlan: "vod-hls-fmp4 | mkv hevc hvc1 10-bit / aac 6ch | client decodes hevc"), "vod-hls-fmp4")
        XCTAssertEqual(Soak.modeName(fromPlan: "direct | mp4 h264 / aac 2ch | client decodes none"), "direct")
        XCTAssertNil(Soak.modeName(fromPlan: "something else"))
    }

    func testPickTakesTheFirstTitleOfEachModeInModeOrder() {
        let candidates = [
            Soak.Candidate(libraryItemID: "a", title: "A", mode: "transcode"),
            Soak.Candidate(libraryItemID: "b", title: "B", mode: "vod-hls"),
            Soak.Candidate(libraryItemID: "c", title: "C", mode: "vod-hls"),
            Soak.Candidate(libraryItemID: "d", title: "D", mode: "direct")
        ]
        let modes = Soak.Client.legacy.sampleModes
        XCTAssertEqual(Soak.pick(candidates, modes: modes).map(\.libraryItemID), ["d", "b", "a"])
        XCTAssertTrue(Soak.covers(candidates, modes: modes))
        XCTAssertFalse(Soak.covers(candidates, modes: Soak.Client.appletv.sampleModes))
    }

    func testPlaylistReadsMasterAndMediaPlaylists() {
        let master = Soak.Playlist.parse("""
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-STREAM-INF:BANDWIDTH=8000000,CODECS="hvc1.2.4.L150.90"
        /v1/playback/stream/playlist.m3u8?session=s
        """)
        XCTAssertEqual(master.variants, ["/v1/playback/stream/playlist.m3u8?session=s"])
        XCTAssertTrue(master.segments.isEmpty)

        let media = Soak.Playlist.parse("""
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="/v1/playback/stream/init.mp4?session=s"
        #EXTINF:6.006,
        /v1/playback/stream/seg_00000.m4s?session=s
        #EXTINF:4.5,
        /v1/playback/stream/seg_00001.m4s?session=s
        #EXT-X-ENDLIST
        """)
        XCTAssertEqual(media.initURI, "/v1/playback/stream/init.mp4?session=s")
        XCTAssertEqual(media.segments.count, 2)
        XCTAssertEqual(media.totalSeconds, 10.506, accuracy: 0.0001)
        XCTAssertEqual(media.segmentIndex(at: 7), 1)
        XCTAssertEqual(media.segmentIndex(at: 99), 1)
    }

    private func playlist(segments: Int, length: Double = 6) -> Soak.Playlist {
        var playlist = Soak.Playlist()
        playlist.initURI = "init.mp4"
        playlist.segments = (0..<segments).map { .init(uri: String(format: "seg_%05d.m4s", $0), duration: length) }
        return playlist
    }

    func testHLSScheduleLoadsStartThenPlaybackSpeedThenSeeks() {
        let steps = Soak.hlsSteps(playlist(segments: 100), pacedSeconds: 30)
        let start = steps.filter { $0.phase == .start }.map(\.path)
        XCTAssertEqual(start, ["init.mp4", "seg_00000.m4s", "seg_00001.m4s", "seg_00002.m4s"])
        let paced = steps.filter { $0.phase == .paced }
        // 30 s at 6 s per segment: five segments, one every 6 s.
        XCTAssertEqual(paced.map(\.path), (3...7).map { String(format: "seg_%05d.m4s", $0) })
        XCTAssertEqual(paced.map(\.at), [0, 6, 12, 18, 24])
        XCTAssertEqual(steps.filter { $0.phase == .seek25 }.map(\.path), ["seg_00025.m4s", "seg_00026.m4s", "seg_00027.m4s"])
        XCTAssertEqual(steps.filter { $0.phase == .seek50 }.first?.path, "seg_00050.m4s")
        XCTAssertEqual(steps.filter { $0.phase == .seek90 }.first?.path, "seg_00090.m4s")
    }

    func testHLSScheduleOfAShortFileStaysInsideTheFile() {
        let steps = Soak.hlsSteps(playlist(segments: 2), pacedSeconds: 30)
        XCTAssertTrue(steps.filter { $0.phase == .paced }.isEmpty)
        XCTAssertEqual(steps.filter { $0.phase == .seek90 }.map(\.path), ["seg_00001.m4s"])
    }

    func testDirectScheduleReadsTwoBytesThenPiecesAtTheBitRate() {
        // 6 GB over 7200 s is 5 MB for 6 s of media.
        let size: Int64 = 6_000_000_000
        let steps = Soak.directSteps(path: "media.mp4", fileSize: size, durationSeconds: 7200, pacedSeconds: 12)
        let piece: Int64 = 5_000_000
        XCTAssertEqual(steps.first?.range, 0...1)
        XCTAssertEqual(steps.filter { $0.phase == .start }.count, 4)
        XCTAssertEqual(steps[1].range, 0...(piece - 1))
        XCTAssertEqual(steps.filter { $0.phase == .paced }.map(\.at), [0, 6])
        XCTAssertEqual(steps.filter { $0.phase == .seek50 }.first?.range?.lowerBound, 3_000_000_000)
        XCTAssertTrue(steps.allSatisfy { ($0.range?.upperBound ?? 0) < size })
        XCTAssertEqual(Soak.pieceBytes(fileSize: 100, durationSeconds: 60), 1_048_576)
        XCTAssertEqual(Soak.pieceBytes(fileSize: 100_000_000_000, durationSeconds: 60), 16 * 1_048_576)
    }

    private func fetch(
        _ phase: Soak.Phase, _ resource: String, first: Double? = 0.1, last: Double? = 0.2, status: Int? = 200
    ) -> Soak.Fetch {
        Soak.Fetch(phase: phase, resource: resource, status: status, bytes: 1, firstByteSeconds: first, lastByteSeconds: last)
    }

    func testSummaryMeasuresStartSeeksAndFlagsSlowRequests() {
        let fetches = [
            fetch(.open, "sessions", first: 3, last: 3),
            fetch(.start, "master.m3u8", last: 0.1),
            fetch(.start, "playlist.m3u8", last: 0.1),
            fetch(.start, "init.mp4", last: 0.3),
            fetch(.start, "seg_00000.m4s", last: 1.5),
            fetch(.start, "seg_00001.m4s", last: 2.5),
            fetch(.paced, "seg_00002.m4s", last: 0.5),
            fetch(.seek25, "seg_00025.m4s", last: 1.0),
            fetch(.seek50, "seg_00050.m4s", first: 5, last: 5.5),
            fetch(.seek90, "seg_00090.m4s", status: 404)
        ]
        let summary = Soak.summarize(fetches)
        XCTAssertEqual(summary.requests, 9)
        XCTAssertEqual(summary.openSeconds, 3)
        // The open call (3 s) does not count against the media limits.
        XCTAssertEqual(summary.startSeconds ?? -1, 5, accuracy: 0.0001)
        XCTAssertEqual(summary.seekSeconds, ["seek-25": 1, "seek-50": 5.5])
        XCTAssertEqual(summary.slow, 2)
        XCTAssertEqual(summary.overTimeout, 1)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(summary.verdict, .failing)
        XCTAssertEqual(summary.slowest.map(\.resource), ["seg_00050.m4s", "seg_00001.m4s", "seg_00000.m4s"])
        XCTAssertEqual(summary.lastByteMax, 5.5)
    }

    func testSummaryOfACleanDirectSessionIsOK() {
        let fetches = [
            fetch(.open, "sessions", last: 0.2),
            fetch(.start, "bytes 0-1", last: 0.01),
            fetch(.start, "bytes 0-999", last: 0.3),
            fetch(.seek25, "bytes 1000-1999", last: 0.4)
        ]
        let summary = Soak.summarize(fetches)
        XCTAssertEqual(summary.startSeconds ?? -1, 0.51, accuracy: 0.0001)
        XCTAssertEqual(summary.verdict, .ok)
        XCTAssertEqual(summary.slow, 0)
    }

    func testRequestWithNoAnswerIsPastThePlayerLimit() {
        let lost = fetch(.paced, "seg_00004.ts", first: nil, last: nil, status: nil)
        XCTAssertTrue(lost.failed)
        XCTAssertTrue(lost.isOverTimeout)
        XCTAssertFalse(lost.isSlow)
        XCTAssertFalse(fetch(.open, "sessions", first: 9, last: 9).isOverTimeout)
    }

    func testResourceNameDropsTheSessionQuery() {
        XCTAssertEqual(Soak.resourceName(path: "/v1/playback/stream/seg_00001.ts?session=abc", range: nil), "seg_00001.ts")
        XCTAssertEqual(Soak.resourceName(path: "/v1/playback/stream/media.mp4?session=abc", range: 0...1), "bytes 0-1")
    }

    func testARejectionByThePlayerMakesACleanTitleFailing() {
        let item = Soak.ItemResult(
            libraryItemID: "show:x", title: "The Bear", plannedMode: nil, mode: "vod-hls-fmp4", durationSeconds: 1800,
            fetches: [fetch(.open, "sessions", last: 0.4), fetch(.start, "seg_00000.m4s", last: 0.5)],
            stopped: nil, player: .init(passed: false, reason: "CoreMediaErrorDomain -12862", startSeconds: nil)
        )
        XCTAssertEqual(item.summary.verdict, .failing)
        XCTAssertTrue(Soak.line(item).hasSuffix("player failed: CoreMediaErrorDomain -12862"))
    }

    func testOnlyAnHDRMasterHasAMediaPlaylistToFallBackTo() {
        let tail = "\n/v1/playback/stream/playlist.m3u8?session=a\n"
        XCTAssertEqual(
            Soak.hdrVariant(master: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,VIDEO-RANGE=PQ" + tail),
            "/v1/playback/stream/playlist.m3u8?session=a"
        )
        XCTAssertNil(Soak.hdrVariant(master: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,VIDEO-RANGE=SDR" + tail))
    }

    func testLineNamesModeTitleVerdictAndNumbers() {
        let item = Soak.ItemResult(
            libraryItemID: "movie:x", title: "Lady Bird (2017)", plannedMode: "vod-hls", mode: "vod-hls",
            durationSeconds: 5640,
            fetches: [
                fetch(.open, "sessions", last: 0.4),
                fetch(.start, "seg_00000.ts", last: 0.5),
                fetch(.seek25, "seg_00010.ts", last: 2.5)
            ],
            stopped: nil
        )
        let line = Soak.line(item)
        XCTAssertEqual(
            line,
            "vod-hls · Lady Bird (2017): slow. open 0.40 s, start 0.90 s, seeks 2.50/?/? s, 2 requests, last byte p95 2.50 s, max 2.50 s, 1 over 2 s"
        )
        XCTAssertFalse(line.contains("\u{2014}"))
    }
}
