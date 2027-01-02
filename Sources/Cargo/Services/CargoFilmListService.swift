import CargoRemoteKit
import Foundation
import os

/// Fetches the film lists once a week and keeps the last good copy of each on disk.
///
/// Sources: Wikidata for the Criterion spine numbers (criterion.com refuses automated requests), the official
/// Letterboxd list and its film pages, and the IMDb GraphQL API that Cargo already uses. TMDB supplies posters
/// and missing IDs. Nothing here searches for, sends or downloads a release.
@MainActor
final class CargoFilmListService {
    /// What Cargo learned about one film, so a weekly refresh asks only about new films.
    struct Match: Codable, Equatable, Sendable {
        var tmdbID: Int?
        var imdbID: String?
        var isTV = false
        var title: String?
        var year: Int?
        var posterURL: String?
        var rating: Double?
        /// Nil in a match saved before Cargo kept these, which asks TMDB once more. Empty when TMDB has none.
        var genreIDs: [Int]?
        var popularity: Double?
        var releaseDate: String?
        /// TMDB answered for this film. A Letterboxd film page alone leaves it false.
        var enriched = false
        var checkedAt = Date()
    }

    struct Store: Codable, Sendable {
        var lists: [CargoFilmListData] = []
        var matches: [String: Match] = [:]
        var attemptedAt: [String: Date] = [:]
    }

    static var defaultURL: URL {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("CargoFilmListTest-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("film-lists.json")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cargo", isDirectory: true)
            .appendingPathComponent("film-lists.json")
    }

    private static let logger = Logger(subsystem: "app.cargo.Cargo", category: "film-lists")
    private static let userAgent = "Cargo/0.3 (personal media library app)"
    private static let letterboxdList = "https://letterboxd.com/official/list/letterboxds-top-500-films/"

    private let url: URL
    private let session: URLSession
    private(set) var store: Store
    var onChange: () -> Void = {}

    var lists: [CargoFilmListData] { store.lists }

    init(url: URL = CargoFilmListService.defaultURL, session: URLSession = .shared) {
        self.url = url
        self.session = session
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        store = (try? decoder.decode(Store.self, from: Data(contentsOf: url))) ?? Store()
    }

    // MARK: Reading

    /// The films of a list that TMDB knows, in rank order, for the Discover grid.
    func discoverEntries(for list: CargoFilmList) -> [CargoDiscoverListEntry] {
        guard let data = store.lists.first(where: { $0.list == list }) else { return [] }
        return data.entries.compactMap { entry in
            guard let tmdbID = entry.tmdbID else { return nil }
            let match = self.match(for: entry)
            var hit = CargoIMDbLiteSearchHit(
                tmdbID: tmdbID, imdbID: entry.imdbID, mediaType: entry.isTV ? .tv : .movie, title: entry.title,
                year: entry.year, overview: nil, posterURL: match?.posterURL, tmdbRating: match?.rating,
                libraryItemID: nil, isWatchlisted: false
            )
            hit.rankLabel = list.rankLabel(entry.rank)
            return CargoDiscoverListEntry(
                hit: hit, genreNames: nil,
                facts: CargoDiscoverFilmFacts(
                    genreIDs: Set(match?.genreIDs ?? []), popularity: match?.popularity,
                    releaseDate: match?.releaseDate
                )
            )
        }
    }

    // MARK: Refresh

    /// Fetches each list that is due, then looks up new films on TMDB. A failed or short fetch keeps the saved list.
    func refresh(tmdb: TMDBClient?, force: Bool = false) async {
        for list in CargoFilmList.allCases {
            let saved = store.lists.first { $0.list == list }
            guard force || CargoFilmListRefreshPolicy.isDue(
                refreshedAt: saved?.refreshedAt, attemptedAt: store.attemptedAt[list.rawValue]
            ) else { continue }
            store.attemptedAt[list.rawValue] = Date()
            save()
            do {
                let entries = try await fetch(list)
                guard CargoFilmListRefreshPolicy.accepts(count: entries.count, savedCount: saved?.entries.count, list: list) else {
                    throw CargoFilmListParsers.ParseError("the source returned only \(entries.count) films")
                }
                let data = CargoFilmListData(list: list, entries: entries.map(resolved), refreshedAt: Date())
                store.lists = CargoFilmList.allCases.compactMap { kind in
                    kind == list ? data : store.lists.first { $0.list == kind }
                }
                Self.logger.info("\(list.title, privacy: .public): \(entries.count) films")
            } catch is CancellationError {
                return
            } catch {
                let reason = (error as? CargoFilmListParsers.ParseError)?.reason
                    ?? (error as? IMDbGraphQLClient.ClientError)?.message
                    ?? error.localizedDescription
                Self.logger.error("\(list.title, privacy: .public) fetch failed, keeping the saved list: \(reason, privacy: .public)")
            }
            save()
            onChange()
        }
        if let tmdb { await enrich(tmdb) }
    }

