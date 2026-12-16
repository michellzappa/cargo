import XCTest
@testable import Cargo

final class CargoVODHLSTests: XCTestCase {
    private func keyframes(_ times: [Double]) -> [CargoVODKeyframe] {
        times.enumerated().map { CargoVODKeyframe(pts: $0.element, packet: $0.offset * 100) }
    }

    func testSegmentsSumToTotalDuration() {
        let times = stride(from: 0.0, to: 100.0, by: 4.8).map { $0 }
        let segments = CargoVODPlanner.segments(keyframes: keyframes(times), totalDuration: 101.5)
        XCTAssertEqual(segments.map(\.length).reduce(0, +), 101.5, accuracy: 0.000_001)
        XCTAssertEqual(segments.first?.start, 0)
        for (a, b) in zip(segments, segments.dropFirst()) {
            XCTAssertEqual(a.start + a.length, b.start, accuracy: 0.000_001)
        }
    }

    func testSegmentLengthsStayNearTarget() {
        let times = stride(from: 0.0, to: 200.0, by: 4.1).map { $0 }
        let segments = CargoVODPlanner.segments(keyframes: keyframes(times), totalDuration: 205)
        for segment in segments.dropLast() {
            XCTAssertGreaterThanOrEqual(segment.length, 2)
            XCTAssertLessThanOrEqual(segment.length, 6 + 4.1 / 2 + 0.001)
        }
    }

