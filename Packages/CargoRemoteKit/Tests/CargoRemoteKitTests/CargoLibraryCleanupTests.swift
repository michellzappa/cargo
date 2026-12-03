import XCTest
@testable import CargoRemoteKit

final class CargoLibraryCleanupTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private lazy var settings = CargoCleanupSettings(enabled: true, waitDays: 30, cleanupActiveSince: at(-1000))

    private let heat = CargoPersonalTitle(mediaType: .movie, tmdbID: 949, imdbID: "tt0113277", title: "Heat", year: 1995)
    private let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 95396, imdbID: "tt11280740", title: "Severance", year: 2022)

    private func movieItem() -> CargoCleanupLibraryItem {
        .init(id: "movie:Heat (1995)", title: "Heat", personalTitle: heat)
    }

    private func showItem(_ episodes: [Int: [Int]] = [1: [1, 2]]) -> CargoCleanupLibraryItem {
        .init(id: "show:Severance (2022)", title: "Severance", personalTitle: show, episodes: episodes)
    }

    private func at(_ days: Double) -> Date { base.addingTimeInterval(days * day) }

    private func watch(
        _ catalog: inout CargoPersonalCatalog, _ title: CargoPersonalTitle, _ episode: CargoPersonalEpisode? = nil,
        by audience: CargoAudienceID, on date: Date
    ) {
        catalog.viewingHistory.insert(
            CargoViewingEvent(id: UUID(), title: title, episode: episode, watchedAt: date, source: .playback, audience: audience),
            at: 0
        )
        if let index = catalog.entries.firstIndex(where: { $0.matches(title: title, episode: episode) }) {
            catalog.entries[index].markWatched(by: audience)
            catalog.entries[index].updatedAt = date
        } else {
            catalog.entries.append(.init(title: title, episode: episode, isWatched: true, audiences: [audience], updatedAt: date))
        }
    }

    private func report(
        _ items: [CargoCleanupLibraryItem], _ catalog: CargoPersonalCatalog, now: Date? = nil,
        settings: CargoCleanupSettings? = nil, available: Bool? = true
    ) -> CargoCleanupReport {
        CargoLibraryCleanup.evaluate(
            items: items, catalog: catalog, settings: settings ?? self.settings, now: now ?? at(100), libraryAvailable: available
        )
    }

    // MARK: Audiences

    func testMovieWatchedByMeIsDone() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(10))
        let result = report([movieItem()], catalog)
        XCTAssertEqual(result.titles.count, 1)
        XCTAssertEqual(result.titles[0].doneAt, at(10))
        XCTAssertEqual(result.titles[0].leavesAt, at(40))
    }

    func testTitleNobodyStartedIsNeverDone() {
        let result = report([movieItem(), showItem()], CargoPersonalCatalog())
        XCTAssertTrue(result.titles.isEmpty)
    }

    func testEntryWithoutEventDoesNotCount() {
        var catalog = CargoPersonalCatalog()
        catalog.entries = [.init(title: heat, episode: nil, isWatched: true, updatedAt: at(10))]
        XCTAssertTrue(report([movieItem()], catalog).titles.isEmpty)
    }

    func testItemWithoutTitleMatchIsNeverDone() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(10))
        let unmatched = CargoCleanupLibraryItem(id: "movie:Heat", title: "Heat", personalTitle: nil)
        XCTAssertTrue(report([unmatched], catalog).titles.isEmpty)
    }

    func testPartnerStartedAndNotFinishedBlocks() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(10))
        // The partner started the title. The event is there, the watch state is not.
        catalog.viewingHistory.append(CargoViewingEvent(
            id: UUID(), title: heat, episode: nil, watchedAt: at(12), source: .playback, audience: .partner
        ))
        XCTAssertTrue(report([movieItem()], catalog).titles.isEmpty)
        watch(&catalog, heat, by: .partner, on: at(20))
        let result = report([movieItem()], catalog)
        XCTAssertEqual(result.titles.first?.doneAt, at(20))
    }

    func testTogetherCoversBothSoloAudiences() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(5))
        watch(&catalog, heat, by: .together, on: at(8))
        catalog.viewingHistory.append(CargoViewingEvent(
            id: UUID(), title: heat, episode: nil, watchedAt: at(2), source: .playback, audience: .partner
        ))
        // Partner started alone, then finished together with me. Together covers the partner.
        let result = report([movieItem()], catalog)
        XCTAssertEqual(result.titles.first?.doneAt, at(8))
    }

    func testSoloWatchDoesNotFinishTheSharedAudience() {
        var catalog = CargoPersonalCatalog()
        catalog.viewingHistory.append(CargoViewingEvent(
            id: UUID(), title: heat, episode: nil, watchedAt: at(3), source: .playback, audience: .together
        ))
        watch(&catalog, heat, by: .me, on: at(10))
        XCTAssertTrue(report([movieItem()], catalog).titles.isEmpty)
    }

    func testDoneDateIsTheLastFinishingEvent() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(10))
        watch(&catalog, heat, by: .partner, on: at(25))
        XCTAssertEqual(report([movieItem()], catalog).titles.first?.doneAt, at(25))
    }

    // MARK: Series

    func testSeriesNeedsEveryEpisodeOnTheSSD() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, show, .init(season: 1, episode: 1), by: .me, on: at(10))
        XCTAssertTrue(report([showItem()], catalog).titles.isEmpty)
        watch(&catalog, show, .init(season: 1, episode: 2), by: .me, on: at(12))
        XCTAssertEqual(report([showItem()], catalog).titles.first?.doneAt, at(12))
    }

    func testNewEpisodeOnTheSSDReopensASeries() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, show, .init(season: 1, episode: 1), by: .me, on: at(10))
        watch(&catalog, show, .init(season: 1, episode: 2), by: .me, on: at(12))
        XCTAssertFalse(report([showItem()], catalog).titles.isEmpty)
        XCTAssertTrue(report([showItem([1: [1, 2, 3]])], catalog).titles.isEmpty)
    }

    func testEpisodesNotOnTheSSDDoNotCount() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, show, .init(season: 1, episode: 1), by: .me, on: at(10))
        watch(&catalog, show, .init(season: 1, episode: 2), by: .me, on: at(11))
        watch(&catalog, show, .init(season: 2, episode: 1), by: .me, on: at(20))
        // Season 2 left the SSD already. It does not block.
        let result = report([showItem([1: [1, 2]])], catalog)
        XCTAssertEqual(result.titles.first?.doneAt, at(11))
    }

    func testSeriesNeedsEachStartedAudience() {
        var catalog = CargoPersonalCatalog()
        for episode in 1...2 { watch(&catalog, show, .init(season: 1, episode: episode), by: .me, on: at(Double(episode))) }
        watch(&catalog, show, .init(season: 1, episode: 1), by: .partner, on: at(5))
        XCTAssertTrue(report([showItem()], catalog).titles.isEmpty)
        watch(&catalog, show, .init(season: 1, episode: 2), by: .partner, on: at(9))
        XCTAssertEqual(report([showItem()], catalog).titles.first?.doneAt, at(9))
    }

    func testSeriesWithNoEpisodesOnTheSSDIsNeverDone() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, show, by: .me, on: at(10))
        XCTAssertTrue(report([showItem([:])], catalog).titles.isEmpty)
    }

    func testWholeSeriesEventCoversEveryEpisode() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, show, by: .me, on: at(10))
        for episode in 1...2 {
            catalog.entries.append(.init(title: show, episode: .init(season: 1, episode: episode), isWatched: true, updatedAt: at(10)))
        }
        XCTAssertEqual(report([showItem()], catalog).titles.first?.doneAt, at(10))
    }

    // MARK: Keep, days, off, offline

    func testKeepBlocksTheMove() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(10))
        XCTAssertTrue(catalog.setKeepForever(heat, true))
        XCTAssertFalse(catalog.setKeepForever(heat, true))
        let result = report([movieItem()], catalog, now: at(500))
        XCTAssertEqual(result.titles.first?.isKept, true)
        XCTAssertTrue(result.due(at: at(500)).isEmpty)
        XCTAssertTrue(result.leavingSoon(at: at(500)).isEmpty)
        XCTAssertEqual(result.pageLine(forLibraryItem: movieItem().id), "Kept forever.")
        XCTAssertTrue(catalog.setKeepForever(heat, false))
        XCTAssertEqual(report([movieItem()], catalog, now: at(500)).due(at: at(500)).count, 1)
    }

    func testKeepFoundFromAnyKeyOfTheTitle() {
        var catalog = CargoPersonalCatalog()
        catalog.setKeepForever(heat, true)
        XCTAssertTrue(catalog.isKept(CargoPersonalTitle(mediaType: .movie, tmdbID: nil, imdbID: "tt0113277", title: "Heat", year: nil)))
        XCTAssertTrue(catalog.isKept(CargoPersonalTitle(mediaType: .movie, tmdbID: 949, imdbID: nil, title: "Heat", year: nil)))
    }

    func testWaitDaysBoundary() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(0))
        let result = report([movieItem()], catalog)
        XCTAssertTrue(result.due(at: at(29.9)).isEmpty)
        XCTAssertEqual(result.due(at: at(30)).count, 1)
        let short = report([movieItem()], catalog, settings: .init(enabled: true, waitDays: 7, cleanupActiveSince: at(-1000)))
        XCTAssertEqual(short.titles.first?.leavesAt, at(7))
    }

    func testLeavingSoonWindowIsSevenDays() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(0))
        let result = report([movieItem()], catalog)
        XCTAssertTrue(result.leavingSoon(at: at(22.9)).isEmpty)
        XCTAssertEqual(result.leavingSoon(at: at(23)).count, 1)
        // An overdue title stays on the list until it goes.
        XCTAssertEqual(result.leavingSoon(at: at(60)).count, 1)
        XCTAssertEqual(result.badge(forLibraryItem: movieItem().id, now: at(60)), "Leaving soon")
        XCTAssertEqual(result.pageLine(forLibraryItem: movieItem().id, now: at(23))?.hasPrefix("Leaves the SSD on"), true)
    }

    func testLeavingSoonNoticeNamesEachTitleOnce() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(0))
        let result = report([movieItem()], catalog)
        XCTAssertNil(result.leavingSoonNotice(at: at(22), alreadyNoticed: []))
        let notice = result.leavingSoonNotice(at: at(24), alreadyNoticed: [])
        XCTAssertEqual(notice?.body, "1 title leaves the SSD next week: \(movieItem().title)")
        XCTAssertEqual(notice?.titleIDs, [movieItem().id])
        XCTAssertNil(result.leavingSoonNotice(at: at(24), alreadyNoticed: [movieItem().id]))
        // A due title is for History, not for the notice.
        XCTAssertNil(result.leavingSoonNotice(at: at(31), alreadyNoticed: []))
    }

    func testCanKeepOnlyForDoneTitleThatIsNotKept() {
        var catalog = CargoPersonalCatalog()
        let open = report([movieItem()], catalog)
        XCTAssertFalse(open.canKeep(forLibraryItem: movieItem().id))
        watch(&catalog, heat, by: .me, on: at(0))
        XCTAssertTrue(report([movieItem()], catalog).canKeep(forLibraryItem: movieItem().id))
    }

    func testOfflineLibraryNeverGivesDueTitles() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(0))
        for available in [false, nil] as [Bool?] {
            let result = report([movieItem()], catalog, now: at(500), available: available)
            XCTAssertTrue(result.libraryOffline)
            XCTAssertTrue(result.due(at: at(500)).isEmpty)
        }
        XCTAssertEqual(report([movieItem()], catalog, now: at(500)).due(at: at(500)).count, 1)
    }

    func testOffSwitchGivesNothingDue() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(0))
        let result = report([movieItem()], catalog, now: at(500), settings: .init(enabled: false, waitDays: 30))
        XCTAssertTrue(result.due(at: at(500)).isEmpty)
        XCTAssertTrue(result.leavingSoon(at: at(500)).isEmpty)
        XCTAssertNil(result.pageLine(forLibraryItem: movieItem().id, now: at(500)))
        XCTAssertEqual(result.summaryLine(at: at(500)), "Clean-up is off.")
    }

    func testSettingsClampAndDecodeDefaults() throws {
        XCTAssertEqual(CargoCleanupSettings(enabled: true, waitDays: 0).waitDays, 1)
        XCTAssertEqual(CargoCleanupSettings(enabled: true, waitDays: 9_999).waitDays, 365)
        let empty = try JSONDecoder().decode(CargoCleanupSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, CargoCleanupSettings(enabled: true, waitDays: 30))
    }

    func testReportRoundTrips() throws {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(0))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let original = report([movieItem()], catalog)
        XCTAssertEqual(try decoder.decode(CargoCleanupReport.self, from: encoder.encode(original)), original)
    }

    // MARK: Wire

    func testCatalogWithoutKeepFieldDecodes() throws {
        let catalog = try JSONDecoder().decode(CargoPersonalCatalog.self, from: Data(#"{"entries":[],"viewingHistory":[]}"#.utf8))
        XCTAssertTrue(catalog.keepForever.isEmpty)
    }

    func testKeepChangeAndCleanupCommandRoundTrip() throws {
        let change = CargoRemoteCommand.editPersonalCatalog(.setKeepForever(title: heat, keep: true))
        XCTAssertEqual(try JSONDecoder().decode(CargoRemoteCommand.self, from: JSONEncoder().encode(change)), change)
        let run = CargoRemoteCommand.runLibraryCleanup
        XCTAssertEqual(try JSONDecoder().decode(CargoRemoteCommand.self, from: JSONEncoder().encode(run)), run)
    }

    func testTitleStateCarriesKeep() throws {
        var catalog = CargoPersonalCatalog()
        catalog.setKeepForever(heat, true)
        let index = CargoTitleStateIndex(personalCatalog: catalog)
        XCTAssertTrue(index.state(for: try XCTUnwrap(heat.ref)).isKept)
        var state = CargoTitleState(ref: try XCTUnwrap(heat.ref), libraryItemIDs: ["a"])
        XCTAssertEqual(CargoTitleMenu.items(for: state).map(\.title).suffix(3), ["Copy", "Keep Forever", "Trash"])
        state.isKept = true
        XCTAssertTrue(CargoTitleMenu.items(for: state).map(\.title).contains("Allow Clean-up"))
        state.libraryItemIDs = []
        XCTAssertFalse(CargoTitleMenu.items(for: state).map(\.action).contains(.keep))
    }

    // MARK: Advisor text

    func testAdvisorSentenceHandlesOneTitle() {
        let max = CargoTitleOffer(providerID: 1899, name: "Max", kind: .stream)
        let result = CargoServiceAdvisor.report(
            region: "NL", titles: [.init(key: "tmdb:tv:3", offers: [max])], unchecked: 0,
            mine: [CargoMyService(providerID: 8, name: "Netflix")]
        )
        XCTAssertTrue(result.suggestions.contains("1 title from your Watchlist is not on your services."))
        let two = CargoServiceAdvisor.report(
            region: "NL", titles: [.init(key: "tmdb:tv:3", offers: [max]), .init(key: "tmdb:tv:4", offers: [max])],
            unchecked: 0, mine: [CargoMyService(providerID: 8, name: "Netflix")]
        )
        XCTAssertTrue(two.suggestions.contains("2 titles from your Watchlist are not on your services."))
    }

    // MARK: Grace period

    func testOldDoneDateWaitsFromActiveSince() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(-200))
        let active = CargoCleanupSettings(enabled: true, waitDays: 30, cleanupActiveSince: at(100))
        let result = report([movieItem()], catalog, now: at(100), settings: active)
        XCTAssertEqual(result.titles[0].doneAt, at(-200))
        XCTAssertEqual(result.titles[0].leavesAt, at(130))
        XCTAssertTrue(result.due(at: at(100)).isEmpty)
        XCTAssertEqual(result.due(at: at(130)).count, 1)
    }

    func testReEnableStartsNewGracePeriod() {
        var settings = CargoCleanupSettings(enabled: true, waitDays: 30)
        XCTAssertTrue(settings.syncActiveSince(now: at(10)))
        XCTAssertEqual(settings.cleanupActiveSince, at(10))
        XCTAssertFalse(settings.syncActiveSince(now: at(20)))
        settings.enabled = false
        XCTAssertTrue(settings.syncActiveSince(now: at(30)))
        XCTAssertNil(settings.cleanupActiveSince)
        settings.enabled = true
        XCTAssertTrue(settings.syncActiveSince(now: at(60)))
        XCTAssertEqual(settings.cleanupActiveSince, at(60))
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(5))
        let result = report([movieItem()], catalog, now: at(60), settings: settings)
        XCTAssertEqual(result.titles[0].leavesAt, at(90))
    }

    func testRecentWatchAfterActiveSinceUsesDoneDate() {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(50))
        let active = CargoCleanupSettings(enabled: true, waitDays: 30, cleanupActiveSince: at(10))
        XCTAssertEqual(report([movieItem()], catalog, settings: active).titles[0].leavesAt, at(80))
    }

    func testMissingActiveSinceCountsFromNowAndOldStateDecodes() throws {
        var catalog = CargoPersonalCatalog()
        watch(&catalog, heat, by: .me, on: at(-200))
        let result = report([movieItem()], catalog, now: at(100), settings: .init(enabled: true, waitDays: 30))
        XCTAssertEqual(result.titles[0].leavesAt, at(130))
        let old = try JSONDecoder().decode(CargoCleanupSettings.self, from: Data(#"{"enabled":true,"waitDays":30}"#.utf8))
        XCTAssertNil(old.cleanupActiveSince)
    }
}
