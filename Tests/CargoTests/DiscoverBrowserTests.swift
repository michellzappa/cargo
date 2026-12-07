import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
final class DiscoverBrowserTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "DiscoverBrowserTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeBrowser(_ defaults: UserDefaults? = nil) -> CargoDiscoverBrowser {
        CargoDiscoverBrowser(defaults: defaults ?? makeDefaults(), currentYear: 2026)
    }

    func testQueryBuildsFromKindSourceFiltersAndSearch() {
        let browser = makeBrowser()
        browser.select(.topRated)
        browser.setGenre(id: 35, name: "Comedy")
        browser.setYear(.twentyTens)
        browser.setMinRating(7)
        browser.setHideInLibrary(true)
        browser.searchText = "heat"
        let query = browser.query(page: 3)
        XCTAssertEqual(query.kind, .movie)
        XCTAssertEqual(query.source, .topRated)
        XCTAssertEqual(query.filters.genreID, 35)
        XCTAssertEqual(query.filters.yearFrom, 2010)
        XCTAssertEqual(query.filters.yearTo, 2019)
        XCTAssertEqual(query.filters.minRating, 7)
        XCTAssertTrue(query.filters.hideInLibrary)
        XCTAssertEqual(query.searchText, "heat")
        XCTAssertEqual(query.page, 3)
        XCTAssertNotNil(query.validated())
    }

    func testChartFallsBackToTrendingWhenKindSwitchesToTV() {
        let browser = makeBrowser()
        browser.select(.chart(.imdbTop250))
        browser.setMinRating(8)
        browser.setKind(.tv)
        XCTAssertEqual(browser.kind, .tv)
        XCTAssertEqual(browser.source, .trending)
        XCTAssertEqual(browser.filters.minRating, 8)
        XCTAssertFalse(browser.sourceGroups.contains { $0.title == "Charts" })
        browser.select(.chart(.yts))
        XCTAssertEqual(browser.source, .trending)
    }

    func testLastSourceIsRememberedPerKind() {
        let defaults = makeDefaults()
        let browser = makeBrowser(defaults)
        browser.select(.chart(.rottenTomatoes))
        browser.setKind(.tv)
        browser.select(.new)
        browser.setKind(.movie)
        XCTAssertEqual(browser.source, .chart(.rottenTomatoes))
        browser.setKind(.tv)
        XCTAssertEqual(browser.source, .new)
        let fresh = CargoDiscoverBrowser(kind: .movie, defaults: defaults, currentYear: 2026)
        XCTAssertEqual(fresh.source, .chart(.rottenTomatoes))
    }

    func testNewIsOnlyOfferedForTVAndAnOldMovieSelectionFallsBack() throws {
        let defaults = makeDefaults()
        defaults.set(try JSONEncoder().encode(CargoDiscoverQuerySource.new),
                     forKey: CargoDiscoverBrowser.defaultsKeyPrefix + CargoDiscoverKind.movie.rawValue)
        let browser = makeBrowser(defaults)
        XCTAssertEqual(browser.source, .trending)
        XCTAssertFalse(browser.sourceGroups.flatMap(\.items).contains { $0.source == .new })

        browser.setKind(.tv)
        XCTAssertTrue(browser.sourceGroups.flatMap(\.items).contains { $0.source == .new })
        browser.select(.new)
        XCTAssertEqual(browser.source, .new)
        browser.setKind(.movie)
        XCTAssertEqual(browser.source, .trending)
    }

    func testBrowseSourceSurvivesKindSwitchAndIsNotRemembered() {
        let defaults = makeDefaults()
        let browser = makeBrowser(defaults)
        browser.select(.person(id: 287, name: "Brad Pitt"))
        browser.setKind(.tv)
        XCTAssertEqual(browser.source, .person(id: 287, name: "Brad Pitt"))
        XCTAssertEqual(browser.sourceGroups.last?.title, "Browse")
        let fresh = CargoDiscoverBrowser(kind: .movie, defaults: defaults, currentYear: 2026)
        XCTAssertEqual(fresh.source, .trending)
    }

    func testStreamerMenuComesFromLoadedList() {
        let browser = makeBrowser()
        XCTAssertFalse(browser.sourceGroups.contains { $0.title == "Streamers" })
        browser.setStreamers([CargoDiscoverStreamer(providerID: 8, name: "Netflix", logoURL: nil)], for: .movie)
        let group = browser.sourceGroups.first { $0.title == "Streamers" }
        XCTAssertEqual(group?.items.map(\.title), ["Netflix"])
        browser.select(.streamer(providerID: 8, name: "Netflix"))
        XCTAssertEqual(browser.heading, "Movies on Netflix")
        browser.setStreamers([], for: .tv)
        browser.setStreamers([CargoDiscoverStreamer(providerID: 337, name: "Disney+", logoURL: nil)], for: .tv)
        browser.setKind(.tv)
        XCTAssertEqual(browser.source, .trending)
    }

    func testChipsListSourceAndFiltersAndRemoveEach() {
        let browser = makeBrowser()
        XCTAssertTrue(browser.chips.isEmpty)
        XCTAssertFalse(browser.hasActiveState)
        browser.select(.chart(.trakt))
        browser.setGenre(id: 18, name: "Drama")
        browser.setYear(.lastFiveYears)
        browser.setMinRating(6)
        browser.setHideInLibrary(true)
        browser.setHideOnWatchlist(true)
        XCTAssertEqual(
            browser.chips.map(\.label),
            ["Trakt", "Drama", "Last 5 years", "Rating 6+", "Hide in Library", "Hide on Watchlist"]
        )
        XCTAssertEqual(browser.query().filters.yearFrom, 2022)
        for chip in browser.chips { browser.remove(chip) }
        XCTAssertTrue(browser.chips.isEmpty)
        XCTAssertEqual(browser.source, .trending)
        XCTAssertTrue(browser.filters.isEmpty)
    }

    func testClearResetsSourceAndFiltersButKeepsSearchText() {
        let browser = makeBrowser()
        browser.select(.new)
        browser.setMinRating(7)
        browser.searchText = "alien"
        browser.clear()
        XCTAssertEqual(browser.source, .trending)
        XCTAssertTrue(browser.filters.isEmpty)
        XCTAssertEqual(browser.searchText, "alien")
    }

    func testGenreFilterDropsWhenKindHasNoSuchGenre() {
        let browser = makeBrowser()
        browser.setGenres([
            CargoIMDbLiteGenre(id: 28, name: "Action", mediaTypes: [.movie]),
            CargoIMDbLiteGenre(id: 18, name: "Drama", mediaTypes: [.movie, .tv])
        ])
        browser.setGenre(id: 28, name: "Action")
        browser.setKind(.tv)
        XCTAssertNil(browser.filters.genreID)
        browser.setGenre(id: 18, name: "Drama")
        browser.setKind(.movie)
        XCTAssertEqual(browser.filters.genreID, 18)
        XCTAssertEqual(browser.kindGenres.map(\.id), [28, 18])
    }

    func testHeadingsAndEmptyText() {
        let browser = makeBrowser()
        XCTAssertEqual(browser.heading, "Trending Movies")
        browser.setKind(.tv)
        XCTAssertEqual(browser.heading, "Trending TV")
        browser.select(.company(CargoIMDbLiteCompany(id: 41077, name: "A24", logoURL: nil, originCountry: "US")))
        XCTAssertEqual(browser.heading, "A24")
        browser.searchText = " dune "
        XCTAssertEqual(browser.heading, "Results for \"dune\"")
        XCTAssertEqual(browser.emptyDetail, "No results for \"dune\".")
    }

    func testNewFiltersChipsSavedViewsCustomNetworksAndMyServicesSplit() {
        let browser = makeBrowser()
        browser.setRegion("NL")
        browser.setMyServices([CargoMyService(providerID: 337, name: "Disney+", logoURL: nil)])
        browser.setStreamers([
            CargoDiscoverStreamer(providerID: 8, name: "Netflix", logoURL: nil),
            CargoDiscoverStreamer(providerID: 337, name: "Disney+", logoURL: nil)
        ], for: .movie)
        XCTAssertEqual(browser.splitStreamers.mine.map(\.providerID), [337])
        XCTAssertEqual(browser.splitStreamers.others.map(\.providerID), [8])
        XCTAssertEqual(browser.sourceGroups.first { $0.title == "Streamers" }?.items.map(\.title), ["Disney+", "Netflix"])
        XCTAssertTrue(browser.sourceGroups.first?.items.contains { $0.source == .myServices } == true)

        browser.setMyServices([])
        XCTAssertFalse(browser.sourceGroups.first?.items.contains { $0.source == .myServices } == true)

        browser.setCustomNetworks([CargoTVNetwork(id: 14, name: "PBS")])
        XCTAssertTrue(browser.networkCountries.flatMap(\.networks).contains(CargoTVNetwork(id: 14, name: "PBS")))

        browser.select(.free)
        browser.setKeyword(id: 4379, name: "time travel")
        browser.setRuntime(.feature90to150)
        browser.setOriginalLanguage("fr")
        browser.setOriginCountry("FR")
        browser.setFreeOnly(true)
        browser.setSortBy(.rating)
        XCTAssertEqual(
            browser.chips.map(\.label),
            ["Free to watch", "time travel", "90 to 150 min", "French", "France", "Free to watch", "Sort: Highest rated"]
        )
        for chip in browser.chips { browser.remove(chip) }
        XCTAssertTrue(browser.chips.isEmpty)

        let saved = CargoSavedDiscoverView(
            id: "docs-fr",
            name: "French Sci-Fi",
            query: CargoDiscoverQuery(
                kind: .tv,
                source: .topRated,
                filters: .init(originalLanguage: "fr", sortBy: .newest),
                searchText: "space",
                showWatched: true
            ),
            pinnedOnHome: true
        )
        browser.applySavedView(saved)
        XCTAssertEqual(browser.kind, .tv)
        XCTAssertEqual(browser.source, .topRated)
        XCTAssertEqual(browser.filters.originalLanguage, "fr")
        XCTAssertEqual(browser.filters.sortBy, .newest)
        XCTAssertEqual(browser.searchText, "space")
        XCTAssertTrue(browser.showWatched)
    }
}
