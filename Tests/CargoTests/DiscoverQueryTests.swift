import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

final class DiscoverQueryTests: XCTestCase {
    private func request(_ query: CargoDiscoverQuery) -> CargoDiscoverTMDBRequest? {
        guard case .tmdb(let request) = CargoDiscoverPlan.plan(for: query, region: "NL") else { return nil }
        return request
    }

    private func hit(
        _ id: Int, _ title: String, year: Int? = 2020, rating: Double? = 7, library: String? = nil, watchlisted: Bool = false
    ) -> CargoIMDbLiteSearchHit {
        CargoIMDbLiteSearchHit(
            tmdbID: id, imdbID: nil, mediaType: .movie, title: title, year: year, overview: nil, posterURL: nil,
            tmdbRating: rating, libraryItemID: library, isWatchlisted: watchlisted
        )
    }

    // MARK: Query JSON

    func testQueryJSONRoundTripsEverySource() throws {
        let sources: [CargoDiscoverQuerySource] = [
            .trending, .new, .topRated, .chart(.imdbTop250), .streamer(providerID: 8, name: "Netflix"),
            .genre(id: 35, name: "Comedy"),
            .company(CargoIMDbLiteCompany(id: 41077, name: "A24", logoURL: nil, originCountry: "US")),
            .person(id: 287, name: "Brad Pitt"),
            .network(id: 4, name: "BBC One"),
            .extensionCatalog(extensionID: "org.example.folder", catalogID: "folder", name: "Folder")
        ]
        for source in sources {
            let query = CargoDiscoverQuery(
                kind: .movie, source: source,
                filters: .init(genreID: 18, yearFrom: 2000, yearTo: 2020, minRating: 7.5, hideInLibrary: true, hideOnWatchlist: true),
                searchText: "heat", page: 3
            )
            let data = try JSONEncoder().encode(query)
            XCTAssertEqual(try JSONDecoder().decode(CargoDiscoverQuery.self, from: data), query)
        }
    }

