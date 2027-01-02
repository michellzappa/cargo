import CargoRemoteKit
import Foundation

/// One TMDB call that answers a Discover query.
struct CargoDiscoverTMDBRequest: Equatable, Sendable {
    let path: String
    let params: [String: String]
    /// TMDB search takes no filters. The resident applies them to the results.
    let filtersResults: Bool
}

/// A title with the genre names its source gave. `nil` names mean the source has no genres.
struct CargoDiscoverListEntry: Equatable, Sendable {
    let hit: CargoIMDbLiteSearchHit
    let genreNames: [String]?
    /// Film lists only: the TMDB facts that filters and sorts read.
    var facts: CargoDiscoverFilmFacts? = nil
}

struct CargoDiscoverFilmFacts: Equatable, Sendable {
    let genreIDs: Set<Int>
    let popularity: Double?
    let releaseDate: String?
}

/// Maps a `CargoDiscoverQuery` to a TMDB request or a local list. Pure: no network, no state.
enum CargoDiscoverPlan: Equatable, Sendable {
    enum LocalList: Equatable, Sendable {
        case empty
        case chart(CargoDiscoverChart)
        /// TMDB `discover/tv` has no people filter. TV by person reads the person's credits.
        case personCredits(Int)
        /// TV series in the Library that TMDB lists as returning, with a season the Library does not hold.
        case returning
        /// A TMDB movie collection or franchise.
        case collection(Int)
        /// A whole film list, including the films the Library does not hold.
        case filmList(CargoFilmList)
        /// Personal recommendations built on the resident from watch history.
        case forYou(CargoDiscoverKind)
        /// A catalog of a cargo.ext.v1 extension (ADR 0004). The resident matches each item on TMDB.
        case extensionCatalog(extensionID: String, catalogID: String, kind: CargoDiscoverKind)
    }

    case tmdb(CargoDiscoverTMDBRequest)
    case local(LocalList)

    static let pageSize = 20
    /// Vote floors keep Top rated and the minimum rating filter from listing titles with a handful of votes.
    static let topRatedVoteFloor: [CargoDiscoverKind: Int] = [.movie: 300, .tv: 200]
    static let ratingVoteFloor = 50
    /// Premieres: series that first aired in the last 45 days. New series have few votes, so the floor is low.
    static let premiereDays = 45
    static let premiereVoteFloor = 10

