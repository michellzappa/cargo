import XCTest
@testable import CargoRemoteKit

final class CargoVideoShelfLayoutTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    /// A video uploaded `age` days ago that arrived in the Library long ago.
    private func video(
        _ id: String, channel: String?, age: Double, added: Double = 400, duration: Int? = 600,
        watched: Bool = false, progress: Double? = nil, played: Double? = nil
    ) -> CargoVideoShelfVideo {
        CargoVideoShelfVideo(
            id: id, title: id, channel: channel, uploadDate: now.addingTimeInterval(-age * day),
            addedAt: now.addingTimeInterval(-added * day), durationSeconds: duration, isWatched: watched,
            progress: progress, lastPlayedAt: played.map { now.addingTimeInterval(-$0 * day) }
        )
    }

    /// `count` videos of one channel, one day apart, starting `start` days ago.
    private func channel(_ name: String, count: Int, start: Double) -> [CargoVideoShelfVideo] {
        (0..<count).map { video("\(name)-\($0)", channel: name, age: start + Double($0)) }
    }

    func testSmallShelfIsOneGridNewestFirst() {
        let videos = [video("old", channel: "A", age: 30), video("new", channel: "B", age: 1), video("mid", channel: "A", age: 10)]
        let sections = CargoVideoShelfLayout.sections(videos, now: now)
        XCTAssertEqual(sections.map(\.kind), [.all])
        XCTAssertNil(sections[0].title)
        XCTAssertFalse(sections[0].isRow)
        XCTAssertEqual(sections[0].items.map(\.id), ["new", "mid", "old"])
    }

    func testSwitchPointIs24Videos() {
        XCTAssertEqual(CargoVideoShelfLayout.mode(count: 24), .grid)
        XCTAssertEqual(CargoVideoShelfLayout.mode(count: 25), .rows)
        let grid = CargoVideoShelfLayout.sections(channel("A", count: 24, start: 100), now: now)
        XCTAssertEqual(grid.map(\.kind), [.all])
        let rows = CargoVideoShelfLayout.sections(channel("A", count: 25, start: 100), now: now)
        XCTAssertEqual(rows.map(\.kind), [.channel("A"), .allVideos])
        XCTAssertTrue(CargoVideoShelfLayout.sections([CargoVideoShelfVideo](), now: now).isEmpty)
    }

    func testRowsModeOrder() {
        var videos = channel("Big", count: 20, start: 100)
        videos += channel("Small", count: 3, start: 50)
        videos.append(video("lone", channel: "Lone", age: 5))
        videos.append(video("started", channel: "Big", age: 300, progress: 0.4, played: 1))
        videos.append(video("fresh", channel: "Pair", age: 200, added: 2))
        videos.append(video("pair", channel: "Pair", age: 210))
        let sections = CargoVideoShelfLayout.sections(videos, now: now)
        XCTAssertEqual(sections.map(\.kind), [
            .continueWatching, .new, .channel("Small"), .channel("Big"), .otherChannels, .allVideos
        ])
        XCTAssertEqual(sections.map(\.title), ["Continue Watching", "New", "Small", "Big", "Other Channels", "All Videos"])
        XCTAssertEqual(sections[0].items.map(\.id), ["started"])
        XCTAssertEqual(sections[1].items.map(\.id), ["fresh"])
        XCTAssertEqual(sections[2].channel, "Small")
        XCTAssertNil(sections[4].channel)
        XCTAssertTrue(sections[3].isRow)
        XCTAssertTrue(sections.last?.showsSortBar == true)
        XCTAssertEqual(sections.last?.items.count, videos.count)
    }

    func testOtherChannelsGroupsChannelsWithOneOrTwoVideos() {
        var videos = channel("Main", count: 25, start: 100)
        videos += channel("Two", count: 2, start: 1)
        videos.append(video("one", channel: "One", age: 3))
        videos.append(video("none", channel: nil, age: 4))
        let sections = CargoVideoShelfLayout.sections(videos, now: now)
        let other = sections.first { $0.kind == .otherChannels }
        XCTAssertEqual(other?.items.map(\.id), ["Two-0", "Two-1", "one", "none"])
        XCTAssertNil(sections.first { $0.kind == .channel("Two") })
        XCTAssertNil(sections.first { $0.kind == .channel("One") })
    }

    func testChannelRowsFollowTheNewestUpload() {
        var videos = channel("Old", count: 10, start: 90)
        videos += channel("Recent", count: 10, start: 2)
        videos += channel("Middle", count: 10, start: 40)
        let kinds = CargoVideoShelfLayout.sections(videos, now: now).map(\.kind)
        XCTAssertEqual(kinds, [.channel("Recent"), .channel("Middle"), .channel("Old"), .allVideos])
    }

    func testChannelRowShowsAtMostTheRowLimit() {
        let sections = CargoVideoShelfLayout.sections(channel("A", count: 30, start: 1), now: now)
        XCTAssertEqual(sections[0].items.count, CargoVideoShelfLayout.rowLimit)
        XCTAssertEqual(sections[0].totalCount, 30)
        XCTAssertEqual(sections[0].items.first?.id, "A-0")
    }

    func testContinueWatchingListsStartedVideosLastPlayedFirst() {
        var videos = channel("A", count: 25, start: 100)
        videos.append(video("earlier", channel: "A", age: 5, progress: 0.2, played: 3))
        videos.append(video("later", channel: "A", age: 6, progress: 0.7, played: 1))
        videos.append(video("done", channel: "A", age: 7, watched: true, progress: 0.5, played: 0))
        let row = CargoVideoShelfLayout.sections(videos, now: now).first
        XCTAssertEqual(row?.kind, .continueWatching)
        XCTAssertEqual(row?.items.map(\.id), ["later", "earlier"])
    }

    func testNewListsUnwatchedVideosFromTheLast14Days() {
        var videos = channel("A", count: 25, start: 100)
        videos.append(video("today", channel: "A", age: 500, added: 0))
        videos.append(video("edge", channel: "B", age: 500, added: 13.9))
        videos.append(video("tooOld", channel: "B", age: 500, added: 15))
        videos.append(video("seen", channel: "B", age: 500, added: 1, watched: true))
        let new = CargoVideoShelfLayout.sections(videos, now: now).first { $0.kind == .new }
        XCTAssertEqual(new?.items.map(\.id), ["today", "edge"])
    }

    func testSortOptions() {
        let videos = [
            video("short-new", channel: "A", age: 1, duration: 60),
            video("long-old", channel: "A", age: 100, duration: 3_600),
            video("seen-mid", channel: "A", age: 50, duration: 600, watched: true),
            video("unknown", channel: "A", age: 70, duration: nil)
        ]
        func ids(_ sort: CargoVideoShelfSort) -> [String] {
            CargoVideoShelfLayout.sorted(videos, by: sort) { $0 }.map(\.id)
        }
        XCTAssertEqual(ids(.newest), ["short-new", "seen-mid", "unknown", "long-old"])
        XCTAssertEqual(ids(.oldest), ["long-old", "unknown", "seen-mid", "short-new"])
        XCTAssertEqual(ids(.unwatched), ["short-new", "unknown", "long-old"])
        XCTAssertEqual(ids(.longest), ["long-old", "seen-mid", "short-new", "unknown"])
        XCTAssertEqual(CargoVideoShelfSort.allCases.map(\.label), ["Newest", "Oldest", "Unwatched", "Longest"])
        XCTAssertEqual(CargoVideoShelfSort(stored: "longest"), .longest)
        XCTAssertEqual(CargoVideoShelfSort(stored: "bogus"), .newest)
        // The sort orders the small grid and All Videos.
        let grid = CargoVideoShelfLayout.sections(videos, sort: .unwatched, now: now)
        XCTAssertEqual(grid[0].items.map(\.id), ids(.unwatched))
    }

    func testUploadDateFallsBackToTheAddedDate() {
        let local = CargoVideoShelfVideo(id: "local", title: "Flow", channel: "Yoga", addedAt: now.addingTimeInterval(-2 * day))
        let older = video("yt", channel: "Yoga", age: 10)
        XCTAssertEqual(CargoVideoShelfLayout.sorted([older, local], by: .newest) { $0 }.map(\.id), ["local", "yt"])
        XCTAssertEqual(CargoVideoShelfLayout.uploadDate("2009-10-25"), Date(timeIntervalSince1970: 1_256_428_800))
        XCTAssertNil(CargoVideoShelfLayout.uploadDate("20091025"))
        XCTAssertNil(CargoVideoShelfLayout.uploadDate("2009-13-25"))
        XCTAssertNil(CargoVideoShelfLayout.uploadDate(nil))
    }

    func testChannelPageAndOutline() {
        var videos = channel("A", count: 3, start: 10)
        videos += channel("B", count: 2, start: 1)
        videos[0].channelID = "UCaaaaaaaaaaaaaaaaaaaaaa"
        let outline = CargoVideoShelfLayout.channels(videos) { $0 }
        XCTAssertEqual(outline.map(\.name), ["B", "A"])
        XCTAssertEqual(outline.map(\.count), [2, 3])
        XCTAssertEqual(outline[1].channelID, "UCaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(outline[1].countText, "3 videos")
        XCTAssertEqual(CargoVideoShelfLayout.countText(1), "1 video")
        let page = CargoVideoShelfLayout.videos(videos, inChannel: "A", sort: .oldest) { $0 }
        XCTAssertEqual(page.map(\.id), ["A-2", "A-1", "A-0"])
    }

    func testSnapshotDescribesWatchedAndStartedVideos() throws {
        func item(_ id: String, videoID: String?, duration: Int? = 100) -> CargoRemoteLibraryItem {
            CargoRemoteLibraryItem(
                id: id, kind: .video, title: id, year: nil, relativePath: "YouTube/C/\(id).mp4", sizeBytes: 1,
                addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:], shelfID: "yt", videoID: videoID,
                channel: "C", durationSeconds: duration, uploadDate: "2026-01-02", channelID: "UCcccccccccccccccccccccc"
            )
        }
        let seen = item("seen", videoID: "aaaaaaaaaaa")
        let started = item("started", videoID: "bbbbbbbbbbb")
        let local = item("local", videoID: nil)
        let catalog = CargoPersonalCatalog(entries: [
            CargoPersonalMediaEntry(title: try XCTUnwrap(seen.personalTitle), episode: nil, isWatched: true, updatedAt: now)
        ])
        let describe = CargoVideoShelfLayout.describer(
            playbackProgress: [CargoRemotePlaybackProgress(libraryItemID: "started", positionSeconds: 40, durationSeconds: 100, updatedAt: now)],
            personalCatalog: catalog
        )
        XCTAssertTrue(describe(seen).isWatched)
        XCTAssertNil(describe(seen).progress)
        XCTAssertEqual(describe(started).progress ?? 0, 0.4, accuracy: 0.001)
        XCTAssertTrue(describe(started).isStarted)
        XCTAssertFalse(describe(local).isWatched)
        XCTAssertEqual(describe(started).channelID, "UCcccccccccccccccccccccc")
        XCTAssertNotNil(describe(started).uploadDate)
    }

    func testVideoMenuOffersMarkWatchedForYouTubeVideos() {
        func titles(_ state: CargoVideoMenuState) -> [String] {
            CargoTitleMenu.videoSections(for: state).flatMap(\.items).map(\.title)
        }
        XCTAssertEqual(titles(.init(libraryItemID: "v", isWatched: true, canMarkWatched: true)), ["Play", "Mark Unwatched", "Trash"])
        XCTAssertEqual(titles(.init(libraryItemID: "v", canResume: true, canMarkWatched: true)), ["Resume", "Mark Watched", "Trash"])
        XCTAssertEqual(titles(.init(libraryItemID: "local")), ["Play", "Trash"])
        let limited = CargoTitleMenu.videoSections(for: .init(libraryItemID: "v", canMarkWatched: true), supported: [.play, .trash])
        XCTAssertEqual(limited.flatMap(\.items).map(\.action), [.play, .trash])
    }
}
