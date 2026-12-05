import XCTest
@testable import CargoRemoteKit

final class CargoYouTubePagesTests: XCTestCase {
    func testCountText() {
        XCTAssertEqual(CargoYouTubeText.count(1, noun: "view"), "1 view")
        XCTAssertEqual(CargoYouTubeText.count(842, noun: "view"), "842 views")
        XCTAssertEqual(CargoYouTubeText.short(1_234), "1.2K")
        XCTAssertEqual(CargoYouTubeText.short(12_400), "12K")
        XCTAssertEqual(CargoYouTubeText.short(1_000_000), "1M")
        XCTAssertEqual(CargoYouTubeText.short(3_450_000_000), "3.4B")
    }

    func testDateText() {
        XCTAssertEqual(CargoYouTubeText.date("2009-10-25T06:57:33Z"), "Oct 25, 2009")
        XCTAssertNil(CargoYouTubeText.date("nope"))
        XCTAssertNil(CargoYouTubeText.date(nil))
    }

    func testMetaLine() {
        let detail = CargoYouTubeVideoDetail(
            videoID: "dQw4w9WgXcQ", title: "A", publishedAt: "2009-10-25T06:57:33Z", durationSeconds: 212, viewCount: 1_500
        )
        XCTAssertEqual(detail.metaLine, "Oct 25, 2009 · 3:32 · 1.5K views")
        XCTAssertEqual(CargoYouTubeVideoDetail(videoID: "dQw4w9WgXcQ", title: "A").metaLine, "")
    }

    func testChannelRef() {
        let id = "UCuAXFkgsw1L7xaCfnd5JJOw"
        XCTAssertEqual(CargoYouTubeChannelRef(id), .id(id))
        XCTAssertEqual(CargoYouTubeChannelRef("@achannel"), .handle("@achannel"))
        XCTAssertEqual(CargoYouTubeChannelRef("achannel"), .handle("@achannel"))
        XCTAssertEqual(CargoYouTubeChannelRef("https://www.youtube.com/@achannel/videos"), .handle("@achannel"))
        XCTAssertEqual(CargoYouTubeChannelRef("youtube.com/channel/\(id)"), .id(id))
        XCTAssertNil(CargoYouTubeChannelRef("https://example.com/@achannel"))
        XCTAssertNil(CargoYouTubeChannelRef("a b"))
        XCTAssertNil(CargoYouTubeChannelRef("@a"))
        XCTAssertNil(CargoYouTubeChannelRef(""))
    }

    func testAppendingDropsRepeatedUploads() {
        func hit(_ id: String) -> CargoSearchHit {
            CargoSearchHit(sourceID: "youtube", title: id, ref: .youtubeVideo(id: id))
        }
        let first = CargoYouTubeChannelPage(channelID: "c", title: "C", uploads: [hit("aaaaaaaaaaa")], nextPageToken: "t")
        let next = CargoYouTubeChannelPage(
            channelID: "c", title: "C", uploads: [hit("aaaaaaaaaaa"), hit("bbbbbbbbbbb")], nextPageToken: nil
        )
        let merged = first.appending(next)
        XCTAssertEqual(merged.uploads.count, 2)
        XCTAssertNil(merged.nextPageToken)
    }
}
