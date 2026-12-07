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

    /// The services TMDB lists with flat-rate streaming in the region, limited to the ones Discover offers.
    func discoverStreamers(kind: CargoDiscoverKind, region: String) async throws -> [CargoDiscoverStreamer] {
        struct Envelope: Decodable { let results: [CargoDiscoverProviderRecord] }
        let envelope: Envelope = try await get("watch/providers/\(kind.rawValue)", ["watch_region": region])
        return CargoDiscoverPlan.streamers(from: envelope.results)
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