    func testLongGopsGiveLongSegments() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 20, 40]), totalDuration: 60)
        XCTAssertEqual(segments.map(\.length), [20, 20, 20])
    }

    func testCutPicksKeyframeNearestToTarget() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 4, 9, 13]), totalDuration: 20)
        XCTAssertEqual(segments.map(\.seekTime), [0, 4, 9])
    }

    func testShortLastSegmentJoinsThePreviousOne() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6, 12, 18]), totalDuration: 19)
        XCTAssertEqual(segments.map(\.length), [6, 6, 7])
        XCTAssertNil(segments.last?.packetCount)
    }

    func testLastSegmentOfTwoSecondsStays() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6, 12]), totalDuration: 14)
        XCTAssertEqual(segments.map(\.length), [6, 6, 2])
    }

    func testFirstKeyframeAfterZeroStillStartsPlaylistAtZero() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0.5, 7, 13.5]), totalDuration: 20)
        XCTAssertEqual(segments[0].start, 0)
        XCTAssertEqual(segments[0].seekTime, 0.5)
        XCTAssertEqual(segments[0].length, 7)
        XCTAssertEqual(segments[0].mediaLength, 6.5)
        XCTAssertEqual(segments.map(\.length).reduce(0, +), 20, accuracy: 0.000_001)
    }

    func testPacketCountsFollowKeyframePackets() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13]), totalDuration: 20)
        XCTAssertEqual(segments.map(\.packetCount), [100, 100, nil])
    }

    func testNoKeyframesGivesNoSegments() {
        XCTAssertTrue(CargoVODPlanner.segments(keyframes: [], totalDuration: 60).isEmpty)
        XCTAssertTrue(CargoVODPlanner.segments(keyframes: keyframes([0]), totalDuration: 0).isEmpty)
    }

    func testBadKeyframesAreDropped() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 7, 5, 99999]), totalDuration: 20)
        XCTAssertEqual(segments.map(\.seekTime), [0, 7])
    }

    func testPlaylistTextFromKeyframePlan() throws {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13]), totalDuration: 20)
        let plan = try XCTUnwrap(CargoHLSPlan(duration: 20, keyframeSegments: segments))
        XCTAssertTrue(plan.isKeyframeLayout)
        XCTAssertEqual(plan.count, 3)
        let text = plan.playlist { $0 }
        XCTAssertTrue(text.contains("#EXT-X-PLAYLIST-TYPE:VOD"))
        XCTAssertTrue(text.contains("#EXT-X-TARGETDURATION:7"))
        XCTAssertTrue(text.contains("#EXTINF:6.500,\nseg_00000.ts"))
        XCTAssertTrue(text.contains("#EXTINF:7.000,\nseg_00002.ts"))
        XCTAssertTrue(text.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    func testCacheKeyChangesWithSizeAndMtime() {
        let base = CargoVODPlanner.cacheKey(path: "/a/b.mkv", size: 10, mtime: 5)
        XCTAssertEqual(base, CargoVODPlanner.cacheKey(path: "/a/b.mkv", size: 10, mtime: 5))
        XCTAssertNotEqual(base, CargoVODPlanner.cacheKey(path: "/a/b.mkv", size: 11, mtime: 5))
        XCTAssertNotEqual(base, CargoVODPlanner.cacheKey(path: "/a/b.mkv", size: 10, mtime: 6))
        XCTAssertNotEqual(base, CargoVODPlanner.cacheKey(path: "/a/c.mkv", size: 10, mtime: 5))
    }

    func testSegmentNameValidation() {
        XCTAssertEqual(CargoHLSPlan.segmentIndex(fromName: "seg_00007.ts"), 7)
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "seg_7.ts"))
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "../seg_00001.ts"))
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "seg_00001.ts/../x"))
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "seg_00001.ts.part"))
    }

    func testFfmpegArgumentsCopyAudio() throws {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13]), totalDuration: 20)
        let args = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/seg_00001.ts", segment: segments[1], copyAudio: true, audioFrame: 0.032
        )
        // The audio edge lies half an AC-3 packet before the keyframe, on a half millisecond.
        XCTAssertEqual(args[args.firstIndex(of: "-ss")! + 1], "6.483500")
        // `-t` ends on the next segment's edge (cargo#483).
        XCTAssertEqual(args[args.firstIndex(of: "-t")! + 1], "6.500000")
        XCTAssertEqual(args[args.firstIndex(of: "-output_ts_offset")! + 1], "7.483500")
        XCTAssertEqual(args[args.firstIndex(of: "-c:a")! + 1], "copy")
        // The video limit is a bit-stream filter: -frames:v drops the audio packet at the edge.
        XCTAssertEqual(args[args.firstIndex(of: "-bsf:v")! + 1], "h264_mp4toannexb,noise=drop=trunc(n/100)")
        XCTAssertFalse(args.contains("-frames:v"))
        let next = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/seg_00002.ts", segment: segments[2], copyAudio: true, audioFrame: 0.032
        )
        let end = Double(args[args.firstIndex(of: "-ss")! + 1])! + Double(args[args.firstIndex(of: "-t")! + 1])!
        XCTAssertEqual(end, Double(next[next.firstIndex(of: "-ss")! + 1])!, accuracy: 0.000_000_1)
        let last = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/x.ts", segment: segments[2], copyAudio: false
        )
        XCTAssertEqual(last[last.firstIndex(of: "-bsf:v")! + 1], "h264_mp4toannexb")
        XCTAssertEqual(last[last.firstIndex(of: "-c:a")! + 1], "aac")
    }

    func testScanParsing() {
        let text = "0.000000,K__\n0.375000,___\n0.167000,___\n4.880000,K__\nN/A,K__\n9.8,K_D\n"
        let parsed = CargoVODPlanner.parseScan(text)
        XCTAssertEqual(parsed.packetCount, 6)
        XCTAssertEqual(parsed.keyframes, [
            CargoVODKeyframe(pts: 0, packet: 0),
            CargoVODKeyframe(pts: 4.88, packet: 3)
        ])
    }

    func testAudioCopyRule() {
        for codec in ["aac", "ac3", "eac3", "mp3"] { XCTAssertTrue(CargoVODPlanner.canCopyAudio(codec: codec)) }
        for codec in ["dts", "truehd", "flac", "opus"] { XCTAssertFalse(CargoVODPlanner.canCopyAudio(codec: codec)) }
    }
    // MARK: - Key-frame pre-scan

    private func probe(
        video: String?, audio: String?, container: String, tag: String? = nil, dolbyVision: Int? = nil
    ) -> TheaterMediaProbe {
        TheaterMediaProbe(
            durationSeconds: 100, fileSizeBytes: 1, containerFormat: container, videoCodec: video,
            audioCodec: audio, audioChannels: 2, width: 1920, height: 1080, embeddedSubtitles: [],
            videoCodecTag: tag, videoBitDepth: video == "hevc" ? 10 : 8, dolbyVisionProfile: dolbyVision,
            dolbyVisionLevel: dolbyVision == nil ? nil : 6, dolbyVisionCompatibility: dolbyVision == 5 ? 0 : 1
        )
    }

    func testPrescanRuleTakesCopiedVideoOnly() {
        // MKV with H.264: copied into HLS, so it needs the index.
        XCTAssertTrue(CargoVODPlanner.needsKeyframeIndex(pathExtension: "MKV", probe: probe(video: "h264", audio: "ac3", container: "mkv")))
        // MP4 with H.264 and AAC: direct play.
        XCTAssertFalse(CargoVODPlanner.needsKeyframeIndex(pathExtension: "mp4", probe: probe(video: "h264", audio: "aac", container: "mp4")))
        // The same file with a subtitle beside it goes through HLS (cargo#196).
        XCTAssertTrue(CargoVODPlanner.needsKeyframeIndex(
            pathExtension: "mp4", probe: probe(video: "h264", audio: "aac", container: "mp4"), hasSidecarSubtitles: true
        ))
        // MP4 with H.264 and AC-3: HLS with copied video.
        XCTAssertTrue(CargoVODPlanner.needsKeyframeIndex(pathExtension: "mp4", probe: probe(video: "h264", audio: "ac3", container: "mp4")))
        // HEVC in MKV: copied into fragmented MP4 for a current iPhone or Apple TV.
        XCTAssertTrue(CargoVODPlanner.needsKeyframeIndex(pathExtension: "mkv", probe: probe(video: "hevc", audio: "aac", container: "mkv")))
        // HEVC tagged hev1 in MP4: remuxed to hvc1, so it needs the index.
        XCTAssertTrue(CargoVODPlanner.needsKeyframeIndex(
            pathExtension: "mp4", probe: probe(video: "hevc", audio: "aac", container: "mp4", tag: "hev1")
        ))
        // HEVC tagged hvc1 in MP4: direct play.
        XCTAssertFalse(CargoVODPlanner.needsKeyframeIndex(
            pathExtension: "mp4", probe: probe(video: "hevc", audio: "aac", container: "mp4", tag: "hvc1")
        ))
        // Dolby Vision profile 5: copied for a current iPhone or Apple TV (cargo#441).
        XCTAssertTrue(CargoVODPlanner.needsKeyframeIndex(
            pathExtension: "mkv", probe: probe(video: "hevc", audio: "aac", container: "mkv", dolbyVision: 5)
        ))
        // AV1: transcoded, no index.
        XCTAssertFalse(CargoVODPlanner.needsKeyframeIndex(pathExtension: "mkv", probe: probe(video: "av1", audio: "aac", container: "mkv")))
    }

    // MARK: - HEVC in fragmented MP4 (cargo#433)

    func testFfmpegArgumentsForFragmentedMP4() throws {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13]), totalDuration: 20)
        let args = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/seg_00001.m4s.part", segment: segments[1],
            copyAudio: true, audioFrame: 0.032, format: .fmp4
        )
        XCTAssertEqual(args[args.firstIndex(of: "-tag:v")! + 1], "hvc1")
        XCTAssertEqual(args[args.firstIndex(of: "-bsf:v")! + 1], "noise=drop=trunc(n/100)")
        XCTAssertFalse(args.contains("-muxdelay"))
        XCTAssertEqual(args[args.firstIndex(of: "-f")! + 1], "mp4")
        XCTAssertEqual(args[args.firstIndex(of: "-movflags")! + 1], CargoVODPlanner.fmp4MovFlags)
        XCTAssertEqual(args[args.firstIndex(of: "-use_editlist")! + 1], "0")
        // MKV chapters would become a text track in init.mp4, and AVPlayer rejects it (-12862).
        XCTAssertEqual(args[args.firstIndex(of: "-map_chapters")! + 1], "-1")
        XCTAssertEqual(args[args.firstIndex(of: "-output_ts_offset")! + 1], "7.483500")
        XCTAssertEqual(args.last, "/o/seg_00001.m4s.part")
        for flag in ["frag_discont", "negative_cts_offsets", "delay_moov", "empty_moov"] {
            XCTAssertTrue(CargoVODPlanner.fmp4MovFlags.contains(flag), flag)
        }
        // Plain HEVC drops the Dolby Vision record.
        XCTAssertFalse(args.contains("-strict"))
    }

    func testFfmpegArgumentsKeepTheDolbyVisionRecord() throws {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13]), totalDuration: 20)
        let args = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/seg_00001.m4s.part", segment: segments[1],
            copyAudio: true, audioFrame: 0.032, format: .fmp4, videoTag: "dvh1", keepsDolbyVision: true
        )
        XCTAssertEqual(args[args.firstIndex(of: "-tag:v")! + 1], "dvh1")
        // The mp4 muxer writes dvcC and dvvC only with -strict unofficial.
        XCTAssertEqual(args[args.firstIndex(of: "-strict")! + 1], "unofficial")
    }

    func testSegmentsBeforeLateAudioRunWithoutAudio() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13, 19.5]), totalDuration: 26)
        // Audio starts at 12.4 s: segment 0 (0 to 6.5 s) ends before it,
        // segment 1 (6.5 to 13 s) holds the first packet and writes the init.
        XCTAssertTrue(CargoVODPlanner.runsWithoutAudio(segment: segments[0], firstAudioTime: 12.405))
        XCTAssertFalse(CargoVODPlanner.runsWithoutAudio(segment: segments[1], firstAudioTime: 12.405))
        XCTAssertEqual(CargoVODPlanner.initSegmentIndex(segments: segments, firstAudioTime: 12.405), 1)
        // Audio at 13.5 s: segments 0 and 1 end before it.
        XCTAssertTrue(CargoVODPlanner.runsWithoutAudio(segment: segments[1], firstAudioTime: 13.5))
        XCTAssertFalse(CargoVODPlanner.runsWithoutAudio(segment: segments[2], firstAudioTime: 13.5))
        XCTAssertEqual(CargoVODPlanner.initSegmentIndex(segments: segments, firstAudioTime: 13.5), 2)
        // Audio from the start, or an unknown start: every run has audio.
        XCTAssertFalse(CargoVODPlanner.runsWithoutAudio(segment: segments[0], firstAudioTime: nil))
        XCTAssertEqual(CargoVODPlanner.initSegmentIndex(segments: segments, firstAudioTime: nil), 0)
        XCTAssertEqual(CargoVODPlanner.initSegmentIndex(segments: segments, firstAudioTime: 0), 0)
        XCTAssertTrue(CargoVODPlanner.needsFirstAudioPacket(codec: "EAC3"))
        XCTAssertTrue(CargoVODPlanner.needsFirstAudioPacket(codec: "ac3"))
        XCTAssertFalse(CargoVODPlanner.needsFirstAudioPacket(codec: "aac"))
    }

    func testVideoOnlyFragmentedRunMapsNoAudio() {
        let segments = CargoVODPlanner.segments(keyframes: keyframes([0, 6.5, 13]), totalDuration: 20)
        let args = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/seg_00000.m4s.part", segment: segments[0],
            copyAudio: true, audioFrame: 0.032, format: .fmp4, withAudio: false
        )
        XCTAssertTrue(args.contains("-an"))
        XCTAssertFalse(args.contains("0:a:0?"))
        XCTAssertFalse(args.contains("-c:a"))
        XCTAssertEqual(args[args.firstIndex(of: "-map")! + 1], "0:v:0")
        XCTAssertEqual(args.filter { $0 == "-map" }.count, 1)
        XCTAssertEqual(args[args.firstIndex(of: "-movflags")! + 1], CargoVODPlanner.fmp4MovFlags)
        // A run with audio keeps both maps, video first.
        let full = CargoVODPlanner.ffmpegArguments(
            source: "/m/a.mkv", output: "/o/x.part", segment: segments[0],
            copyAudio: true, audioFrame: 0.032, format: .fmp4
        )
        XCTAssertEqual(full.filter { $0 == "-map" }.count, 2)
        XCTAssertFalse(full.contains("-an"))
    }

    func testFragmentedMP4SplitsAtTheFirstMovieFragment() throws {
        func box(_ type: String, _ payload: Int) -> Data {
            var data = Data()
            let size = UInt32(8 + payload)
            data.append(contentsOf: withUnsafeBytes(of: size.bigEndian, Array.init))
            data.append(contentsOf: Array(type.utf8))
            data.append(Data(repeating: 7, count: payload))
            return data
        }
        let file = box("ftyp", 20) + box("moov", 100) + box("moof", 30) + box("mdat", 500) + box("moof", 30) + box("mdat", 10)
        XCTAssertEqual(CargoFMP4.firstFragmentOffset(in: file), 28 + 108)
        // A moof with no moov before it is not an fMP4 run.
        XCTAssertNil(CargoFMP4.firstFragmentOffset(in: box("ftyp", 20) + box("moof", 30)))
        // A box that claims more bytes than the file has.
        XCTAssertNil(CargoFMP4.firstFragmentOffset(in: box("ftyp", 20) + box("moov", 100).prefix(50)))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let run = folder.appendingPathComponent("seg_00000.m4s.part")
        try file.write(to: run)
        let media = folder.appendingPathComponent("seg_00000.m4s")
        let initSegment = folder.appendingPathComponent("init.mp4")
        XCTAssertTrue(CargoFMP4.split(run: run, media: media, initSegment: initSegment))
        XCTAssertEqual(try Data(contentsOf: initSegment), file.prefix(136))
        XCTAssertEqual(try Data(contentsOf: media), file.dropFirst(136))

        // A run with no audio never writes the init segment.
        let silentInit = folder.appendingPathComponent("silent-init.mp4")
        let silentMedia = folder.appendingPathComponent("seg_00001.m4s")
        XCTAssertTrue(CargoFMP4.split(run: run, media: silentMedia, initSegment: silentInit, writesInit: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: silentInit.path))
        XCTAssertEqual(try Data(contentsOf: silentMedia), file.dropFirst(136))
    }

    func testProbeReadsBitDepthAndTag() {
        XCTAssertEqual(TheaterMediaEngine.bitDepth(pixelFormat: "yuv420p10le", profile: "Main 10", bitsPerRawSample: nil), 10)
        XCTAssertEqual(TheaterMediaEngine.bitDepth(pixelFormat: "p010le", profile: nil, bitsPerRawSample: nil), 10)
        XCTAssertEqual(TheaterMediaEngine.bitDepth(pixelFormat: nil, profile: "Main 10", bitsPerRawSample: nil), 10)
        XCTAssertEqual(TheaterMediaEngine.bitDepth(pixelFormat: "yuv420p", profile: "Main", bitsPerRawSample: nil), 8)
        XCTAssertEqual(TheaterMediaEngine.bitDepth(pixelFormat: nil, profile: "Main", bitsPerRawSample: "8"), 8)
        XCTAssertNil(TheaterMediaEngine.bitDepth(pixelFormat: nil, profile: nil, bitsPerRawSample: nil))
        XCTAssertEqual(TheaterMediaEngine.codecTag("hev1"), "hev1")
        XCTAssertEqual(TheaterMediaEngine.codecTag("HVC1"), "hvc1")
        XCTAssertNil(TheaterMediaEngine.codecTag("[0][0][0][0]"))
        XCTAssertNil(TheaterMediaEngine.codecTag(nil))
    }

    func testPrescanFilesComeInItemOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let show = root.appendingPathComponent("TV Shows/Show (2020)/Season 01", isDirectory: true)
        try FileManager.default.createDirectory(at: show, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Movies"), withIntermediateDirectories: true)
        for name in ["S01E02.mkv", "S01E01.mkv", "S01E01.srt"] {
            try Data().write(to: show.appendingPathComponent(name))
        }
        try Data().write(to: root.appendingPathComponent("Movies/Film (2021).mkv"))

        let items = [
            LibraryItem(
                id: "movie:Film (2021)", kind: .movie, title: "Film", year: 2021,
                relativePath: "Movies/Film (2021).mkv", sizeBytes: 0, addedAt: Date(), episodes: [:]
            ),
            LibraryItem(
                id: "show:Show (2020)", kind: .show, title: "Show", year: 2020,
                relativePath: "TV Shows/Show (2020)", sizeBytes: 0, addedAt: Date(), episodes: [1: [1, 2]]
            ),
            LibraryItem(
                id: "movie:Gone (2000)", kind: .movie, title: "Gone", year: 2000,
                relativePath: "Movies/Gone (2000).mkv", sizeBytes: 0, addedAt: Date(), episodes: [:]
            )
        ]
        let files = CargoCoordinator.keyframePrescanFiles(items: items, root: root)
        XCTAssertEqual(files.map(\.url.lastPathComponent), ["Film (2021).mkv", "S01E01.mkv", "S01E02.mkv"])
        XCTAssertEqual(files[1].path, "TV Shows/Show (2020)/S01E01.mkv")
    }

    func testCachedIndexIsFoundWithoutAScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("film.mkv")
        try Data([1, 2, 3]).write(to: source)
        let vod = CargoVODHLS(indexDirectory: folder.appendingPathComponent("index", isDirectory: true))
        let isCachedBefore = await vod.hasCachedIndex(for: source)
        XCTAssertFalse(isCachedBefore)

        let values = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let mtime = try XCTUnwrap(values.contentModificationDate).timeIntervalSince1970
        let key = CargoVODPlanner.cacheKey(path: source.path, size: 3, mtime: mtime)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("index"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("index/\(key).json"))
        let isCachedAfter = await vod.hasCachedIndex(for: source)
        XCTAssertTrue(isCachedAfter)
    }
}
