import XCTest
@testable import CargoRemoteKit

final class CargoYouTubeResultRowTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z")!

    private func hit(
        id: String = "dQw4w9WgXcQ", channel: String? = "Some Channel", duration: Int? = 245,
        published: String? = "2026-12-02T12:00:00Z"
    ) -> CargoSearchHit {
        CargoSearchHit(
            sourceID: "youtube", title: "A video", artworkURL: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg",
            ref: .youtubeVideo(id: id), channel: channel, durationSeconds: duration, publishedAt: published
        )
    }

    func testRowFormatsChannelDurationAndAge() throws {
        let row = try XCTUnwrap(CargoYouTubeResultRow(hit: hit(), now: now))
        XCTAssertEqual(row.videoID, "dQw4w9WgXcQ")
        XCTAssertEqual(row.durationText, "4:05")
        XCTAssertEqual(row.ageText, "3 days ago")
        XCTAssertEqual(row.detailLine, "Some Channel · 4:05 · 3 days ago")
        XCTAssertEqual(row.playID, "youtube:dQw4w9WgXcQ")
        XCTAssertEqual(row.thumbnailURL?.host, "i.ytimg.com")
    }

    func testLiveRowHasNoLengthOrAge() throws {
        let live = CargoSearchHit(
            sourceID: "youtube", title: "On air", ref: .youtubeVideo(id: "dQw4w9WgXcQ"), channel: "Some Channel",
            durationSeconds: 0, publishedAt: "2026-12-02T12:00:00Z", isLive: true
        )
        let row = try XCTUnwrap(CargoYouTubeResultRow(hit: live, now: now))
        XCTAssertTrue(row.isLive)
        XCTAssertEqual(row.detailLine, "Some Channel")
        XCTAssertFalse(try XCTUnwrap(CargoYouTubeResultRow(hit: hit(), now: now)).isLive)
        let json = String(decoding: try JSONEncoder().encode(hit()), as: UTF8.self)
        XCTAssertFalse(json.contains("isLive"))
    }

    func testRowLeavesOutMissingParts() throws {
        let row = try XCTUnwrap(CargoYouTubeResultRow(hit: hit(channel: " ", duration: nil, published: nil), now: now))
        XCTAssertNil(row.channel)
        XCTAssertEqual(row.detailLine, "")
        let hourLong = try XCTUnwrap(CargoYouTubeResultRow(hit: hit(duration: 3_723), now: now))
        XCTAssertEqual(hourLong.durationText, "1:02:03")
    }

    func testRowRefusesAHitThatIsNotAVideo() {
        let release = CargoSearchHit(sourceID: "chill", title: "x", ref: .release(url: "magnet:?xt=1"))
        XCTAssertNil(CargoYouTubeResultRow(hit: release, now: now))
        XCTAssertEqual(CargoYouTubeResultRow.rows(from: [release, hit()], now: now).count, 1)
    }

    func testAgeText() {
        func age(_ seconds: Double) -> String? {
            CargoYouTubeResultRow.ageText(
                publishedAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(-seconds)), now: now
            )
        }
        XCTAssertEqual(age(30), "just now")
        XCTAssertEqual(age(60), "1 minute ago")
        XCTAssertEqual(age(2 * 3_600), "2 hours ago")
        XCTAssertEqual(age(86_400), "1 day ago")
        XCTAssertEqual(age(14 * 86_400), "2 weeks ago")
        XCTAssertEqual(age(90 * 86_400), "3 months ago")
        XCTAssertEqual(age(800 * 86_400), "2 years ago")
        XCTAssertEqual(CargoYouTubeResultRow.ageText(publishedAt: "2026-12-02T12:00:00.000Z", now: now), "3 days ago")
        XCTAssertNil(CargoYouTubeResultRow.ageText(publishedAt: "yesterday", now: now))
    }

    func testTransferRowsShareOneShape() {
        func job(_ state: CargoDownloadJobState, progress: Double? = nil, error: String? = nil) -> CargoDownloadJob {
            CargoDownloadJob(id: "j", sourceID: "youtube", title: "t", state: state, progress: progress, error: error)
        }
        XCTAssertEqual(job(.queued).transferLine, "YouTube")
        XCTAssertEqual(job(.running, progress: 0.424).transferLine, "YouTube · 42%")
        XCTAssertEqual(job(.done).transferLine, "YouTube")
        XCTAssertEqual(job(.failed, error: "Cargo quit during the download").transferLine, "YouTube · Cargo quit during the download")
        XCTAssertEqual(job(.done).state.transferStatus, .completed)
        XCTAssertEqual(job(.queued).state.transferStatus, .waiting)
        XCTAssertEqual(CargoTransferLine.putio(progress: 0.42, sizeText: "2 GB", isActive: true), "Put.io · 42% · 2 GB")
        XCTAssertEqual(CargoTransferLine.putio(progress: 1, sizeText: "2 GB", isActive: false), "Put.io · 2 GB")
    }

    func testDownloadJobStatusLine() {
        func line(_ state: CargoDownloadJobState, progress: Double? = nil, error: String? = nil) -> String {
            CargoDownloadJob(id: "j", sourceID: "youtube", title: "t", state: state, progress: progress, error: error).statusLine
        }
        XCTAssertEqual(line(.queued), "YouTube · Waiting")
        XCTAssertEqual(line(.running, progress: 0.424), "YouTube · Downloading 42%")
        XCTAssertEqual(line(.running), "YouTube · Downloading")
        XCTAssertEqual(line(.done), "YouTube · Completed")
        XCTAssertEqual(line(.failed, error: "old yt-dlp"), "YouTube · Failed: old yt-dlp")
    }

    func testVideoMenuListsOnlyVideoActions() {
        let fresh = CargoTitleMenu.videoSections(for: CargoVideoMenuState(libraryItemID: "v"))
        XCTAssertEqual(fresh.flatMap(\.items).map(\.title), ["Play", "Trash"])
        let resumable = CargoTitleMenu.videoSections(for: CargoVideoMenuState(libraryItemID: "v", canResume: true, canKeep: true))
        XCTAssertEqual(resumable.flatMap(\.items).map(\.title), ["Resume", "Keep Forever", "Trash"])
        let kept = CargoTitleMenu.videoSections(for: CargoVideoMenuState(libraryItemID: "v", isKept: true))
        XCTAssertEqual(kept.flatMap(\.items).map(\.title), ["Play", "Allow Clean-up", "Trash"])
        let actions = Set(resumable.flatMap(\.items).map(\.action))
        XCTAssertTrue(actions.isDisjoint(with: [.open, .watchlist, .watched, .notInterested, .get, .follow, .shareInTheater]))
        let limited = CargoTitleMenu.videoSections(for: CargoVideoMenuState(libraryItemID: "v"), supported: [.play])
        XCTAssertEqual(limited.flatMap(\.items).map(\.action), [.play])
    }
}