    func testQueryJSONIsStable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let query = CargoDiscoverQuery(kind: .tv, source: .streamer(providerID: 8, name: "Netflix"), page: 2)
        let json = String(decoding: try encoder.encode(query), as: UTF8.self)
        XCTAssertEqual(
            json,
            #"{"filters":{"hideInLibrary":false,"hideOnWatchlist":false},"kind":"tv","page":2,"searchText":"","source":{"id":8,"name":"Netflix","type":"streamer"}}"#
        )
    }

    func testExtensionCatalogPlansAsALocalList() {
        let source = CargoDiscoverQuerySource.extensionCatalog(
            extensionID: "org.example.folder", catalogID: "folder", name: "Folder"
        )
        XCTAssertEqual(
            CargoDiscoverPlan.plan(for: CargoDiscoverQuery(kind: .tv, source: source), region: "NL"),
            .local(.extensionCatalog(extensionID: "org.example.folder", catalogID: "folder", kind: .tv))
        )
    }

    func testQueryDecodesWithOnlyAKind() throws {
        let query = try JSONDecoder().decode(CargoDiscoverQuery.self, from: Data(#"{"kind":"tv"}"#.utf8))
        XCTAssertEqual(query, CargoDiscoverQuery(kind: .tv))
    }

    func testValidationRejectsBadQueries() {
        XCTAssertNil(CargoDiscoverQuery(kind: .tv, source: .chart(.trakt)).validated())
        XCTAssertNil(CargoDiscoverQuery(page: 0).validated())
        XCTAssertNil(CargoDiscoverQuery(filters: .init(yearFrom: 2020, yearTo: 2010)).validated())
        XCTAssertNil(CargoDiscoverQuery(filters: .init(minRating: 11)).validated())
        XCTAssertNil(CargoDiscoverQuery(source: .genre(id: 0, name: "")).validated())
        XCTAssertEqual(CargoDiscoverQuery(searchText: "  heat ").validated()?.searchText, "heat")
    }

    // MARK: Query to TMDB

    func testTrendingWithoutFiltersUsesTrendingEndpoint() {
        let tmdb = request(CargoDiscoverQuery(kind: .tv, source: .trending, page: 2))
        XCTAssertEqual(tmdb, CargoDiscoverTMDBRequest(path: "trending/tv/week", params: ["page": "2"], filtersResults: false))
    }

    func testTrendingWithFiltersUsesDiscover() {
        let tmdb = request(CargoDiscoverQuery(source: .trending, filters: .init(genreID: 18, yearFrom: 2010, yearTo: 2015, minRating: 7)))
        XCTAssertEqual(tmdb?.path, "discover/movie")
        XCTAssertEqual(tmdb?.params["with_genres"], "18")
        XCTAssertEqual(tmdb?.params["primary_release_date.gte"], "2010-01-01")
        XCTAssertEqual(tmdb?.params["primary_release_date.lte"], "2015-12-31")
        XCTAssertEqual(tmdb?.params["vote_average.gte"], "7")
        XCTAssertEqual(tmdb?.params["vote_count.gte"], "50")
        XCTAssertEqual(tmdb?.params["sort_by"], "popularity.desc")
    }

    func testNewUsesTheRecentWindowPerKind() {
        let window = TMDBClient.recentWindow()
        let movie = request(CargoDiscoverQuery(kind: .movie, source: .new))
        XCTAssertEqual(movie?.path, "discover/movie")
        XCTAssertEqual(movie?.params["primary_release_date.gte"], window.start)
        XCTAssertEqual(movie?.params["primary_release_date.lte"], window.end)
        XCTAssertEqual(movie?.params["sort_by"], "primary_release_date.desc")
        let tv = request(CargoDiscoverQuery(kind: .tv, source: .new))
        XCTAssertEqual(tv?.params["first_air_date.gte"], window.start)
        XCTAssertEqual(tv?.params["sort_by"], "first_air_date.desc")
    }

    func testTopRatedSortsByVoteAverageWithAVoteFloor() {
        XCTAssertEqual(request(CargoDiscoverQuery(source: .topRated))?.params["vote_count.gte"], "300")
        let tv = request(CargoDiscoverQuery(kind: .tv, source: .topRated, filters: .init(minRating: 8)))
        XCTAssertEqual(tv?.params["sort_by"], "vote_average.desc")
        XCTAssertEqual(tv?.params["vote_count.gte"], "200")
        XCTAssertEqual(tv?.params["vote_average.gte"], "8")
    }

    func testStreamerUsesWatchProviderParameters() {
        let tmdb = request(CargoDiscoverQuery(kind: .tv, source: .streamer(providerID: 8, name: "Netflix")))
        XCTAssertEqual(tmdb?.path, "discover/tv")
        XCTAssertEqual(tmdb?.params["with_watch_providers"], "8")
        XCTAssertEqual(tmdb?.params["watch_region"], "NL")
        XCTAssertEqual(tmdb?.params["with_watch_monetization_types"], "flatrate")
    }

    func testNetworkUsesTheNetworkParameter() {
        let tmdb = request(CargoDiscoverQuery(kind: .tv, source: .network(id: 60, name: "TV Globo")))
        XCTAssertEqual(tmdb?.path, "discover/tv")
        XCTAssertEqual(tmdb?.params["with_networks"], "60")
        XCTAssertNil(tmdb?.params["with_watch_providers"])
        XCTAssertEqual(tmdb?.params["sort_by"], "popularity.desc")
    }

    func testGenreCompanyAndPersonSources() {
        let genre = request(CargoDiscoverQuery(source: .genre(id: 35, name: "Comedy"), filters: .init(genreID: 18)))
        XCTAssertEqual(genre?.params["with_genres"], "35,18")
        let company = CargoIMDbLiteCompany(id: 41077, name: "A24", logoURL: nil, originCountry: nil)
        XCTAssertEqual(request(CargoDiscoverQuery(source: .company(company)))?.params["with_companies"], "41077")
        XCTAssertEqual(request(CargoDiscoverQuery(source: .person(id: 287, name: "")))?.params["with_people"], "287")
    }

    func testSearchTextUsesSearchEndpointAndFiltersResults() {
        let tmdb = request(CargoDiscoverQuery(kind: .tv, source: .topRated, searchText: "dark", page: 2))
        XCTAssertEqual(tmdb?.path, "search/tv")
        XCTAssertEqual(tmdb?.params["query"], "dark")
        XCTAssertEqual(tmdb?.params["page"], "2")
        XCTAssertEqual(tmdb?.filtersResults, true)
    }

    func testChartsAndTVPeopleAreLocalLists() {
        XCTAssertEqual(
            CargoDiscoverPlan.plan(for: CargoDiscoverQuery(source: .chart(.yts)), region: "NL"), .local(.chart(.yts))
        )
        XCTAssertEqual(
            CargoDiscoverPlan.plan(for: CargoDiscoverQuery(kind: .tv, source: .person(id: 5, name: "")), region: "NL"),
            .local(.personCredits(5))
        )
    }

    func testSearchResultFilters() throws {
        let json = #"{"results":[{"id":1,"title":"A","release_date":"2019-05-01","vote_average":8,"genre_ids":[18,35]},{"id":2,"title":"B","release_date":"2005-01-01","vote_average":8,"genre_ids":[18]},{"id":3,"title":"C","release_date":"2019-05-01","vote_average":5,"genre_ids":[18]},{"id":4,"title":"D","release_date":"2019-05-01","vote_average":8,"genre_ids":[28]}],"total_pages":1}"#
        let envelope = try JSONDecoder().decode(TMDBClient.IMDbLiteSearchEnvelope.self, from: Data(json.utf8))
        let query = CargoDiscoverQuery(filters: .init(genreID: 18, yearFrom: 2010, minRating: 7), searchText: "x")
        let kept = envelope.results.filter { CargoDiscoverPlan.matches(result: $0, query: query) }
        XCTAssertEqual(kept.map(\.id), [1])
    }

    // MARK: Chill charts

    func testIMDbIDFromChillExternalURL() {
        XCTAssertEqual(CargoDiscoverPlan.imdbID(fromExternalURL: "https://www.imdb.com/title/tt0111161/"), "tt0111161")
        XCTAssertEqual(CargoDiscoverPlan.imdbID(fromExternalURL: "https://m.imdb.com/title/tt1375666/?ref_=x"), "tt1375666")
        XCTAssertNil(CargoDiscoverPlan.imdbID(fromExternalURL: "https://www.rottentomatoes.com/m/heat"))
        XCTAssertNil(CargoDiscoverPlan.imdbID(fromExternalURL: "https://trakt.tv/movies/tt0113277"))
        XCTAssertNil(CargoDiscoverPlan.imdbID(fromExternalURL: ""))
    }

    func testChartFilteringAndPaging() {
        let entries = (1...45).map { index in
            CargoDiscoverListEntry(
                hit: hit(index, index == 7 ? "Amélie" : "Film \(index)", year: 1990 + index % 30, rating: Double(index % 10)),
                genreNames: index.isMultiple(of: 2) ? ["Drama"] : ["Comedy"]
            )
        }
        let genres = [18: "Drama", 35: "Comedy"]

        let text = CargoDiscoverPlan.filterLocal(entries, query: CargoDiscoverQuery(searchText: "amelie"), genreNamesByID: genres)
        XCTAssertEqual(text.map(\.hit.tmdbID), [7])

        let drama = CargoDiscoverPlan.filterLocal(entries, query: CargoDiscoverQuery(filters: .init(genreID: 18)), genreNamesByID: genres)
        XCTAssertEqual(drama.count, 22)

        let rated = CargoDiscoverPlan.filterLocal(entries, query: CargoDiscoverQuery(filters: .init(minRating: 9)), genreNamesByID: genres)
        XCTAssertEqual(Set(rated.map(\.hit.tmdbRating)), [9])

        let years = CargoDiscoverPlan.filterLocal(
            entries, query: CargoDiscoverQuery(filters: .init(yearFrom: 2000, yearTo: 2005)), genreNamesByID: genres
        )
        XCTAssertTrue(years.allSatisfy { (2000...2005).contains($0.hit.year ?? 0) })

        let hits = entries.map(\.hit)
        let first = CargoDiscoverPlan.page(hits, number: 1)
        XCTAssertEqual(first.results.count, 20)
        XCTAssertEqual(first.nextPage, 2)
        let last = CargoDiscoverPlan.page(hits, number: 3)
        XCTAssertEqual(last.results.map(\.tmdbID), Array(41...45))
        XCTAssertNil(last.nextPage)
        XCTAssertTrue(CargoDiscoverPlan.page(hits, number: 4).results.isEmpty)
    }

    func testUnknownGenresPassTheGenreFilter() {
        let entry = CargoDiscoverListEntry(hit: hit(1, "Film"), genreNames: nil)
        let kept = CargoDiscoverPlan.filterLocal([entry], query: CargoDiscoverQuery(filters: .init(genreID: 18)), genreNamesByID: [18: "Drama"])
        XCTAssertEqual(kept.count, 1)
    }

    func testHidingUsesTheRowBadgeStatus() {
        let hits = [
            hit(1, "Library", library: "item"),
            hit(2, "Watchlist", watchlisted: true),
            hit(3, "Saved"),
            hit(4, "Plain")
        ]
        let saved: Set<String> = [hits[2].id]
        func titles(_ filters: CargoDiscoverFilters) -> [String] {
            CargoDiscoverPlan.hiding(hits, filters: filters, savedKeys: saved).map(\.title)
        }
        XCTAssertEqual(titles(.init()), ["Library", "Watchlist", "Saved", "Plain"])
        XCTAssertEqual(titles(.init(hideInLibrary: true)), ["Watchlist", "Saved", "Plain"])
        XCTAssertEqual(titles(.init(hideOnWatchlist: true)), ["Library", "Plain"])
        XCTAssertEqual(titles(.init(hideInLibrary: true, hideOnWatchlist: true)), ["Plain"])
    }

    // MARK: Streamers

    func testStreamersMatchByNameAndKeepOurOrder() throws {
        let json = #"[{"provider_id":337,"provider_name":"Disney Plus","logo_path":"/d.jpg"},{"provider_id":8,"provider_name":"Netflix","logo_path":null},{"provider_id":350,"provider_name":"Apple TV Plus","logo_path":null},{"provider_id":2,"provider_name":"Apple TV","logo_path":null},{"provider_id":9,"provider_name":"Amazon Prime Video","logo_path":null},{"provider_id":1899,"provider_name":"Max","logo_path":null},{"provider_id":99,"provider_name":"Some Local Service","logo_path":null}]"#
        let records = try JSONDecoder().decode([CargoDiscoverProviderRecord].self, from: Data(json.utf8))
        let streamers = CargoDiscoverPlan.streamers(from: records)
        XCTAssertEqual(streamers.map(\.name), ["Netflix", "Apple TV+", "Disney+", "HBO Max", "Prime Video"])
        XCTAssertEqual(streamers.map(\.providerID), [8, 350, 337, 1899, 9])
        XCTAssertEqual(streamers[2].logoURL, "https://image.tmdb.org/t/p/w92/d.jpg")
    }

    // MARK: CLI

    func testCLIBuildsAQueryFromFlags() throws {
        let query = try CargoCLI.discoverQuery(from: [
            "--kind", "tv", "--source", "streamer:8", "--genre", "18", "--from", "2010", "--to", "2020",
            "--min-rating", "7.5", "--hide-library", "--hide-watchlist", "--search", "dark", "--page", "2"
        ])
        XCTAssertEqual(query.kind, .tv)
        XCTAssertEqual(query.source, .streamer(providerID: 8, name: ""))
        XCTAssertEqual(query.filters, .init(genreID: 18, yearFrom: 2010, yearTo: 2020, minRating: 7.5, hideInLibrary: true, hideOnWatchlist: true))
        XCTAssertEqual(query.searchText, "dark")
        XCTAssertEqual(query.page, 2)
        XCTAssertEqual(try CargoCLI.discoverQuery(from: ["--source", "chart:top250"]).source, .chart(.imdbTop250))
        XCTAssertEqual(try CargoCLI.discoverQuery(from: ["--kind", "tv", "--source", "network:4"]).source, .network(id: 4, name: ""))
        XCTAssertEqual(try CargoCLI.discoverQuery(from: []), CargoDiscoverQuery())
        XCTAssertThrowsError(try CargoCLI.discoverQuery(from: ["--kind", "tv", "--source", "chart:yts"]))
        XCTAssertThrowsError(try CargoCLI.discoverQuery(from: ["--source", "streamer:x"]))
        XCTAssertThrowsError(try CargoCLI.discoverQuery(from: ["--bogus"]))
    }
}
