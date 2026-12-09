import XCTest
@testable import CargoRemoteKit

final class CargoSeekPreviewsTests: XCTestCase {
    private enum Kind { case sdt, pat, pmt, videoStart, video }

    /// One 188-byte packet in the layout ffmpeg's mpegts muxer writes.
    private func packet(_ kind: Kind) -> [UInt8] {
        var bytes = [UInt8](repeating: 0xFF, count: 188)
        bytes[0] = 0x47
        let pid: Int
        var unitStart = true
        switch kind {
        case .sdt: pid = 0x11
        case .pat: pid = 0
        case .pmt: pid = 0x1000
        case .videoStart: pid = 0x100
        case .video: pid = 0x100; unitStart = false
        }
        bytes[1] = UInt8((pid >> 8) & 0x1F) | (unitStart ? 0x40 : 0)
        bytes[2] = UInt8(pid & 0xFF)
        bytes[3] = 0x10
        if kind == .videoStart {
            bytes[4] = 0; bytes[5] = 0; bytes[6] = 1; bytes[7] = 0xE0
        } else if kind != .video {
            // A table: pointer field, then the table ID. Never 00 00 01.
            bytes[4] = 0; bytes[5] = kind == .pat ? 0 : 0x02
        }
        return bytes
    }

    private func stream(_ kinds: [Kind]) -> Data {
        Data(kinds.flatMap(packet))
    }

    func testEachFrameStartsWithTheTablesAfterTheFrameBefore() throws {
        let data = stream([
            .sdt, .pat, .pmt, .videoStart, .video, .video,
            .sdt, .pat, .pmt, .videoStart, .video,
            .sdt, .pat, .pmt, .videoStart
        ])
        let frames = try XCTUnwrap(CargoSeekPreviewPlan.frameRanges(in: data))
        XCTAssertEqual(frames, [
            CargoSeekPreviewFrame(offset: 0, length: 6 * 188),
            CargoSeekPreviewFrame(offset: 6 * 188, length: 5 * 188),
            CargoSeekPreviewFrame(offset: 11 * 188, length: 4 * 188)
        ])
        // The ranges cover the whole file, with no gap.
        XCTAssertEqual(frames.reduce(0) { $0 + $1.length }, data.count)
    }

    func testAFrameWithNoTablesStartsAtItsOwnPacket() throws {
        let data = stream([.pat, .pmt, .videoStart, .video, .videoStart, .video])
        let frames = try XCTUnwrap(CargoSeekPreviewPlan.frameRanges(in: data))
        XCTAssertEqual(frames.map(\.offset), [0, 4 * 188])
        XCTAssertEqual(frames.map(\.length), [4 * 188, 2 * 188])
    }

    func testBrokenDataHasNoRanges() {
        XCTAssertNil(CargoSeekPreviewPlan.frameRanges(in: Data()))
        XCTAssertNil(CargoSeekPreviewPlan.frameRanges(in: Data(repeating: 0x47, count: 100)))
        var broken = [UInt8](stream([.pat, .videoStart]))
        broken[188] = 0
        XCTAssertNil(CargoSeekPreviewPlan.frameRanges(in: Data(broken)))
        XCTAssertNil(CargoSeekPreviewPlan.frameRanges(in: stream([.sdt, .pat, .pmt])))
    }

    func testHeightKeepsTheAspectOnAnEvenNumber() {
        XCTAssertEqual(CargoSeekPreviewPlan.height(sourceWidth: 1920, sourceHeight: 1080), 180)
        XCTAssertEqual(CargoSeekPreviewPlan.height(sourceWidth: 3840, sourceHeight: 1600), 134)
        XCTAssertEqual(CargoSeekPreviewPlan.height(sourceWidth: 720, sourceHeight: 576), 256)
        XCTAssertEqual(CargoSeekPreviewPlan.height(sourceWidth: nil, sourceHeight: 1080), 180)
        XCTAssertEqual(CargoSeekPreviewPlan.height(sourceWidth: 0, sourceHeight: 0), 180)
    }

