import CargoRemoteKit
import Foundation

/// TMDB calls behind `CargoDiscoverQuery`. `CargoDiscoverPlan` decides which call to make.
extension TMDBClient {
    func discoverPage(_ request: CargoDiscoverTMDBRequest, query: CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage {
        // A search for an IMDb ID or an IMDb link finds that one title, as the title search does (#27).
        if request.path.hasPrefix("search/"), let text = request.params["query"],
           Self.imdbLiteKey(fromSearch: text) != nil {
            return try await imdbLiteSearch(
                CargoIMDbLiteSearchRequest(query: text, mediaType: query.kind.mediaType, page: query.page)
            )
        }
        let envelope: IMDbLiteSearchEnvelope = try await get(request.path, request.params)
        let type = query.kind.mediaType
        let results = request.filtersResults
            ? envelope.results.filter { CargoDiscoverPlan.matches(result: $0, query: query) }
            : envelope.results
        return CargoIMDbLiteSearchPage(
            results: results.compactMap { $0.searchHit(as: type) },
            nextPage: Self.nextIMDbLitePage(after: query.page, total: envelope.totalPages)
        )
    }

    /// All streaming services TMDB lists for the region, ordered by regional display priority.
    func discoverStreamers(kind: CargoDiscoverKind, region: String) async throws -> [CargoDiscoverStreamer] {
        struct Envelope: Decodable { let results: [CargoDiscoverProviderRecord] }
        let envelope: Envelope = try await get("watch/providers/\(kind.rawValue)", ["watch_region": region])
        return CargoDiscoverPlan.streamers(from: envelope.results, region: region)
    }

    func searchKeywords(query: String) async throws -> [CargoDiscoverKeyword] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        struct Record: Decodable { let id: Int; let name: String }
        struct Envelope: Decodable { let results: [Record] }
        let envelope: Envelope = try await get("search/keyword", ["query": trimmed, "page": "1"])
        return envelope.results.compactMap { record in
            let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard record.id > 0, !name.isEmpty else { return nil }
            return CargoDiscoverKeyword(id: record.id, name: name)
        }
    }

    func searchCollections(query: String) async throws -> [CargoDiscoverCollection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        struct Record: Decodable {
            let id: Int
            let name: String
            let posterPath: String?
            let backdropPath: String?
            enum CodingKeys: String, CodingKey {
                case id, name
                case posterPath = "poster_path"
                case backdropPath = "backdrop_path"
            }
        }
        struct Envelope: Decodable { let results: [Record] }
        let envelope: Envelope = try await get("search/collection", ["query": trimmed, "page": "1", "include_adult": "false"])
        return envelope.results.compactMap { record in
            let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard record.id > 0, !name.isEmpty else { return nil }
            return CargoDiscoverCollection(
                id: record.id,
                name: name,
                posterURL: record.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                backdropURL: record.backdropPath.map { "https://image.tmdb.org/t/p/w1280\($0)" }
            )
        }
    }

    func collectionParts(id: Int) async throws -> [CargoIMDbLiteSearchHit] {
        struct Envelope: Decodable { let parts: [Result]? }
        let envelope: Envelope = try await get("collection/\(id)", [:])
        let sorted = (envelope.parts ?? []).sorted { lhs, rhs in
            let ld = lhs.releaseDate ?? "9999-12-31"
            let rd = rhs.releaseDate ?? "9999-12-31"
            if ld != rd { return ld < rd }
            return lhs.id < rhs.id
        }
        return sorted.compactMap { $0.searchHit(as: .movie) }
    }

    func networkDetail(id: Int) async throws -> CargoTVNetwork {
        struct Record: Decodable { let id: Int; let name: String? }
        let record: Record = try await get("network/\(id)", [:])
        let name = record.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard record.id > 0, !name.isEmpty else { throw ClientError.notFound }
        return CargoTVNetwork(id: record.id, name: name)
    }

    /// Finds TMDB TV networks by inspecting top matching shows when a text query misses static lists.
    func searchTVNetworks(query: String) async throws -> [CargoTVNetwork] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let shows: IMDbLiteSearchEnvelope = try await get("search/tv", ["query": trimmed, "page": "1", "include_adult": "false"])
        struct ShowNetworks: Decodable {
            struct Network: Decodable { let id: Int; let name: String? }
            let networks: [Network]?
        }
        var seen = Set<Int>()
        var found: [CargoTVNetwork] = []
        for show in shows.results.prefix(5) {
            guard let detail: ShowNetworks = try? await get("tv/\(show.id)", [:]) else { continue }
            for network in detail.networks ?? [] {
                let name = network.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard network.id > 0, !name.isEmpty, seen.insert(network.id).inserted else { continue }
                found.append(CargoTVNetwork(id: network.id, name: name))
            }
        }
        return found
    }

    /// Maps an extension catalog item to a TMDB hit: by TMDB ID, else IMDb ID, else title and year.
    func discoverHit(for item: CargoExtensionCatalogItem) async throws -> CargoIMDbLiteSearchHit? {
        let type = item.mediaType
        guard type == .movie || type == .tv else { return nil }
        if let tmdbID = item.tmdbID {
            let result: Result = try await get("\(type.rawValue)/\(tmdbID)", [:])
            if let hit = result.searchHit(as: type, imdbID: item.imdbID) { return hit }
        }
        if let imdbID = item.imdbID {
            let envelope: FindEnvelope = try await get("find/\(imdbID)", ["external_source": "imdb_id"])
            let results = type == .movie ? envelope.movieResults : envelope.tvResults
            if let hit = results.lazy.compactMap({ $0.searchHit(as: type, imdbID: imdbID) }).first { return hit }
        }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        do {
            let found = try await search(title: title, year: item.year, type: type == .movie ? .movie : .tv)
            return CargoIMDbLiteSearchHit(
                tmdbID: found.tmdbID, imdbID: found.imdbID ?? item.imdbID, mediaType: type, title: found.title,
                year: found.year, overview: found.overview, posterURL: found.largePosterURL?.absoluteString,
                tmdbRating: found.voteAverage, libraryItemID: nil, isWatchlisted: false
            )
        } catch ClientError.notFound {
            return nil
        }
    }

    /// Maps a Chill movie to a TMDB hit: by IMDb ID when the link has one, else by title and year.
    func discoverHit(for movie: ChillMovie) async throws -> CargoIMDbLiteSearchHit? {
        if let imdbID = CargoDiscoverPlan.imdbID(fromExternalURL: movie.externalURL) {
            let envelope: FindEnvelope = try await get("find/\(imdbID)", ["external_source": "imdb_id"])
            if let hit = envelope.movieResults.lazy.compactMap({ $0.searchHit(as: .movie, imdbID: imdbID) }).first {
                return hit
            }
        }
        let title = movie.title.isEmpty ? movie.displayTitle : movie.title
        guard !title.isEmpty else { return nil }
        do {
            let found = try await search(title: title, year: movie.year > 0 ? movie.year : nil, type: .movie)
            return CargoIMDbLiteSearchHit(
                tmdbID: found.tmdbID, imdbID: found.imdbID, mediaType: .movie, title: found.title, year: found.year,
                overview: found.overview, posterURL: found.largePosterURL?.absoluteString,
                tmdbRating: found.voteAverage, libraryItemID: nil, isWatchlisted: false
            )
        } catch ClientError.notFound {
            return nil
        }
    }
}