    static func plan(for query: CargoDiscoverQuery, region: String, myServiceIDs: [Int] = []) -> CargoDiscoverPlan {
        let text = query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch query.source {
        case .chart(let chart): return .local(.chart(chart))
        case .person(let id, _) where query.kind == .tv: return .local(.personCredits(id))
        case .returning: return .local(.returning)
        case .collection(let id, _): return .local(.collection(id))
        case .filmList(let list): return .local(.filmList(list))
        case .forYou: return .local(.forYou(query.kind))
        case .myServices where text.isEmpty && myServiceIDs.isEmpty: return .local(.empty)
        case .extensionCatalog(let extensionID, let catalogID, _):
            return .local(.extensionCatalog(extensionID: extensionID, catalogID: catalogID, kind: query.kind))
        default: break
        }

        let kind = query.kind.rawValue
        var params = ["page": String(query.page), "include_adult": "false"]
        // Search ignores the source, except genres, which the resident re-applies to the results.
        if !text.isEmpty {
            params["query"] = text
            return .tmdb(.init(path: "search/\(kind)", params: params, filtersResults: true))
        }

        let filters = query.filters
        if case .onTheAir = query.source {
            // `tv/on_the_air` takes no filters. The resident applies them to the results.
            return .tmdb(.init(path: "tv/on_the_air", params: ["page": String(query.page)], filtersResults: true))
        }
        if case .trending = query.source, filters.providerFilters.isEmpty {
            return .tmdb(.init(path: "trending/\(kind)/week", params: ["page": String(query.page)], filtersResults: false))
        }

        let dateField = query.kind == .movie ? "primary_release_date" : "first_air_date"
        var from = filters.yearFrom.map { "\($0)-01-01" }
        var to = filters.yearTo.map { "\($0)-12-31" }
        var sort = "popularity.desc"
        var voteFloor: Int?
        var setsMonetization = false

        switch query.source {
        case .new:
            let window = TMDBClient.recentWindow()
            from = max(from ?? window.start, window.start)
            to = min(to ?? window.end, window.end)
            sort = "\(dateField).desc"
        case .topRated:
            sort = "vote_average.desc"
            voteFloor = topRatedVoteFloor[query.kind]
        case .myServices:
            params["with_watch_providers"] = myServiceIDs.map(String.init).joined(separator: "|")
            params["watch_region"] = region
            params["with_watch_monetization_types"] = filters.freeOnly ? "flatrate|free" : "flatrate"
            setsMonetization = true
        case .free:
            params["watch_region"] = region
            params["with_watch_monetization_types"] = "free"
            setsMonetization = true
        case .premieres:
            let window = TMDBClient.recentWindow(days: premiereDays)
            from = max(from ?? window.start, window.start)
            to = min(to ?? window.end, window.end)
            voteFloor = premiereVoteFloor
        case .streamer(let id, _):
            params["with_watch_providers"] = String(id)
            params["watch_region"] = region
            params["with_watch_monetization_types"] = filters.freeOnly ? "flatrate|free" : "flatrate"
            setsMonetization = true
        case .company(let company):
            params["with_companies"] = String(company.id)
        case .person(let id, _):
            params["with_people"] = String(id)
        case .network(let id, _):
            params["with_networks"] = String(id)
        case .trending, .genre, .chart, .onTheAir, .returning, .collection, .filmList, .forYou, .extensionCatalog:
            break
        }

        let genres = requiredGenreIDs(query)
        if !genres.isEmpty { params["with_genres"] = genres.map(String.init).joined(separator: ",") }
        if let keywordID = filters.keywordID { params["with_keywords"] = String(keywordID) }
        if let country = filters.originCountry, !country.isEmpty { params["with_origin_country"] = country }
        if let language = filters.originalLanguage, !language.isEmpty { params["with_original_language"] = language }
        if let minRuntime = filters.minRuntime { params["with_runtime.gte"] = String(minRuntime) }
        if let maxRuntime = filters.maxRuntime { params["with_runtime.lte"] = String(maxRuntime) }
        if filters.freeOnly, !setsMonetization {
            params["watch_region"] = region
            params["with_watch_monetization_types"] = "free"
        }
        if let from { params["\(dateField).gte"] = from }
        if let to { params["\(dateField).lte"] = to }
        if let rating = filters.minRating, rating > 0 {
            params["vote_average.gte"] = String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), rating)
            voteFloor = max(voteFloor ?? 0, ratingVoteFloor)
        }
        if let sortBy = filters.sortBy {
            switch sortBy {
            case .popularity: sort = "popularity.desc"
            case .rating:
                sort = "vote_average.desc"
                voteFloor = max(voteFloor ?? 0, topRatedVoteFloor[query.kind] ?? ratingVoteFloor)
            case .newest: sort = "\(dateField).desc"
            case .oldest: sort = "\(dateField).asc"
            }
        }
        if let voteFloor { params["vote_count.gte"] = String(voteFloor) }
        params["sort_by"] = sort
        return .tmdb(.init(path: "discover/\(kind)", params: params, filtersResults: false))
    }

    /// The genre of a Genre source plus the genre filter. A title must have all of them.
    static func requiredGenreIDs(_ query: CargoDiscoverQuery) -> [Int] {
        var ids: [Int] = []
        if case .genre(let id, _) = query.source { ids.append(id) }
        if let id = query.filters.genreID, !ids.contains(id) { ids.append(id) }
        return ids
    }

    // MARK: Local filters

    /// The fields a filter reads. `genreIDs` is `nil` when the source has no genres.
    struct Candidate: Equatable, Sendable {
        var year: Int?
        var rating: Double?
        var genreIDs: Set<Int>?
    }

    static func passes(_ candidate: Candidate, query: CargoDiscoverQuery) -> Bool {
        let filters = query.filters
        if let from = filters.yearFrom { guard let year = candidate.year, year >= from else { return false } }
        if let to = filters.yearTo { guard let year = candidate.year, year <= to else { return false } }
        if let minimum = filters.minRating, minimum > 0 {
            guard let rating = candidate.rating, rating >= minimum else { return false }
        }
        let required = requiredGenreIDs(query)
        if !required.isEmpty, let genres = candidate.genreIDs, !required.allSatisfy(genres.contains) { return false }
        return true
    }

    /// Applies the filters to one TMDB search result.
    static func matches(result: TMDBClient.Result, query: CargoDiscoverQuery) -> Bool {
        passes(
            Candidate(
                year: (result.releaseDate ?? result.firstAirDate).flatMap { Int($0.prefix(4)) },
                rating: result.voteAverage,
                genreIDs: result.genreIDs.map(Set.init)
            ),
            query: query
        )
    }

    /// Applies the search text and the filters to a local list. Hide flags come later, after library status.
    static func filterLocal(
        _ entries: [CargoDiscoverListEntry], query: CargoDiscoverQuery, genreNamesByID: [Int: String]
    ) -> [CargoDiscoverListEntry] {
        let text = TMDBClient.normalize(query.searchText)
        let idsByName = Dictionary(
            genreNamesByID.map { (TMDBClient.normalize($0.value), $0.key) }, uniquingKeysWith: { first, _ in first }
        )
        return entries.filter { entry in
            if !text.isEmpty, !TMDBClient.normalize(entry.hit.title).contains(text) { return false }
            return passes(
                Candidate(
                    year: entry.hit.year,
                    rating: entry.hit.tmdbRating,
                    genreIDs: entry.facts?.genreIDs
                        ?? entry.genreNames.map { Set($0.compactMap { idsByName[TMDBClient.normalize($0)] }) }
                ),
                query: query
            )
        }
    }

    /// Sorts a film list before paging. No sort keeps the list's order. Ties keep it too, and a film
    /// with no value for the sort goes last.
    static func sortFilmList(_ entries: [CargoDiscoverListEntry], by sort: CargoDiscoverSort?) -> [CargoDiscoverListEntry] {
        switch sort {
        case nil: entries
        case .popularity: ordered(entries, descending: true) { $0.facts?.popularity }
        case .rating: ordered(entries, descending: true) { entry in entry.hit.tmdbRating.flatMap { $0 > 0 ? $0 : nil } }
        case .newest: ordered(entries, descending: true, by: releaseKey)
        case .oldest: ordered(entries, descending: false, by: releaseKey)
        }
    }

    /// An ISO date, or the year when TMDB has no date.
    private static func releaseKey(_ entry: CargoDiscoverListEntry) -> String? {
        if let date = entry.facts?.releaseDate, !date.isEmpty { return date }
        return entry.hit.year.map(String.init)
    }

    private static func ordered<Value: Comparable>(
        _ entries: [CargoDiscoverListEntry], descending: Bool, by value: (CargoDiscoverListEntry) -> Value?
    ) -> [CargoDiscoverListEntry] {
        entries.enumerated()
            .map { (offset: $0.offset, entry: $0.element, value: value($0.element)) }
            .sorted { lhs, rhs in
                switch (lhs.value, rhs.value) {
                case let (left?, right?) where left != right: descending ? left > right : left < right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.entry)
    }

    /// Drops titles the query asks to hide. Uses the same status as the Discover row badge.
    static func hiding(
        _ hits: [CargoIMDbLiteSearchHit], filters: CargoDiscoverFilters, savedKeys: Set<String>
    ) -> [CargoIMDbLiteSearchHit] {
        guard filters.hideInLibrary || filters.hideOnWatchlist else { return hits }
        return hits.filter { hit in
            switch CargoDiscoverRowPresentation.status(for: hit, isSaved: savedKeys.contains(hit.id)) {
            case .inLibrary: !filters.hideInLibrary
            case .savedInCargo, .imdbWatchlist: !filters.hideOnWatchlist
            case nil: true
            }
        }
    }

    static func page(_ hits: [CargoIMDbLiteSearchHit], number: Int, cachedAt: Date? = nil) -> CargoIMDbLiteSearchPage {
        let start = (number - 1) * pageSize
        guard start < hits.count else { return CargoIMDbLiteSearchPage(results: [], nextPage: nil, cachedAt: cachedAt) }
        let end = min(start + pageSize, hits.count)
        return CargoIMDbLiteSearchPage(
            results: Array(hits[start..<end]), nextPage: end < hits.count ? number + 1 : nil, cachedAt: cachedAt
        )
    }

    // MARK: Chill charts

    /// The IMDb title ID in a Chill `externalURL`, or nil when the URL is not an IMDb title link.
    static func imdbID(fromExternalURL value: String) -> String? {
        guard let host = URLComponents(string: value)?.host?.lowercased(),
              host == "imdb.com" || host.hasSuffix(".imdb.com"),
              let range = value.range(of: "tt[0-9]{5,}", options: .regularExpression) else { return nil }
        return CargoIMDbLiteKey.normalized(String(value[range]))
    }

    // MARK: Streamers

    /// Returns every regional TMDB streaming provider with a valid ID and name, ordered by regional priority.
    static func streamers(
        from providers: [CargoDiscoverProviderRecord],
        region: String = TMDBClient.watchRegion
    ) -> [CargoDiscoverStreamer] {
        let code = region.uppercased()
        var seen = Set<Int>()
        let unique = providers.compactMap { provider -> (priority: Int, streamer: CargoDiscoverStreamer)? in
            guard provider.providerID > 0, seen.insert(provider.providerID).inserted else { return nil }
            let trimmed = provider.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let priority = provider.displayPriorities?[code] ?? provider.displayPriority ?? Int.max
            let streamer = CargoDiscoverStreamer(
                providerID: provider.providerID,
                name: trimmed,
                logoURL: provider.logoPath.map { "https://image.tmdb.org/t/p/w92\($0)" }
            )
            return (priority, streamer)
        }
        return unique.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            let order = lhs.streamer.name.localizedCaseInsensitiveCompare(rhs.streamer.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.streamer.providerID < rhs.streamer.providerID
        }
        .map(\.streamer)
    }
}

extension CargoDiscoverChart {
    var chillSource: ChillMovieCatalogSource {
        switch self {
        case .imdbMovieMeter: .imdbMovieMeter
        case .imdbTop250: .imdbTop250
        case .rottenTomatoes: .rottenTomatoes
        case .trakt: .trakt
        case .yts: .yts
        }
    }
}

struct CargoDiscoverProviderRecord: Decodable, Equatable, Sendable {
    let providerID: Int
    let providerName: String
    let logoPath: String?
    let displayPriority: Int?
    let displayPriorities: [String: Int]?

    enum CodingKeys: String, CodingKey {
        case providerID = "provider_id"
        case providerName = "provider_name"
        case logoPath = "logo_path"
        case displayPriority = "display_priority"
        case displayPriorities = "display_priorities"
    }
}