    func testFFmpegMakesKeyFramesEveryTenSecondsOnTheStreamClock() {
        let args = CargoSeekPreviewPlan.ffmpegArguments(
            source: "/lib/a.mkv", output: "/cache/x/previews.ts.part", height: 180, timestampOffsetSeconds: 1
        )
        // The skip goes before -i: it is an input option.
        XCTAssertLessThan(args.firstIndex(of: "-skip_frame")!, args.firstIndex(of: "-i")!)
        XCTAssertTrue(args.contains("fps=1/10,scale=320:180,format=yuv420p"))
        XCTAssertEqual(args[args.firstIndex(of: "-g")! + 1], "1")
        XCTAssertEqual(args[args.firstIndex(of: "-output_ts_offset")! + 1], "1.000000")
        XCTAssertEqual(args[args.firstIndex(of: "-f")! + 1], "mpegts")
        XCTAssertEqual(args.last, "/cache/x/previews.ts.part")
        XCTAssertTrue(args.contains("-an"))
    }

    private let index = CargoSeekPreviewIndex(
        interval: 10, durationSeconds: 25, width: 320, height: 180,
        frames: [
            CargoSeekPreviewFrame(offset: 0, length: 4324),
            CargoSeekPreviewFrame(offset: 4324, length: 5076),
            CargoSeekPreviewFrame(offset: 9400, length: 3000)
        ]
    )

    func testPlaylistListsEveryFrameWithItsByteRange() {
        let text = CargoSeekPreviewPlan.playlist(index, mediaURI: "/v1/playback/stream/previews.ts?session=abc")
        XCTAssertEqual(text, """
        #EXTM3U
        #EXT-X-VERSION:4
        #EXT-X-TARGETDURATION:10
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-I-FRAMES-ONLY
        #EXTINF:10.000,
        #EXT-X-BYTERANGE:4324@0
        /v1/playback/stream/previews.ts?session=abc
        #EXTINF:10.000,
        #EXT-X-BYTERANGE:5076@4324
        /v1/playback/stream/previews.ts?session=abc
        #EXTINF:5.000,
        #EXT-X-BYTERANGE:3000@9400
        /v1/playback/stream/previews.ts?session=abc
        #EXT-X-ENDLIST

        """)
    }

    func testTheLastFrameLastsToTheEnd() {
        let long = CargoSeekPreviewIndex(
            interval: 10, durationSeconds: 34.5, width: 320, height: 180,
            frames: [CargoSeekPreviewFrame(offset: 0, length: 1), CargoSeekPreviewFrame(offset: 1, length: 1)]
        )
        XCTAssertEqual(CargoSeekPreviewPlan.frameDuration(long, at: 0), 10)
        XCTAssertEqual(CargoSeekPreviewPlan.frameDuration(long, at: 1), 24.5)
        XCTAssertEqual(CargoSeekPreviewPlan.targetDuration(long), 25)
        // A short source never gives a zero or negative length.
        let short = CargoSeekPreviewIndex(
            interval: 10, durationSeconds: 9, width: 320, height: 180,
            frames: [CargoSeekPreviewFrame(offset: 0, length: 1), CargoSeekPreviewFrame(offset: 1, length: 1)]
        )
        XCTAssertEqual(CargoSeekPreviewPlan.frameDuration(short, at: 1), 0.1)
    }

    func testMasterPlaylistLineNamesTheIFramePlaylist() {
        XCTAssertEqual(
            CargoSeekPreviewPlan.streamInfLine(index, uri: "/v1/playback/stream/previews.m3u8?session=abc"),
            "#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=4061,AVERAGE-BANDWIDTH=3968,RESOLUTION=320x180,"
                + "CODECS=\"avc1.4d401e\",URI=\"/v1/playback/stream/previews.m3u8?session=abc\""
        )
    }

    func testStatusAndResultRoundTrip() throws {
        let status = CargoSeekPreviewStatus(phase: .waiting, queued: ["Movies/A (2001)/A.mkv"], made: 2)
        let decoded = try JSONDecoder().decode(CargoSeekPreviewStatus.self, from: JSONEncoder().encode(status))
        XCTAssertEqual(decoded, status)
        let result = CargoSeekPreviewResult(state: .queued, path: "Movies/A (2001)/A.mkv")
        XCTAssertEqual(try JSONDecoder().decode(CargoSeekPreviewResult.self, from: JSONEncoder().encode(result)), result)
    }
}
