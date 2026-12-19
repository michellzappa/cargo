import XCTest
@testable import CargoRemoteKit

final class CargoRowRegistryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    // MARK: Following

    private func series(_ title: String, id: UUID = UUID(), paused: Bool = false, checked: Date? = nil) -> CargoRemoteSubscription {
        CargoRemoteSubscription(
            id: id, kind: .series(imdbID: "tt\(abs(title.hashValue % 1000))", tmdbID: 1, title: title, year: 2022),
            paused: paused, createdAt: now, lastCheckedAt: checked
        )
    }

    private func feed(_ title: String) -> CargoRemoteSubscription {
        CargoRemoteSubscription(
            id: UUID(), kind: .feed(url: "https://example.com/feed", title: title, keywords: ["1080p"], unwantedKeywords: ["CAM"]),
            createdAt: now
        )
    }

    private func schedule(
        for subscription: CargoRemoteSubscription, airDate: String?, season: Int? = 2, episode: Int? = 4,
        status: CargoRemoteScheduleStatus = .scheduled, showStatus: String? = nil, updated: Date? = nil
    ) -> CargoRemoteSubscriptionSchedule {
        CargoRemoteSubscriptionSchedule(
            subscriptionID: subscription.id, imdbID: "tt1", tmdbID: 1, title: "The Bear", year: 2022, posterURL: nil,
            showStatus: showStatus, season: season, episode: episode, episodeTitle: "Fishes", airDate: airDate,
            status: status, paused: subscription.paused, scheduleUpdatedAt: updated
        )
    }

    func testFollowingSectionsAndFilter() {
        let bear = series("The Bear")
        let severance = series("Severance")
        let rss = feed("Releases")
        let agenda = [schedule(for: bear, airDate: "2999-01-01"), schedule(for: severance, airDate: "2000-01-01")]
        let all = CargoFollowingList.sections(subscriptions: [bear, severance, rss], schedule: agenda, filter: .all, now: now)
        XCTAssertEqual(all.map(\.section), [.upcoming, .following, .feeds])
        XCTAssertEqual(all[0].rows.map(\.id), [bear.id])
        XCTAssertEqual(all[1].rows.map(\.id), [severance.id])
        XCTAssertNotNil(all[1].rows[0].schedule)
        XCTAssertEqual(all[2].rows.map(\.id), [rss.id])

        let seriesOnly = CargoFollowingList.sections(subscriptions: [bear, severance, rss], schedule: agenda, filter: .series, now: now)
        XCTAssertEqual(seriesOnly.map(\.section), [.upcoming, .following])
        let feeds = CargoFollowingList.sections(subscriptions: [bear, severance, rss], schedule: agenda, filter: .feeds, now: now)
        XCTAssertEqual(feeds.map(\.section), [.feeds])
        XCTAssertEqual(CargoFollowingFilter.allCases.map(\.title), ["All", "Series", "Feeds", "Calendar"])
        XCTAssertEqual(CargoFollowingSection.following.title, CargoStatusLabel.following.text)
    }

    func testFollowingCalendarGroupsEpisodesByAirDay() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        // `now` is Thursday 28 May 2026.
        let bear = series("The Bear")
        let severance = series("Severance")
        let stopped = series("Gone")
        let rss = feed("Releases")
        func episode(_ subscription: CargoRemoteSubscription, _ title: String, _ number: Int, _ day: String?) -> CargoRemoteSubscriptionSchedule {
            CargoRemoteSubscriptionSchedule(
                subscriptionID: subscription.id, imdbID: "tt1", tmdbID: 1, title: title, year: nil, posterURL: nil,
                showStatus: nil, season: 1, episode: number, episodeTitle: nil, airDate: day,
                status: .scheduled, paused: false, scheduleUpdatedAt: now
            )
        }
        let episodes = [
            episode(bear, "The Bear", 3, "2026-06-04"),
            episode(severance, "Severance", 1, "2026-05-29"),
            episode(bear, "The Bear", 1, "2026-05-28"),
            episode(bear, "The Bear", 1, "2026-05-28"),
            episode(bear, "The Bear", 0, "2026-05-20"),
            episode(bear, "The Bear", 9, nil),
            episode(stopped, "Gone", 1, "2026-05-28"),
            episode(severance, "Severance", 2, "2027-01-07")
        ]
        let days = CargoFollowingCalendar.days(
            episodes: episodes, schedule: [], subscriptions: [bear, severance, rss], now: now, calendar: utc, locale: locale
        )
        XCTAssertEqual(days.map(\.day), ["2026-05-28", "2026-05-29", "2026-06-04", "2027-01-07"])
        XCTAssertEqual(days.map(\.title), ["Today", "Tomorrow", "Thursday 4 June", "Thursday, 7 January 2027"])
        XCTAssertEqual(days[0].rows.count, 1, "a repeated episode shows once, an unfollowed series not at all")
        XCTAssertEqual(days[0].rows[0].presentation.episodeLine, "S1 E1")
        XCTAssertEqual(days[0].rows[0].presentation.badge, CargoStatusLabel.scheduled)

        // An older resident sends no episodes: the next episode of each series from the schedule.
        let fallback = CargoFollowingCalendar.days(
            episodes: nil, schedule: [episode(bear, "The Bear", 2, "2026-05-29")], subscriptions: [bear],
            now: now, calendar: utc, locale: locale
        )
        XCTAssertEqual(fallback.map(\.title), ["Tomorrow"])
        XCTAssertTrue(CargoFollowingCalendar.days(episodes: [], schedule: [], subscriptions: [bear], now: now).isEmpty)
    }

    func testScheduleRowHasOneStatusAndOneDateStyle() {
        let bear = series("The Bear")
        let fresh = CargoScheduleRowPresentation(
            schedule(for: bear, airDate: "2026-12-04", updated: now.addingTimeInterval(-3600)), now: now
        )
        XCTAssertEqual(fresh.title, "The Bear (2022)")
        XCTAssertEqual(fresh.episodeLine, "S2 E4 · Fishes")
        XCTAssertEqual(fresh.airDateLine, "4 Dec 2026")
        XCTAssertTrue(fresh.freshness.text.hasPrefix("Updated "))
        XCTAssertFalse(fresh.freshness.isStale)
        XCTAssertEqual(fresh.badge, .scheduled)
        // The status word shows once, as the badge, never in a line.
        XCTAssertFalse(fresh.airDateLine.contains(fresh.badge.text))
        XCTAssertFalse(fresh.episodeLine.contains(fresh.badge.text))

        let stale = CargoScheduleRowPresentation(
            schedule(for: bear, airDate: nil, updated: now.addingTimeInterval(-7 * 3600)), isConnected: false, now: now
        )
        XCTAssertTrue(stale.freshness.isStale)
        XCTAssertTrue(stale.freshness.text.hasPrefix("Offline · cached "))
        XCTAssertTrue(stale.freshness.text.hasSuffix(" · Stale"))
        XCTAssertEqual(stale.airDateLine, "Air date not announced")

        let ended = CargoScheduleRowPresentation(
            schedule(for: bear, airDate: nil, season: nil, episode: nil, status: .unavailable, showStatus: "Ended"), now: now
        )
        XCTAssertEqual(ended.episodeLine, "No upcoming episode · Ended")
        XCTAssertFalse(ended.hasEpisode)
        XCTAssertEqual(ended.freshness.text, CargoStatusLabel.scheduleUnavailable.text)

        let paused = CargoScheduleRowPresentation(schedule(for: series("X", paused: true), airDate: nil), now: now)
        XCTAssertEqual(paused.badge, .paused)
    }

    func testSubscriptionRow() {
        let id = UUID()
        let bear = series("The Bear", id: id, checked: now.addingTimeInterval(-600))
        let ledger = [
            CargoRemoteEpisodeLedgerEntry(id: "a", imdbID: "x", season: 1, episode: 1, state: .sent, stateLabel: "", subscriptionID: id, updatedAt: now),
            CargoRemoteEpisodeLedgerEntry(id: "b", imdbID: "x", season: 1, episode: 2, state: .downloaded, stateLabel: "", subscriptionID: id, updatedAt: now),
            CargoRemoteEpisodeLedgerEntry(id: "c", imdbID: "x", season: 1, episode: 3, state: .sent, stateLabel: "", subscriptionID: UUID(), updatedAt: now)
        ]
        let row = CargoSubscriptionRowPresentation(bear, ledger: ledger, now: now)
        XCTAssertEqual(row.title, "The Bear (2022)")
        XCTAssertEqual(row.detail, "TV Show · New episodes only")
        XCTAssertTrue(row.checked.text.hasPrefix("Checked "))
        XCTAssertTrue(row.checked.text.hasSuffix("2 episodes · 1 sent to put.io · 1 completed"))
        XCTAssertFalse(row.checked.isStale)
        XCTAssertEqual(row.badge, CargoStatusLabel.active)

        let rss = CargoSubscriptionRowPresentation(feed("Releases"), now: now)
        XCTAssertEqual(rss.detail, "Feed · New items only · must match 1080p · skips CAM")
        XCTAssertEqual(rss.checked.text, "Not checked yet")
        XCTAssertTrue(rss.checked.isStale)
    }

    func testLedgerWordsComeFromTheRegistry() {
        XCTAssertEqual(CargoRemoteEpisodeLedgerState.searching.badge.text, "Searching")
        XCTAssertEqual(CargoRemoteEpisodeLedgerState.sent.badge.text, "Sent to Put.io")
        XCTAssertEqual(CargoRemoteEpisodeLedgerState.onPutIO.badge.text, "On Put.io")
        XCTAssertEqual(CargoRemoteEpisodeLedgerState.noRelease.badge.text, "No release")
        XCTAssertEqual(CargoRemoteEpisodeLedgerState.wanted.badge, CargoPipelineStep.wanted.label)
        XCTAssertEqual(CargoRemoteEpisodeLedgerState.skipped.badge, .skipped)
        for state in CargoRemoteEpisodeLedgerState.allCases { XCTAssertFalse(state.badge.text.isEmpty) }
    }

    // MARK: Watchlist

    func testWatchlistFilterPredicates() {
        XCTAssertTrue(CargoWatchlistFilter.onPutIO.matches(.transferring, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.onPutIO.matches(.available, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.onPutIO.matches(.syncing, service: nil))
        // On Put.io never holds an Inbox title: In Inbox has its own tab on every platform.
        XCTAssertFalse(CargoWatchlistFilter.onPutIO.matches(.inInbox, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.inInbox.matches(.inInbox, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.wanted.matches(.wanted, service: nil))
        XCTAssertFalse(CargoWatchlistFilter.wanted.matches(.inLibrary, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.inLibrary.matches(.inLibrary, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.onMyServices.matches(.wanted, service: .onMine))
        XCTAssertFalse(CargoWatchlistFilter.onMyServices.matches(.wanted, service: nil))
        XCTAssertTrue(CargoWatchlistFilter.notOnMyServices.matches(.wanted, service: .notStreaming))
        XCTAssertFalse(CargoWatchlistFilter.notOnMyServices.matches(.wanted, service: nil))
        for progress in CargoWatchlistProgress.journey { XCTAssertTrue(CargoWatchlistFilter.all.matches(progress, service: nil)) }
        XCTAssertEqual(CargoWatchlistFilter.onPutIO.title, CargoStatusLabel.onPutIO.text)
        XCTAssertEqual(CargoWatchlistFilter.inInbox.title, CargoPipelineStep.inInbox.label.text)
    }

    func testSavedProgressFromStage() {
        XCTAssertEqual(CargoWatchlistProgress.saved(isInLibrary: true, stage: .sentToPutIO), .inLibrary)
        XCTAssertEqual(CargoWatchlistProgress.saved(isInLibrary: false, stage: nil), .wanted)
        XCTAssertEqual(CargoWatchlistProgress.saved(isInLibrary: false, stage: .downloading(progress: 0.4)), .transferring)
        XCTAssertEqual(CargoWatchlistProgress.saved(isInLibrary: false, stage: .copying(progress: nil)), .syncing)
        XCTAssertEqual(CargoWatchlistProgress.saved(isInLibrary: false, stage: .needsReview), .inInbox)
        XCTAssertEqual(CargoWatchlistProgress.saved(isInLibrary: false, stage: .unconfirmed), .submissionUncertain)
    }

    func testWatchlistSort() {
        struct Row { let title: String; let added: Date?; let year: Int?; let progress: CargoWatchlistProgress }
        let rows = [
            Row(title: "B", added: now, year: 1999, progress: .inLibrary),
            Row(title: "A", added: nil, year: 2020, progress: .wanted),
            Row(title: "C", added: now.addingTimeInterval(60), year: 2020, progress: .transferring)
        ]
        func order(_ sort: CargoWatchlistSort) -> [String] {
            sort.ordered(rows, added: \.added, year: \.year, title: \.title, progress: \.progress).map(\.title)
        }
        XCTAssertEqual(order(.added), ["C", "B", "A"])
        XCTAssertEqual(order(.year), ["A", "C", "B"])
        XCTAssertEqual(order(.title), ["A", "B", "C"])
        XCTAssertEqual(order(.status), ["A", "C", "B"])
        XCTAssertEqual(CargoWatchlistSort.allCases.map(\.title), ["Recently Added", "Year", "Title", "Status"])
    }

    // MARK: Library

    private func show(episodes: [Int: [Int]], counts: [Int: Int]?, id: String = "show") -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: id, kind: .show, title: "Severance", year: 2022, relativePath: "TV Shows/Severance", sizeBytes: 2_000_000_000,
            addedAt: now, seasonCount: episodes.count, episodeCount: episodes.values.reduce(0) { $0 + $1.count },
            episodes: episodes,
            metadata: counts.map {
                CargoRemoteTitleMetadata(
                    tmdbID: 1, imdbID: "tt1", mediaType: "tv", posterURL: nil, overview: nil, rating: nil,
                    externalURL: "", episodeCounts: $0
                )
            }
        )
    }

    private func movie(metadata: Bool = true) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "movie", kind: .movie, title: "Heat", year: 1995, relativePath: "Movies/Heat (1995)/Heat.mkv",
            sizeBytes: 1_000_000_000, addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:],
            metadata: metadata ? CargoRemoteTitleMetadata(
                tmdbID: 949, imdbID: "tt0113277", mediaType: "movie", posterURL: nil, overview: nil, rating: nil,
                externalURL: "", episodeCounts: [:]
            ) : nil
        )
    }

    private func video(videoID: String?) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "video", kind: .video, title: "Talk", year: nil, relativePath: "YouTube/Talk.mp4", sizeBytes: 0,
            addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:], videoID: videoID, channel: videoID == nil ? nil : "Channel",
            durationSeconds: 245
        )
    }

    func testLibraryDetailLineNeverShowsAPath() {
        let movieLine = CargoLibraryRowPresentation.detail(movie())
        XCTAssertTrue(movieLine.hasPrefix("Movie · 1995 · "))
        XCTAssertTrue(movieLine.contains("Added "))
        XCTAssertFalse(movieLine.contains("/"))
        let showLine = CargoLibraryRowPresentation.detail(show(episodes: [1: [1, 2]], counts: [1: 2]))
        XCTAssertTrue(showLine.hasPrefix("TV Show · 2022 · 1 season · 2 episodes · "))
        XCTAssertFalse(showLine.contains("TV Shows/"))
        XCTAssertEqual(CargoLibraryRowPresentation.detail(video(videoID: "abc")), "Channel · 4:05 · Added \(CargoTitleLine.date(now))")
        XCTAssertTrue(CargoLibraryRowPresentation.detail(video(videoID: nil)).hasPrefix("Video · 4:05"))
    }

    func testLibraryBadgeOrder() {
        let incomplete = show(episodes: [1: [1, 2], 2: [1]], counts: [1: 2, 2: 3])
        let row = CargoLibraryRowPresentation(incomplete, now: now)
        XCTAssertEqual(row.badge, .incomplete)
        XCTAssertEqual(row.notes, ["Season 2 · 1 of 3"])
        XCTAssertEqual(CargoLibraryRowPresentation(show(episodes: [1: [1, 2]], counts: [1: 2]), now: now).badge, .complete)
        XCTAssertEqual(CargoLibraryRowPresentation(movie(metadata: false), now: now).badge, .unmatched)
        XCTAssertEqual(CargoLibraryRowPresentation(movie(metadata: false), lookedUp: false, now: now).badge, .notLookedUp)
        XCTAssertNil(CargoLibraryRowPresentation(movie(metadata: false), lookedUp: nil, now: now).badge)
        XCTAssertNil(CargoLibraryRowPresentation(video(videoID: nil), now: now).badge)

        let finding = CargoHealthFinding(
            libraryItemID: "show", title: "Severance", path: "e.mkv", episode: nil,
            kind: .unreadable, message: "Cargo cannot read this file.", action: .getAnotherRelease
        )
        let health = CargoFileHealthReport(generatedAt: now, filesChecked: 1, filesWaiting: 0, findings: [finding])
        let withHealth = CargoLibraryRowPresentation(incomplete, health: health, now: now)
        XCTAssertEqual(withHealth.badge?.text, CargoHealthKind.unreadable.label)
        XCTAssertEqual(withHealth.notes, ["Season 2 · 1 of 3", "Cargo cannot read this file."])

        let trash = CargoLibraryTrashRequest(id: UUID(), libraryItemID: "show", title: "Severance", requestedAt: now, status: .failed)
        XCTAssertEqual(CargoLibraryRowPresentation(incomplete, pendingTrash: trash, health: health, now: now).badge, .trashFailed)
    }

    func testLibraryChecksAndFilter() {
        let incomplete = show(episodes: [1: [1]], counts: [1: 2])
        let unmatched = movie(metadata: false)
        let localVideo = video(videoID: nil)
        XCTAssertTrue(CargoLibraryCheck.incomplete.matches(incomplete, leavingSoonIDs: [], health: nil))
        XCTAssertFalse(CargoLibraryCheck.incomplete.matches(movie(), leavingSoonIDs: [], health: nil))
        XCTAssertTrue(CargoLibraryCheck.unmatched.matches(unmatched, leavingSoonIDs: [], health: nil))
        XCTAssertFalse(CargoLibraryCheck.unmatched.matches(localVideo, leavingSoonIDs: [], health: nil))
        XCTAssertTrue(CargoLibraryCheck.leavingSoon.matches(unmatched, leavingSoonIDs: ["movie"], health: nil))
        XCTAssertFalse(CargoLibraryCheck.health.matches(unmatched, leavingSoonIDs: [], health: nil))
        XCTAssertTrue(CargoLibraryCheck.betterVersion.matches(unmatched, leavingSoonIDs: [], health: nil, betterVersionIDs: ["movie"]))
        XCTAssertFalse(CargoLibraryCheck.betterVersion.matches(unmatched, leavingSoonIDs: [], health: nil))
        XCTAssertEqual(CargoLibraryCheck.betterVersion.title, "Better Version")

        let hidden = CargoLibraryFilter(hideWatched: true)
        XCTAssertFalse(hidden.includes(unmatched, leavingSoonIDs: [], health: nil) { false })
        XCTAssertTrue(hidden.includes(unmatched, leavingSoonIDs: [], health: nil) { true })
        // Leaving Soon lists watched titles, so Hide Watched does not apply to it.
        let leaving = CargoLibraryFilter(hideWatched: true, check: .leavingSoon)
        XCTAssertTrue(leaving.includes(unmatched, leavingSoonIDs: ["movie"], health: nil) { false })
        XCTAssertFalse(CargoLibraryFilter().isActive)
        XCTAssertEqual(CargoLibraryFilter().summary, "None")
        XCTAssertEqual(hidden.summary, CargoLibraryFilter.hideWatchedTitle)
        XCTAssertEqual(CargoLibraryCheck.allCases.map(\.title), ["Incomplete", "Unmatched", "Leaving Soon", "Health", "Better Version"])
    }

    // MARK: Theater

    private func share(status: CargoRemoteTheaterShareStatus, expires: Date?, maxViews: Int?, download: Bool) -> CargoRemoteTheaterShare {
        CargoRemoteTheaterShare(
            id: UUID(), token: "t", shareURL: "https://example.com/t", title: "Heat", subtitle: "Director's cut",
            posterURL: nil, status: status, statusLabel: status.badge.text, createdAt: now, expiresAt: expires,
            maxFullViews: maxViews, fullViews: 1, allowDownload: download, downloads: 2, maxUniqueViewers: nil,
            uniqueViewerCount: 2, blockedViewerAttempts: 0, lastAccessedAt: nil
        )
    }

    func testTheaterLineAndFilter() {
        let active = share(status: .active, expires: now.addingTimeInterval(2.5 * 86_400), maxViews: 3, download: false)
        XCTAssertEqual(
            CargoTheaterShareLine.detail(active, now: now),
            "Director's cut · Expires in 3 days · 1/3 full views · 2 viewers · Stream only"
        )
        let ended = share(status: .expired, expires: nil, maxViews: nil, download: true)
        XCTAssertEqual(CargoTheaterShareLine.detail(ended, now: now), "Director's cut · No time expiry · 1 full view · 2 viewers · 2 downloads")
        XCTAssertTrue(CargoTheaterShareLine.expiry(now.addingTimeInterval(-10), now: now).hasPrefix("Expired "))
        XCTAssertTrue(CargoTheaterFilter.active.matches(.active))
        XCTAssertFalse(CargoTheaterFilter.ended.matches(.active))
        XCTAssertTrue(CargoTheaterFilter.ended.matches(.revoked))
        XCTAssertTrue(CargoTheaterFilter.all.matches(.fileMissing))
        XCTAssertEqual(CargoTheaterFilter.allCases.map(\.title), ["All", "Active", "Ended"])
    }

    // MARK: Releases

    func testReleaseSendState() {
        func state(_ id: String, sending: String? = nil, sent: String? = nil, link: String = "magnet:x", canSend: Bool = true) -> CargoReleaseSendState {
            CargoReleaseSendState.state(releaseID: id, link: link, sendingID: sending, sentID: sent, canSend: canSend)
        }
        XCTAssertEqual(state("a"), .ready)
        XCTAssertEqual(state("a", sending: "a"), .sending)
        XCTAssertEqual(state("a", sending: "b"), .waiting)
        XCTAssertEqual(state("a", sent: "a"), .sent)
        XCTAssertEqual(state("a", link: ""), .unavailable)
        XCTAssertEqual(state("a", canSend: false), .unavailable)
        XCTAssertEqual(CargoReleaseSendState.ready.title, CargoTitleMenu.get.title)
        XCTAssertEqual(CargoReleaseSendState.sending.title, "Getting…")
        XCTAssertEqual(CargoReleaseSendState.sent.title, "Sent")
        XCTAssertTrue(CargoReleaseSendState.ready.canSend)
        XCTAssertFalse(CargoReleaseSendState.waiting.canSend)
        XCTAssertEqual(CargoReleaseSendState.failureMessage(" "), "Couldn\u{2019}t send this release")
        XCTAssertEqual(CargoReleaseSendState.failureMessage("Put.io is offline."), "Couldn\u{2019}t send this release. Put.io is offline.")
        let toast = CargoReleaseSendState.failureToast("Put.io is offline.")
        XCTAssertEqual(toast.kind, .error)
        XCTAssertEqual(toast.dismissal, .after(5))
    }

    func testReleaseLines() {
        let result = CargoRemoteSearchResult(
            id: "1", title: "Heat.1995.1080p", indexer: "YTS", link: "magnet:x", imdbID: nil, peers: 3, seeders: 40,
            size: 2_000_000_000, source: "YTS", uploadedAt: "", releaseInfo: nil
        )
        XCTAssertEqual(CargoReleaseDisplay.sourceLine(result), "YTS")
        XCTAssertTrue(CargoReleaseDisplay.numbersLine(result).hasPrefix("40 seeds · 3 peers · "))
        XCTAssertTrue(CargoReleaseDisplay.numbersLine(result, includesSeeds: false).hasPrefix("3 peers · "))
        XCTAssertEqual(CargoReleaseDisplay.chipLine(result), "")
    }

    // MARK: Leftover copy

    func testLeftoverEmptyStates() {
        XCTAssertEqual(CargoEmptyState.make(.yearReview, CargoEmptyContext(year: 2026)).title, "No watches in 2026")
        XCTAssertEqual(CargoEmptyState.make(.yearReview, CargoEmptyContext(isLoading: true)).title, "Loading the review")
        XCTAssertEqual(CargoEmptyState.make(.yearReview, CargoEmptyContext(failure: "x")).title, "No review")
        XCTAssertEqual(CargoEmptyState.make(.credits).title, "No credits found")
        XCTAssertEqual(CargoEmptyState.make(.credits, CargoEmptyContext(isFiltered: true)).title, "No matching credits")
        XCTAssertEqual(CargoEmptyState.make(.seasonEpisodes, CargoEmptyContext(season: 2)).title, "No episodes listed for Season 2.")
        XCTAssertEqual(CargoEmptyState.make(.seasonEpisodes, CargoEmptyContext(season: 0)).title, "No episodes listed for Specials.")
        XCTAssertEqual(CargoEmptyState.loadingSeason(3), "Loading Season 3…")
        XCTAssertEqual(CargoLibraryTrashRequest.Status.failed.label, "Couldn’t Move to Trash")
        XCTAssertEqual(CargoLibraryTrashRequest.Status.failed.badge.tone, .failure)
    }

    func testLeavingSoonOrderPutsTheFirstToLeaveFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let leaving = [
            CargoCleanupTitle(id: "b", title: "B", doneAt: now, leavesAt: now.addingTimeInterval(86_400), isKept: false),
            CargoCleanupTitle(id: "a", title: "A", doneAt: now, leavesAt: now.addingTimeInterval(2 * 86_400), isKept: false)
        ]
        let filter = CargoLibraryFilter(hideWatched: false, check: .leavingSoon)
        XCTAssertEqual(filter.ordered(["a", "c", "b"], id: { $0 }, leavingSoon: leaving), ["b", "a", "c"])
        XCTAssertEqual(CargoLibraryFilter().ordered(["a", "c", "b"], id: { $0 }, leavingSoon: leaving), ["a", "c", "b"])
    }

    // MARK: Releases

    private struct Release {
        let name: String
        let resolution: String
        let seeders: Int64
        let size: Int64
        let uploadedAt: String
    }

    private let releases = [
        Release(name: "a", resolution: "1080p", seeders: 10, size: 5, uploadedAt: "2026-01-02T00:00:00Z"),
        Release(name: "b", resolution: "2160p", seeders: 10, size: 9, uploadedAt: ""),
        Release(name: "c", resolution: "720p", seeders: 50, size: 5, uploadedAt: "2026-03-01T00:00:00Z"),
        Release(name: "d", resolution: "", seeders: 1, size: 7, uploadedAt: "2026-03-01T00:00:00Z")
    ]

    private func sorted(_ sort: CargoReleaseSort) -> [String] {
        sort.ordered(releases, seeders: \.seeders, size: \.size, uploadedAt: \.uploadedAt).map(\.name)
    }

    func testReleaseResolutionMapping() {
        XCTAssertEqual(CargoReleaseResolution(resolution: "2160p"), .uhd)
        XCTAssertEqual(CargoReleaseResolution(resolution: "4K"), .uhd)
        XCTAssertEqual(CargoReleaseResolution(resolution: " 1080p "), .fullHD)
        XCTAssertEqual(CargoReleaseResolution(resolution: "720p"), .hd)
        XCTAssertEqual(CargoReleaseResolution(resolution: "480p"), .sd)
        XCTAssertEqual(CargoReleaseResolution(resolution: "576p"), .sd)
        XCTAssertEqual(CargoReleaseResolution(resolution: "SD"), .sd)
        XCTAssertNil(CargoReleaseResolution(resolution: ""))
        XCTAssertNil(CargoReleaseResolution(resolution: "HDTV"))
    }

    func testReleaseFilterAvailableHoldsOnlyTheResultsResolutions() {
        let available = CargoReleaseFilter.available(in: releases, resolution: \.resolution)
        XCTAssertEqual(available.map(\.title), ["All", "2160p", "1080p", "720p"])
        XCTAssertEqual(CargoReleaseFilter.available(in: [Release](), resolution: \.resolution), [.all])
        let unknown = [Release(name: "x", resolution: "", seeders: 0, size: 0, uploadedAt: "")]
        XCTAssertEqual(CargoReleaseFilter.available(in: unknown, resolution: \.resolution), [.all])
    }

    func testReleaseFilterKeepsOrderAndDropsOthers() {
        XCTAssertEqual(CargoReleaseFilter.all.filtered(releases, resolution: \.resolution).map(\.name), ["a", "b", "c", "d"])
        XCTAssertEqual(CargoReleaseFilter.resolution(.fullHD).filtered(releases, resolution: \.resolution).map(\.name), ["a"])
        XCTAssertEqual(CargoReleaseFilter(id: "uhd"), .resolution(.uhd))
        XCTAssertEqual(CargoReleaseFilter(id: "all"), .all)
        XCTAssertNil(CargoReleaseFilter(id: "nope"))
    }

    func testReleaseSortsKeepTiesInIncomingOrder() {
        XCTAssertEqual(sorted(.best), ["a", "b", "c", "d"])
        XCTAssertEqual(sorted(.seeders), ["c", "a", "b", "d"])
        XCTAssertEqual(sorted(.size), ["b", "d", "a", "c"])
        XCTAssertEqual(sorted(.date), ["c", "d", "a", "b"])
        XCTAssertEqual(CargoReleaseSort.allCases.map(\.title), ["Best", "Seeders", "Size", "Date"])
    }

    // MARK: Files, Inbox, History, search (cargo#439)

    func testPutIOFileRows() {
        let folder = CargoPutIOFileRowPresentation(kind: .folder, sizeBytes: 0)
        XCTAssertEqual(folder.detail, "Folder")
        XCTAssertNil(folder.badge)
        let media = CargoPutIOFileRowPresentation(kind: .media, sizeBytes: 2_000_000_000, jobBadge: .running)
        XCTAssertEqual(media.detail, CargoDiskText.bytes(2_000_000_000))
        XCTAssertEqual(media.badge, .running)
        XCTAssertEqual(CargoPutIOFileRowPresentation(kind: .media, sizeBytes: 1, jobBadge: .running, isDeleted: true).badge, .deleted)
        XCTAssertNil(CargoPutIOFileRowPresentation(kind: .media, sizeBytes: 1).badge)
        XCTAssertEqual(CargoPutIOFileRowPresentation(kind: .archive, sizeBytes: 5_000).badge, .archive)
        XCTAssertEqual(CargoPutIOFileRowPresentation(kind: .archive, sizeBytes: 5_000, extractionRequested: true).badge, .extracting)
        XCTAssertFalse(CargoPutIOFileRowPresentation(kind: .archive, sizeBytes: 5_000).detail.isEmpty)
    }

    func testInboxRows() {
        let running = CargoInboxRowPresentation.job(destination: nil, errorMessage: "Disk full", badge: .running)
        XCTAssertEqual(running.lines, [])
        XCTAssertEqual(running.error, "Disk full")
        XCTAssertEqual(CargoInboxRowPresentation.job(destination: "Movies/Dune", errorMessage: "", badge: .running).lines, ["→ Movies/Dune"])
        XCTAssertNil(CargoInboxRowPresentation.job(destination: nil, errorMessage: "", badge: .running).error)

        let ready = CargoInboxRowPresentation.waiting(destination: "Movies/Dune", canOrganize: true, reason: nil, isTracked: true)
        XCTAssertEqual(ready.lines, ["→ Movies/Dune"])
        XCTAssertEqual(ready.badge, CargoPipelineStep.inInbox.label)
        let review = CargoInboxRowPresentation.waiting(destination: nil, canOrganize: false, reason: "No year", isTracked: false)
        XCTAssertEqual(review.lines, ["Review manually · No year", "Not tracked by Cargo"])
        XCTAssertEqual(review.badge, .needsReview)
        XCTAssertEqual(CargoInboxRowPresentation.waiting(destination: nil, canOrganize: false, reason: nil, isTracked: true).lines, ["Review manually"])
        XCTAssertEqual(CargoInboxRowPresentation.waiting(destination: nil, canOrganize: true, reason: nil, isTracked: false).lines, ["Not tracked by Cargo"])
        XCTAssertEqual(
            CargoInboxRowPresentation.waiting(destination: "x", canOrganize: true, reason: nil, isTracked: true, exists: false).badge,
            .fileMissing
        )

        XCTAssertEqual(CargoInboxRowPresentation.organized(destination: "Movies/Dune").lines, ["→ Movies/Dune"])
        XCTAssertEqual(CargoInboxRowPresentation.organized(destination: nil).lines, ["Destination unavailable"])
        XCTAssertEqual(CargoInboxRowPresentation.organized(destination: nil).badge, CargoPipelineStep.completed.label)
    }

    func testHistoryRows() {
        let date = now.addingTimeInterval(-7_200)
        let info = CargoHistoryRowPresentation(title: "Sync", detail: "Started", date: date, kind: .info)
        XCTAssertEqual(info.detail, "Started")
        XCTAssertEqual(info.date, date)
        XCTAssertEqual(info.copyText, "Sync · Started")
        XCTAssertNil(info.badge)
        XCTAssertNil(info.titleTone)
        let success = CargoHistoryRowPresentation(title: "Sync", detail: "Done", date: date, kind: .success)
        XCTAssertEqual(success.badge, .ok)
        XCTAssertNil(success.titleTone)
        let warning = CargoHistoryRowPresentation(title: "Sync", detail: "Slow", date: date, kind: .warning)
        XCTAssertEqual(warning.badge, .warning)
        XCTAssertEqual(warning.titleTone, .warning)
        let failure = CargoHistoryRowPresentation(title: "Sync", detail: "", date: date, kind: .failure)
        XCTAssertEqual(failure.badge, CargoPipelineStep.failed.label)
        XCTAssertEqual(failure.titleTone, .failure)
        XCTAssertEqual(failure.detail, "")
        XCTAssertEqual(failure.copyText, "Sync")
    }

    func testSearchHitLinesAndImportedWatchlistLine() {
        XCTAssertEqual(CargoSearchHitLine.findReleases, "Find Releases")
        XCTAssertEqual(CargoSearchHitLine.library(noun: "Movie"), "Library · Movie")
        XCTAssertEqual(CargoSearchHitLine.watchlist(status: .onWatchlist), "Watchlist · On Watchlist")
        XCTAssertEqual(CargoWatchlistRowLine.imported(year: 2022, titleType: "TV Series"), "2022 · TV Series")
        XCTAssertEqual(CargoWatchlistRowLine.imported(year: nil, titleType: "Movie"), "Movie")
        XCTAssertEqual(CargoWatchlistRowLine.imported(year: 2022, titleType: nil, extras: ["Wanted"]), "2022 · Wanted")
        XCTAssertEqual(CargoWatchlistRowLine.imported(year: nil, titleType: nil), "")
        XCTAssertEqual(CargoWatchlistRowLine.imported(year: nil, titleType: nil, imdbID: "tt1"), "tt1")
        XCTAssertEqual(
            CargoWatchlistRowLine.imported(year: 2022, titleType: "Movie", addedAt: now, imdbID: "tt1"),
            "2022 · Movie · Added " + CargoTitleLine.date(now)
        )
    }

    func testInboxDestinationIsNeverAbsolute() {
        let root = "/Volumes/SSD/Library"
        let inRoot = CargoInboxRowPresentation.organized(destination: root + "/Movies/Dune", libraryRoot: root).lines[0]
        XCTAssertEqual(inRoot, "→ Movies/Dune")
        let none = CargoInboxRowPresentation.organized(destination: "/Volumes/SSD/Other/Movies/Dune").lines[0]
        XCTAssertFalse(none.hasPrefix("→ /"))
        XCTAssertLessThanOrEqual(none.dropFirst(2).split(separator: "/").count, 2)
        let job = CargoInboxRowPresentation.job(destination: "/a/b/c/d", errorMessage: nil, badge: .running).lines[0]
        XCTAssertEqual(job, "→ c/d")
        let waiting = CargoInboxRowPresentation.waiting(
            destination: root + "/TV/Show", libraryRoot: root, canOrganize: true, reason: nil, isTracked: true
        ).lines[0]
        XCTAssertEqual(waiting, "→ TV/Show")    }
}

