import XCTest
@testable import Cargo

final class HLSPlanTests: XCTestCase {
    private func url(_ name: String) -> String { "/s/\(name)?session=x" }

    func testPlanNeedsAFiniteDuration() {
        XCTAssertNil(CargoHLSPlan(duration: nil))
        XCTAssertNil(CargoHLSPlan(duration: 0))
        XCTAssertNil(CargoHLSPlan(duration: .infinity))
    }

    func testSegmentCountAndLengths() throws {
        let exact = try XCTUnwrap(CargoHLSPlan(duration: 12))
        XCTAssertEqual(exact.count, 3)
        XCTAssertEqual(exact.length(of: 2), 4)

        let tail = try XCTUnwrap(CargoHLSPlan(duration: 10.5))
        XCTAssertEqual(tail.count, 3)
        XCTAssertEqual(tail.length(of: 2), 2.5, accuracy: 0.0001)

        // A tail under one second joins the segment before it.
        let shortTail = try XCTUnwrap(CargoHLSPlan(duration: 8.4))
        XCTAssertEqual(shortTail.count, 2)
        XCTAssertEqual(shortTail.length(of: 1), 4.4, accuracy: 0.0001)

        let tiny = try XCTUnwrap(CargoHLSPlan(duration: 2))
        XCTAssertEqual(tiny.count, 1)
        XCTAssertEqual(tiny.length(of: 0), 2, accuracy: 0.0001)
    }

    func testTimelineLengthsAddUpToDuration() throws {
        for duration in [3.0, 4, 7.99, 8.4, 5_431.27, 7_200] {
            let plan = try XCTUnwrap(CargoHLSPlan(duration: duration))
            let total = (0..<plan.count).reduce(0.0) { $0 + plan.length(of: $1) }
            XCTAssertEqual(total, duration, accuracy: 0.0001)
        }
    }

    func testPlaylistIsAFinishedVODTimeline() throws {
        let plan = try XCTUnwrap(CargoHLSPlan(duration: 10.5))
        let lines = plan.playlist(url: url).components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("#EXT-X-PLAYLIST-TYPE:VOD"))
        XCTAssertTrue(lines.contains("#EXT-X-ENDLIST"))
        XCTAssertTrue(lines.contains("#EXT-X-TARGETDURATION:4"))
        XCTAssertEqual(lines.filter { $0.hasPrefix("#EXTINF") }, ["#EXTINF:4.000,", "#EXTINF:4.000,", "#EXTINF:2.500,"])
        XCTAssertEqual(lines.filter { $0.hasPrefix("/s/") }.first, "/s/seg_00000.ts?session=x")
        XCTAssertEqual(lines.filter { $0.hasPrefix("/s/") }.last, "/s/seg_00002.ts?session=x")
    }

    func testTargetDurationCoversALongMergedTail() throws {
        let plan = try XCTUnwrap(CargoHLSPlan(duration: 8.4))
        XCTAssertTrue(plan.playlist(url: url).contains("#EXT-X-TARGETDURATION:5\n"))
    }

    func testFragmentedMP4PlaylistHasAnInitSegment() throws {
        let segments = [
            CargoHLSPlan.Segment(start: 0, length: 6, seekTime: 0, mediaLength: 6, packetCount: 144),
            CargoHLSPlan.Segment(start: 6, length: 4, seekTime: 6, mediaLength: 4, packetCount: nil)
        ]
        let plan = try XCTUnwrap(CargoHLSPlan(duration: 10, keyframeSegments: segments, segmentFormat: .fmp4))
        let lines = plan.playlist(url: url).components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("#EXT-X-VERSION:7"))
        XCTAssertEqual(lines.filter { $0.hasPrefix("#EXT-X-MAP") }, [#"#EXT-X-MAP:URI="/s/init.mp4?session=x""#])
        let mapLine = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("#EXT-X-MAP") })
        let firstSegment = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("#EXTINF") })
        XCTAssertLessThan(mapLine, firstSegment)
        XCTAssertEqual(lines.filter { $0.hasPrefix("/s/seg") }, ["/s/seg_00000.m4s?session=x", "/s/seg_00001.m4s?session=x"])

        XCTAssertEqual(plan.index(ofSegmentName: "seg_00001.m4s"), 1)
        XCTAssertNil(plan.index(ofSegmentName: "seg_00001.ts"))
        XCTAssertNil(plan.index(ofSegmentName: "seg_00001.m4s.part"))
        XCTAssertTrue(CargoHLSPlan.isMediaName("init.mp4"))
        XCTAssertTrue(CargoHLSPlan.isMediaName("seg_00001.m4s"))
        XCTAssertTrue(CargoHLSPlan.isMediaName("seg_00001.ts"))
        XCTAssertFalse(CargoHLSPlan.isMediaName("../init.mp4"))
        XCTAssertFalse(CargoHLSPlan.isMediaName("playlist.m3u8"))

        // MPEG-TS plans keep version 3 and no map.
        let ts = try XCTUnwrap(CargoHLSPlan(duration: 10, keyframeSegments: segments))
        XCTAssertFalse(ts.playlist(url: url).contains("EXT-X-MAP"))
        XCTAssertTrue(ts.playlist(url: url).contains("#EXT-X-VERSION:3"))
    }

    func testSegmentNames() {
        XCTAssertEqual(CargoHLSPlan.segmentName(42), "seg_00042.ts")
        XCTAssertEqual(CargoHLSPlan.segmentIndex(fromName: "seg_00042.ts"), 42)
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "seg_42.ts"))
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "../seg_00042.ts"))
        XCTAssertNil(CargoHLSPlan.segmentIndex(fromName: "playlist.m3u8"))
    }

    func testRewriteKeepsFFmpegPlaylistAndPointsSegmentsAtTheAPI() {
        let original = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:EVENT
        #EXTINF:4.004000,
        seg_00000.ts
        #EXTINF:4.004000,
        seg_00001.ts
        #EXT-X-ENDLIST
        """
        let rewritten = CargoHLSPlan.rewrite(original, url: url)
        XCTAssertTrue(rewritten.contains("/s/seg_00001.ts?session=x"))
        XCTAssertFalse(rewritten.contains("\nseg_"))
        XCTAssertTrue(rewritten.contains("#EXT-X-ENDLIST"))
        XCTAssertTrue(rewritten.contains("#EXT-X-PLAYLIST-TYPE:EVENT"))
    }
}
