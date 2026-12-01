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