    private func fetch(_ list: CargoFilmList) async throws -> [CargoFilmListEntry] {
        switch list {
        case .imdbTop250:
            let payload: CargoFilmListParsers.IMDbPayload = try await IMDbGraphQLClient.request(
                query: CargoFilmListParsers.imdbQuery, variables: [:]
            )
            return payload.entries
        case .criterion:
            var components = URLComponents(string: "https://query.wikidata.org/sparql")!
            components.queryItems = [
                URLQueryItem(name: "query", value: CargoFilmListParsers.criterionQuery),
                URLQueryItem(name: "format", value: "json"),
            ]
            return try CargoFilmListParsers.criterion(try await get(components.url!, accept: "application/sparql-results+json"))
        case .letterboxd500:
            return try await fetchLetterboxd()
        }
    }

    private func fetchLetterboxd() async throws -> [CargoFilmListEntry] {
        var items: [CargoFilmListParsers.LetterboxdItem] = []
        for page in 1...6 {
            guard let url = URL(string: page == 1 ? Self.letterboxdList : "\(Self.letterboxdList)page/\(page)/") else { break }
            let found = CargoFilmListParsers.letterboxdPage(try await text(url), firstRank: items.count + 1)
            items += found
            if found.count < 100 || items.count >= 500 { break }
            try await Task.sleep(for: .seconds(1))
        }
        guard CargoFilmList.letterboxd500.minimumCount <= items.count else {
            throw CargoFilmListParsers.ParseError("the list pages held only \(items.count) films")
        }

        // The film page holds the TMDB and IMDb IDs. Cargo reads it once per film.
        var failures = 0
        var read = 0
        for item in items where store.matches["lb:\(item.slug)"] == nil {
            try Task.checkCancellation()
            do {
                guard let url = URL(string: "https://letterboxd.com/film/\(item.slug)/") else { continue }
                let ids = CargoFilmListParsers.letterboxdFilm(try await text(url))
                if ids.tmdbID != nil || ids.imdbID != nil {
                    store.matches["lb:\(item.slug)"] = Match(tmdbID: ids.tmdbID, imdbID: ids.imdbID, isTV: ids.isTV)
                }
                failures = 0
            } catch {
                failures += 1
                if failures >= 5 { throw error }
            }
            read += 1
            if read % 25 == 0 { save() }
            try await Task.sleep(for: .seconds(1))
        }
        save()
        return items.map { item in
            let match = store.matches["lb:\(item.slug)"]
            return CargoFilmListEntry(
                rank: item.rank, title: item.title, year: item.year, tmdbID: match?.tmdbID, imdbID: match?.imdbID,
                isTV: match?.isTV ?? false
            )
        }
    }

