import CargoRemoteKit
import Foundation
import os

private let discoverLogger = Logger(subsystem: "app.cargo.Cargo", category: "discover")

/// The resident side of `CargoDiscoverQuery`: one resolver for Mac, iPhone, `cargoctl` and MCP.
extension CargoRemoteController {
    /// A filtered Discover page asks the provider for at most this many pages.
    static let discoverFillPages = 5
    /// A filtered Discover page stops asking when it holds this many titles.
    static let discoverFillTarget = 16

    func discover(_ request: CargoDiscoverQuery, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        guard let query = request.validated() else {
            throw CargoRemoteAPIError.badRequest("Choose Movies or TV, one source that fits it, and a valid page.")
        }
        let savedKeys = Set(coordinator.state.imdbLiteBookmarks.map(\.title.id))
        // Discover hides watched and Not Interested titles. Text search shows everything.
        let context: CargoTitleVisibility.Context = query.searchText.isEmpty ? .discover : .search
        let index = titleStateIndex(clientID: clientID)
        // Premieres and On the air leave out the series that Cargo already follows.
        let followedTMDBIDs: Set<Int> = {
            switch query.source {
            case .premieres, .onTheAir: Set(coordinator.state.subscriptions.compactMap(\.tmdbID))
            default: []
            }
        }()
        // The TV sections keep their list for 12 hours. Every other list keeps it for 5 minutes.
        let pageCache: CargoIMDbLiteCache<CargoIMDbLiteProviderPageKey, CargoIMDbLiteSearchPage> = {
            switch query.source {
            case .premieres, .onTheAir: coordinator.discoverSectionCache
            default: coordinator.imdbLitePageCache
            }
        }()
        func visible(_ hits: [CargoIMDbLiteSearchHit]) -> [CargoIMDbLiteSearchHit] {
            let hits = followedTMDBIDs.isEmpty ? hits : hits.filter { !followedTMDBIDs.contains($0.tmdbID) }
            return titleVisibility(
                CargoDiscoverPlan.hiding(
                    imdbLiteLibraryStatus(hits, clientID: clientID), filters: query.filters, savedKeys: savedKeys
                ),
                in: context, showWatched: query.showWatched, index: index
            )
        }
        switch CargoDiscoverPlan.plan(for: query, region: TMDBClient.watchRegion) {
        case .tmdb:
            let provider = try discoverProvider()
            do {
                // A page that loses titles to the filters is topped up from the next provider pages.
                var hits: [CargoIMDbLiteSearchHit] = []
                var pageNumber = query.page
                var nextPage: Int?
                var cachedAt: Date?
                for _ in 0..<Self.discoverFillPages {
                    let providerQuery: CargoDiscoverQuery = {
                        var copy = query
                        copy.page = pageNumber
                        copy.filters = query.filters.providerFilters
                        copy.showWatched = false
                        return copy
                    }()
                    guard case .tmdb(let tmdbRequest) = CargoDiscoverPlan.plan(for: providerQuery, region: TMDBClient.watchRegion) else { break }
                    let (page, pageCachedAt) = try await pageCache.value(
                        for: CargoIMDbLiteProviderPageKey(apiKey: provider.apiKey, page: .discover(providerQuery))
                    ) {
                        try await provider.discoverPage(tmdbRequest, query: providerQuery)
                    }
                    hits += visible(page.results)
                    nextPage = page.nextPage
                    cachedAt = pageCachedAt
                    guard hits.count < Self.discoverFillTarget, let following = page.nextPage else { break }
                    pageNumber = following
                }
                return CargoIMDbLiteSearchPage(results: hits, nextPage: nextPage, cachedAt: cachedAt)
            } catch {
                throw CargoRemoteAPIError.metadataUnavailable
            }
        case .local(let list):
            let (entries, cachedAt) = try await discoverEntries(for: list)
            let genreNames = query.filters.genreID == nil ? [:] : await discoverGenreNames()
            let filtered = CargoDiscoverPlan.filterLocal(entries, query: query, genreNamesByID: genreNames)
            return CargoDiscoverPlan.page(visible(filtered.map(\.hit)), number: query.page, cachedAt: cachedAt)
        }
    }

    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] {
        let provider = try discoverProvider()
        let region = TMDBClient.watchRegion
        do {
            let (streamers, _) = try await coordinator.discoverStreamerCache.value(
                for: "\(provider.apiKey)|\(kind.rawValue)|\(region)"
            ) {
                try await provider.discoverStreamers(kind: kind, region: region)
            }
            return streamers
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    // MARK: Local lists

    private func discoverProvider() throws -> TMDBClient {
        do { return try imdbLiteProvider() } catch { throw CargoRemoteAPIError.metadataUnavailable }
    }

    private func discoverGenreNames() async -> [Int: String] {
        let genres = (try? await imdbLiteGenres()) ?? []
        return Dictionary(genres.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func discoverEntries(
        for list: CargoDiscoverPlan.LocalList
    ) async throws -> (entries: [CargoDiscoverListEntry], cachedAt: Date?) {
        let provider = try discoverProvider()
        switch list {
        case .chart(let chart):
            if coordinator.needsChillVerification {
                await coordinator.verifyChillConnection()
            }
            guard coordinator.isChillConnected else {
                throw CargoRemoteAPIError.commandFailed("Connect Chill in Settings → Sources")
            }
            let chill = coordinator.chillClient
            do {
                let (entries, cachedAt) = try await coordinator.discoverChartCache.value(for: chart) {
                    let movies = try await chill.fetchMovies(source: chart.chillSource)
                    return try await Self.mapChart(chart, movies: movies, provider: provider)
                }
                return (entries, cachedAt)
            } catch let error as CargoRemoteAPIError {
                throw error
            } catch {
                discoverLogger.error("chart \(chart.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                throw CargoRemoteAPIError.commandFailed("Chill could not load \(chart.title): \(error.localizedDescription)")
            }
        case .returning:
            return (returningEntries(), nil)
        case .extensionCatalog(let extensionID, let catalogID, let kind):
            return try await extensionCatalogEntries(
                extensionID: extensionID, catalogID: catalogID, kind: kind, provider: provider
            )
        case .personCredits(let id):
            do {
                let person = try await provider.imdbLitePerson(id: id)
                let hits = person.credits.map(\.title).filter { $0.mediaType == .tv }
                    .sorted { ($0.year ?? 0, $1.title) > ($1.year ?? 0, $0.title) }
                return (hits.map { CargoDiscoverListEntry(hit: $0, genreNames: nil) }, nil)
            } catch TMDBClient.ClientError.notFound {
                throw CargoRemoteAPIError.personNotFound
            } catch {
                throw CargoRemoteAPIError.metadataUnavailable
            }
        }
    }

    /// The items of an extension catalog (ADR 0004), matched on TMDB in the extension's order. The resident
    /// reads up to `extensionCatalogMaxItems` items and keeps the list 10 minutes, so the Discover filters and
    /// pages work on it like on a chart. An item with no TMDB match drops out.
    private func extensionCatalogEntries(
        extensionID: String, catalogID: String, kind: CargoDiscoverKind, provider: TMDBClient
    ) async throws -> (entries: [CargoDiscoverListEntry], cachedAt: Date?) {
        let registry = coordinator.extensionRegistry
        let pageLimit = 40
        let maxPages = 5
        do {
            let (entries, cachedAt) = try await coordinator.extensionCatalogCache.value(
                for: "\(extensionID)|\(catalogID)|\(kind.rawValue)"
            ) {
                var items: [CargoExtensionCatalogItem] = []
                for page in 1...maxPages {
                    let response = try await registry.fetchCatalog(
                        extensionID: extensionID, catalogID: catalogID,
                        request: CargoExtensionCatalogRequest(kind: kind.mediaType, page: page, limit: pageLimit)
                    )
                    items += response.items
                    guard response.hasMore, !response.items.isEmpty else { break }
                }
                return await Self.mapExtensionCatalog(items, kind: kind, provider: provider)
            }
            return (entries, cachedAt)
        } catch let error as CargoRemoteAPIError {
            throw error
        } catch {
            let message = CargoExtensionRegistry.publicMessage(error)
            discoverLogger.error("extension catalog \(catalogID, privacy: .public) failed: \(message, privacy: .public)")
            throw CargoRemoteAPIError.commandFailed(message)
        }
    }

    /// Matches each extension item on TMDB, six lookups at a time, and keeps the extension's order.
    private nonisolated static func mapExtensionCatalog(
        _ items: [CargoExtensionCatalogItem], kind: CargoDiscoverKind, provider: TMDBClient
    ) async -> [CargoDiscoverListEntry] {
        let wanted = items.filter { $0.mediaType == kind.mediaType }
        let limit = 6
        var matched: [Int: CargoDiscoverListEntry] = [:]
        await withTaskGroup(of: (Int, CargoDiscoverListEntry?).self) { group in
            var next = 0
            func start() {
                guard next < wanted.count else { return }
                let index = next
                let item = wanted[index]
                next += 1
                group.addTask {
                    let hit = try? await provider.discoverHit(for: item)
                    return (index, hit.map { CargoDiscoverListEntry(hit: $0, genreNames: nil) })
                }
            }
            for _ in 0..<limit { start() }
            while let (index, entry) = await group.next() {
                if let entry { matched[index] = entry }
                start()
            }
        }
        var seen = Set<Int>()
        return wanted.indices.compactMap { matched[$0] }.filter { seen.insert($0.hit.tmdbID).inserted }
    }

    /// The series in the Library that TMDB lists as returning, with a season the Library does not hold (#408).
    /// It reads the metadata cache and the scanned Library, so it needs no TMDB call and no cache of its own.
    /// Each hit carries the season in `returningSeason`.
    private func returningEntries() -> [CargoDiscoverListEntry] {
        let state = coordinator.state
        let hits: [CargoIMDbLiteSearchHit] = state.libraryItems.compactMap { item in
            guard item.kind == .show, let metadata = state.metadata[item.id], metadata.mediaType == .tv,
                  let season = CargoReturningSeries.newSeasonBeyondLibrary(
                      CargoCoordinator.returningFacts(metadata), librarySeasons: item.episodes.filter { !$0.value.isEmpty }.keys
                  ) else { return nil }
            return CargoIMDbLiteSearchHit(
                tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, mediaType: .tv, title: metadata.title,
                year: metadata.year, overview: metadata.overview, posterURL: metadata.largePosterURL?.absoluteString,
                tmdbRating: metadata.voteAverage, libraryItemID: item.id, isWatchlisted: false, returningSeason: season
            )
        }
        var seen = Set<Int>()
        return hits
            .filter { seen.insert($0.tmdbID).inserted }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { CargoDiscoverListEntry(hit: $0, genreNames: nil) }
    }

    /// Maps each Chill movie to a TMDB hit, six lookups at a time, and keeps the Chill order.
    /// Movies with no match drop out. The log records the match rate.
    private nonisolated static func mapChart(
        _ chart: CargoDiscoverChart, movies: [ChillMovie], provider: TMDBClient
    ) async throws -> [CargoDiscoverListEntry] {
        let limit = 6
        var matched: [Int: CargoDiscoverListEntry] = [:]
        var failures = 0
        await withTaskGroup(of: (Int, CargoDiscoverListEntry?, Bool).self) { group in
            var next = 0
            func start() {
                guard next < movies.count else { return }
                let index = next
                let movie = movies[index]
                next += 1
                group.addTask {
                    do {
                        let hit = try await provider.discoverHit(for: movie)
                        return (index, hit.map { CargoDiscoverListEntry(hit: $0, genreNames: movie.genres) }, false)
                    } catch {
                        return (index, nil, true)
                    }
                }
            }
            for _ in 0..<limit { start() }
            while let (index, entry, failed) = await group.next() {
                if let entry { matched[index] = entry }
                if failed { failures += 1 }
                start()
            }
        }
        let withIMDbLink = movies.filter { CargoDiscoverPlan.imdbID(fromExternalURL: $0.externalURL) != nil }.count
        discoverLogger.info("""
            chart \(chart.rawValue, privacy: .public): matched \(matched.count, privacy: .public) of \(movies.count, privacy: .public), \
            \(withIMDbLink, privacy: .public) with an IMDb link, \(failures, privacy: .public) lookups failed
            """)
        // Most lookups failing means TMDB is down. Do not cache an empty list for an hour.
        if !movies.isEmpty, failures * 2 > movies.count { throw TMDBClient.ClientError.requestFailed("TMDB lookups failed") }
        return movies.indices.compactMap { matched[$0] }
    }
}

// MARK: Title visibility

extension CargoRemoteController {
    /// The index that visibility reads. Watched and Not Interested live in the personal catalog. The TMDB
    /// status of series comes from the metadata cache, so Discover hides an ended series watched to the end.
    func titleStateIndex(clientID: UUID?) -> CargoTitleStateIndex {
        CargoTitleStateIndex(
            personalCatalog: coordinator.state.personalCatalog, seriesMetadata: coordinator.state.seriesStatusMetadata
        )
    }

    /// Drops the hits the visibility rule hides in a context. One rule for every list the resident serves.
    func titleVisibility(
        _ hits: [CargoIMDbLiteSearchHit], in context: CargoTitleVisibility.Context, showWatched: Bool,
        index: CargoTitleStateIndex
    ) -> [CargoIMDbLiteSearchHit] {
        CargoTitleVisibility.filter(hits, in: context, showWatched: showWatched, ref: \.ref) { index.state(for: $0) }
    }
}