final class CargoHomeFollowingTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func series(_ name: String, paused: Bool = false) -> CargoRemoteSubscription {
        CargoRemoteSubscription(
            id: UUID(), kind: .series(imdbID: "tt" + name, tmdbID: name.count, title: name, year: nil),
            paused: paused, createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func entry(_ subscription: CargoRemoteSubscription, airDate: String, ended: Bool = false) -> CargoRemoteSubscriptionSchedule {
        CargoRemoteSubscriptionSchedule(
            subscriptionID: subscription.id, imdbID: "tt1", tmdbID: 1, title: "x", year: nil, posterURL: nil,
            showStatus: ended ? "Ended" : "Returning Series", season: 1, episode: 5, episodeTitle: nil,
            airDate: airDate, status: .scheduled, paused: false, scheduleUpdatedAt: nil
        )
    }

    func testOnlyUpcomingUnpausedSeriesAppearSoonestFirst() {
        let later = series("Later"), soon = series("Soon"), old = series("Old"), recent = series("Recent")
        let paused = series("Paused", paused: true)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))!
        let titles = CargoHomeFollowing.titles(
            subscriptions: [old, later, recent, paused, soon],
            schedule: [
                entry(later, airDate: "2027-01-14"), entry(soon, airDate: "2026-12-18"),
                entry(old, airDate: "2024-01-01", ended: true), entry(recent, airDate: "2026-12-01"),
                entry(paused, airDate: "2026-12-18")
            ],
            now: now, calendar: calendar, locale: Locale(identifier: "en_GB")
        )
        XCTAssertEqual(titles.map(\.hit.title), ["Soon", "Later"])
        XCTAssertEqual(titles.map(\.line), ["S1 E5 · Tomorrow", "S1 E5 · 14 Jan"])
    }
}