    private func get(_ url: URL, accept: String) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CargoFilmListParsers.ParseError("HTTP \(status) from \(url.host ?? "the source")") }
        guard data.count <= 8_000_000 else { throw CargoFilmListParsers.ParseError("the answer is too large") }
        return data
    }

    private func text(_ url: URL) async throws -> String {
        String(decoding: try await get(url, accept: "text/html"), as: UTF8.self)
    }

    // MARK: TMDB

    private static func keys(for entry: CargoFilmListEntry) -> [String] {
        [entry.imdbID, entry.tmdbID.map { "tmdb:\(entry.isTV ? "tv" : "movie"):\($0)" }].compactMap { $0 }
    }

    /// A cached match that names another TMDB title than the list does is stale, and Cargo does not use it.
    private func match(for entry: CargoFilmListEntry) -> Match? {
        Self.keys(for: entry).lazy.compactMap { self.store.matches[$0] }.first { match in
            guard let listed = entry.tmdbID, let cached = match.tmdbID else { return true }
            return listed == cached && entry.isTV == match.isTV
        }
    }

    /// The entry with the IDs and the title that a lookup added.
    private func resolved(_ entry: CargoFilmListEntry) -> CargoFilmListEntry {
        guard let match = match(for: entry) else { return entry }
        var entry = entry
        entry.tmdbID = entry.tmdbID ?? match.tmdbID
        entry.imdbID = entry.imdbID ?? match.imdbID
        if match.isTV { entry.isTV = true }
        if entry.title.isEmpty { entry.title = match.title ?? "" }
        entry.year = entry.year ?? match.year
        return entry
    }

    /// A `movie/{id}` or `tv/{id}` answer.
    private struct Details: Decodable {
        struct Genre: Decodable { let id: Int }
        let title: String?
        let name: String?
        let posterPath: String?
        let voteAverage: Double?
        let imdbID: String?
        let genres: [Genre]?
        let popularity: Double?
        let releaseDate: String?
        let firstAirDate: String?
        enum CodingKeys: String, CodingKey {
            case title, name, genres, popularity
            case posterPath = "poster_path", voteAverage = "vote_average", imdbID = "imdb_id"
            case releaseDate = "release_date", firstAirDate = "first_air_date"
        }
    }

    /// A `find/{imdb}` answer.
    private struct Found: Decodable {
        struct Item: Decodable {
            let id: Int
            let title: String?
            let name: String?
            let posterPath: String?
            let voteAverage: Double?
            let genreIDs: [Int]?
            let popularity: Double?
            let releaseDate: String?
            let firstAirDate: String?
            enum CodingKeys: String, CodingKey {
                case id, title, name, popularity
                case posterPath = "poster_path", voteAverage = "vote_average", genreIDs = "genre_ids"
                case releaseDate = "release_date", firstAirDate = "first_air_date"
            }
        }
        let movieResults: [Item]
        let tvResults: [Item]
        enum CodingKeys: String, CodingKey { case movieResults = "movie_results", tvResults = "tv_results" }
    }

    private func lookUp(_ entry: CargoFilmListEntry, tmdb: TMDBClient) async throws -> Match {
        var match = Match(tmdbID: entry.tmdbID, imdbID: entry.imdbID, isTV: entry.isTV, genreIDs: [], enriched: true)
        func poster(_ path: String?) -> String? { path.map { "https://image.tmdb.org/t/p/w500\($0)" } }
        do {
            if let id = entry.tmdbID {
                let details: Details = try await tmdb.get("\(entry.isTV ? "tv" : "movie")/\(id)", [:])
                match.title = details.title ?? details.name
                match.posterURL = poster(details.posterPath)
                match.rating = details.voteAverage
                match.imdbID = entry.imdbID ?? CargoIMDbLiteKey.normalized(details.imdbID)
                match.genreIDs = details.genres?.map(\.id) ?? []
                match.popularity = details.popularity
                match.releaseDate = details.releaseDate ?? details.firstAirDate
            } else if let imdbID = entry.imdbID {
                let found: Found = try await tmdb.get("find/\(imdbID)", ["external_source": "imdb_id"])
                if let result = found.movieResults.first ?? found.tvResults.first {
                    match.tmdbID = result.id
                    match.isTV = found.movieResults.isEmpty
                    match.title = result.title ?? result.name
                    match.releaseDate = result.releaseDate ?? result.firstAirDate
                    match.year = match.releaseDate.flatMap { Int($0.prefix(4)) }
                    match.posterURL = poster(result.posterPath)
                    match.rating = result.voteAverage
                    match.genreIDs = result.genreIDs ?? []
                    match.popularity = result.popularity
                }
            }
        } catch TMDBClient.ClientError.notFound {
            // Keep the IDs the source gave. Cargo asks again after 30 days.
        }
        return match
    }

    private func needsLookup(_ entry: CargoFilmListEntry) -> Bool {
        // A film with neither ID has nothing to ask TMDB about.
        guard !Self.keys(for: entry).isEmpty else { return false }
        guard let match = match(for: entry), match.enriched, match.genreIDs != nil else { return true }
        return match.posterURL == nil && Date().timeIntervalSince(match.checkedAt) > 30 * 86_400
    }

    /// One lookup at a time. It publishes every 100 films and stops after 5 failures in a row.
    private func enrich(_ tmdb: TMDBClient) async {
        var done = 0
        var failures = 0
        let pending = store.lists.flatMap(\.entries).filter(needsLookup)
        for entry in pending where needsLookup(entry) {
            if Task.isCancelled { break }
            do {
                let match = try await lookUp(entry, tmdb: tmdb)
                for key in Set(Self.keys(for: entry)) { store.matches[key] = match }
                failures = 0
                done += 1
            } catch {
                failures += 1
                if failures >= 5 {
                    Self.logger.error("TMDB lookups stopped: \(error.localizedDescription, privacy: .public)")
                    break
                }
            }
            if done > 0, done % 100 == 0 { publishResolved() }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if done > 0 { publishResolved() }
    }

    private func publishResolved() {
        for index in store.lists.indices { store.lists[index].entries = store.lists[index].entries.map(resolved) }
        save()
        onChange()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(store).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("could not save the film lists: \(error.localizedDescription, privacy: .public)")
        }
    }
}
