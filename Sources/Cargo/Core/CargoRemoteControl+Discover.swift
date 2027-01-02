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
        // A film list shows every film, watched ones too, unless the query hides them.
        let isFilmList = if case .filmList = query.source { true } else { false }
        let context: CargoTitleVisibility.Context = query.searchText.isEmpty && !isFilmList ? .discover : .search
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
            var hits = followedTMDBIDs.isEmpty ? hits : hits.filter { !followedTMDBIDs.contains($0.tmdbID) }
            if query.filters.hideWatched {
                hits = hits.filter { hit in hit.ref.map { !index.state(for: $0).isWatched } ?? true }
            }
            return titleVisibility(
                CargoDiscoverPlan.hiding(
                    imdbLiteLibraryStatus(hits, clientID: clientID), filters: query.filters, savedKeys: savedKeys
                ),
                in: context, showWatched: query.showWatched, index: index
            )
        }
        let myServiceIDs = coordinator.state.myServices.map(\.providerID)
        switch CargoDiscoverPlan.plan(for: query, region: TMDBClient.watchRegion, myServiceIDs: myServiceIDs) {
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
                    guard case .tmdb(let tmdbRequest) = CargoDiscoverPlan.plan(
                        for: providerQuery, region: TMDBClient.watchRegion, myServiceIDs: myServiceIDs
                    ) else { break }
                    let (page, pageCachedAt) = try await pageCache.value(
                        for: CargoIMDbLiteProviderPageKey(
                            apiKey: provider.apiKey,
                            page: .discover(providerQuery),
                            contextKey: providerQuery.source == .myServices
                                ? myServiceIDs.sorted().map(String.init).joined(separator: ",")
                                : ""
                        )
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
            // A film list filters on TMDB genre IDs, so it needs no genre names.
            let genreNames = query.filters.genreID == nil || query.source.isFilmList ? [:] : await discoverGenreNames()
            var filtered = CargoDiscoverPlan.filterLocal(entries, query: query, genreNamesByID: genreNames)
            if query.source.isFilmList {
                filtered = CargoDiscoverPlan.sortFilmList(filtered, by: query.filters.sortBy)
            }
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
        case .empty:
            return ([], nil)
        case .filmList(let list):
            return (coordinator.filmListService.discoverEntries(for: list), nil)
        case .chart(let chart):
            if coordinator.needsChillVerification {
                await coordinator.verifyChillConnection()
            }
            guard coordinator.isChillConnected else {
                throw CargoRemoteAPIError.commandFailed("Connect Chill in Settings → Accounts and sources")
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
        case .collection(let id):
            do {
                let (entries, cachedAt) = try await coordinator.discoverCollectionCache.value(for: id) {
                    let hits = try await provider.collectionParts(id: id)
                    return hits.map { CargoDiscoverListEntry(hit: $0, genreNames: nil) }
                }
                return (entries, cachedAt)
            } catch TMDBClient.ClientError.notFound {
                throw CargoRemoteAPIError.titleNotFound
            } catch {
                throw CargoRemoteAPIError.metadataUnavailable
            }
        case .forYou(let kind):
            let (bundle, cachedAt) = try await recommendationBundle(kind: kind, provider: provider)
            return (bundle.forYou.map { CargoDiscoverListEntry(hit: $0, genreNames: nil) }, cachedAt)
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
    nonisolated static func mapExtensionCatalog(
        _ items: [CargoExtensionCatalogItem], kind: CargoDiscoverKind?, provider: TMDBClient
    ) async -> [CargoDiscoverListEntry] {
        let wanted = kind.map { selected in items.filter { $0.mediaType == selected.mediaType } } ?? items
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
                    guard let enriched = await Self.matchCatalogItem(item, provider: provider) else { return (index, nil) }
                    return (index, CargoDiscoverListEntry(hit: enriched, genreNames: nil))
                }
            }
            for _ in 0..<limit { start() }
            while let (index, entry) = await group.next() {
                if let entry { matched[index] = entry }
                start()
            }
        }
        var seen = Set<String>()
        return wanted.indices.compactMap { matched[$0] }.filter { seen.insert($0.hit.rowKey).inserted }
    }

    nonisolated static func matchCatalogItem(
        _ item: CargoExtensionCatalogItem, provider: TMDBClient
    ) async -> CargoIMDbLiteSearchHit? {
        guard let base = try? await provider.discoverHit(for: item) else { return nil }
        return enrichedCatalogHit(base: base, from: item)
    }

    nonisolated static func enrichedCatalogHit(
        base: CargoIMDbLiteSearchHit, from item: CargoExtensionCatalogItem
    ) -> CargoIMDbLiteSearchHit {
        CargoIMDbLiteSearchHit(
            tmdbID: base.tmdbID,
            imdbID: base.imdbID,
            mediaType: base.mediaType,
            title: base.title,
            year: base.year,
            overview: base.overview,
            posterURL: base.posterURL,
            tmdbRating: base.tmdbRating,
            libraryItemID: base.libraryItemID,
            isWatchlisted: base.isWatchlisted,
            returningSeason: base.returningSeason,
            episodeTitle: item.episodeTitle,
            season: item.season,
            episode: item.episode,
            stillURL: item.stillURL,
            runtimeMinutes: item.runtimeMinutes,
            airDate: item.airDate
        )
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

struct CargoDiscoverRecommendationBundle: Sendable {
    let response: CargoDiscoverRecommendationsResponse
    let forYou: [CargoIMDbLiteSearchHit]
}

// MARK: Extra Discover endpoints (#449)

/// Resident Discover lookups, saved views, custom TV networks, and personal recommendations.
@MainActor
protocol CargoDiscoverExtraProviding: AnyObject {
    func discoverKeywords(query: String) async throws -> [CargoDiscoverKeyword]
    func discoverCollections(query: String) async throws -> [CargoDiscoverCollection]
    func discoverNetworks(query: String?) async throws -> CargoDiscoverNetworksResponse
    func discoverSavedViews(_ request: CargoSavedDiscoverViewRequest) async throws -> [CargoSavedDiscoverView]
    func discoverCustomNetworks(_ request: CargoCustomNetworkRequest) async throws -> [CargoTVNetwork]
    func discoverRecommendations(
        kind: CargoDiscoverKind, showWatched: Bool, clientID: UUID?
    ) async throws -> CargoDiscoverRecommendationsResponse
}

extension CargoRemoteController: CargoDiscoverExtraProviding {
    func discoverKeywords(query: String) async throws -> [CargoDiscoverKeyword] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let provider = try discoverProvider()
        do {
            return try await provider.searchKeywords(query: trimmed)
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func discoverCollections(query: String) async throws -> [CargoDiscoverCollection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let provider = try discoverProvider()
        do {
            return try await provider.searchCollections(query: trimmed)
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func discoverNetworks(query: String?) async throws -> CargoDiscoverNetworksResponse {
        let countries = CargoTVNetworks.withCustom(
            coordinator.state.customTVNetworks, region: TMDBClient.watchRegion
        ).map(CargoDiscoverNetworkCountry.init)
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return CargoDiscoverNetworksResponse(countries: countries, matches: [])
        }
        let allKnown = countries.flatMap(\.networks)
        if let id = Int(trimmed), id > 0 {
            if let known = allKnown.first(where: { $0.id == id }) {
                return CargoDiscoverNetworksResponse(countries: countries, matches: [known])
            }
            if let provider = try? discoverProvider(), let fetched = try? await provider.networkDetail(id: id) {
                return CargoDiscoverNetworksResponse(countries: countries, matches: [fetched])
            }
            return CargoDiscoverNetworksResponse(countries: countries, matches: [])
        }
        var seen = Set<Int>()
        var matches = allKnown.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) && seen.insert($0.id).inserted
        }
        if matches.isEmpty, let provider = try? discoverProvider(),
           let found = try? await provider.searchTVNetworks(query: trimmed) {
            matches = found.filter { seen.insert($0.id).inserted }
        }
        return CargoDiscoverNetworksResponse(countries: countries, matches: matches)
    }

    func discoverSavedViews(_ request: CargoSavedDiscoverViewRequest) async throws -> [CargoSavedDiscoverView] {
        switch request.action {
        case .list:
            return coordinator.state.savedDiscoverViews
        case .save:
            guard let view = request.view?.sanitized() else {
                throw CargoRemoteAPIError.badRequest("Give a view name and a valid Discover query.")
            }
            var nextState = coordinator.state
            var views = nextState.savedDiscoverViews
            views.removeAll { $0.id == view.id }
            views.insert(view, at: 0)
            nextState.savedDiscoverViews = CargoSavedDiscoverView.sanitized(views)
            nextState.lastUpdated = Date()
            try persistDiscoverState(nextState)
            return nextState.savedDiscoverViews
        case .remove:
            guard let id = request.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                throw CargoRemoteAPIError.badRequest("Give the saved view ID to remove.")
            }
            var nextState = coordinator.state
            nextState.savedDiscoverViews.removeAll { $0.id == id }
            nextState.lastUpdated = Date()
            try persistDiscoverState(nextState)
            return nextState.savedDiscoverViews
        }
    }

    func discoverCustomNetworks(_ request: CargoCustomNetworkRequest) async throws -> [CargoTVNetwork] {
        switch request.action {
        case .list:
            return coordinator.state.customTVNetworks
        case .add:
            guard let raw = request.network, raw.id > 0 else {
                throw CargoRemoteAPIError.badRequest("Give a valid TMDB network ID.")
            }
            var network = raw
            if network.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let provider = try discoverProvider()
                do {
                    network = try await provider.networkDetail(id: raw.id)
                } catch TMDBClient.ClientError.notFound {
                    throw CargoRemoteAPIError.badRequest("TMDB has no network with ID \(raw.id).")
                } catch {
                    throw CargoRemoteAPIError.metadataUnavailable
                }
            }
            guard let clean = CargoTVNetwork.sanitized([network]).first else {
                throw CargoRemoteAPIError.badRequest("Give a valid network name.")
            }
            var nextState = coordinator.state
            var networks = nextState.customTVNetworks
            networks.removeAll { $0.id == clean.id }
            networks.insert(clean, at: 0)
            nextState.customTVNetworks = CargoTVNetwork.sanitized(networks)
            nextState.lastUpdated = Date()
            try persistDiscoverState(nextState)
            return nextState.customTVNetworks
        case .remove:
            guard let id = request.id, id > 0 else {
                throw CargoRemoteAPIError.badRequest("Give the network ID to remove.")
            }
            var nextState = coordinator.state
            nextState.customTVNetworks.removeAll { $0.id == id }
            nextState.lastUpdated = Date()
            try persistDiscoverState(nextState)
            return nextState.customTVNetworks
        }
    }

    func discoverRecommendations(
        kind: CargoDiscoverKind, showWatched: Bool, clientID: UUID?
    ) async throws -> CargoDiscoverRecommendationsResponse {
        let provider = try discoverProvider()
        let (bundle, _) = try await recommendationBundle(kind: kind, provider: provider)
        let index = titleStateIndex(clientID: clientID)
        let context: CargoTitleVisibility.Context = .discover
        let filteredSections = bundle.response.sections.compactMap { section -> CargoPersonalRecommendationSection? in
            let items = titleVisibility(
                imdbLiteLibraryStatus(section.items, clientID: clientID),
                in: context, showWatched: showWatched, index: index
            )
            guard !items.isEmpty else { return nil }
            return CargoPersonalRecommendationSection(
                id: section.id, title: section.title, reason: section.reason, items: items
            )
        }
        return CargoDiscoverRecommendationsResponse(
            kind: kind, sections: filteredSections, generatedAt: bundle.response.generatedAt
        )
    }

    private func persistDiscoverState(_ nextState: CargoState) throws {
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save the change. Try again.")
        }
        coordinator.state = nextState
    }

    private func recommendationBundle(
        kind: CargoDiscoverKind, provider: TMDBClient
    ) async throws -> (CargoDiscoverRecommendationBundle, Date?) {
        let watched = recentWatchedSeeds(for: kind.mediaType)
        guard !watched.isEmpty else {
            let empty = CargoDiscoverRecommendationsResponse(kind: kind, sections: [], generatedAt: Date())
            return (CargoDiscoverRecommendationBundle(response: empty, forYou: []), nil)
        }
        let stamp = watched.map { "\($0.key):\($0.watchedAt.timeIntervalSince1970)" }.joined(separator: ",")
        let cacheKey = "\(provider.apiKey)|\(kind.rawValue)|\(stamp)"
        let titleDetailCache = coordinator.discoverTitleDetailCache
        return try await coordinator.discoverRecommendationsCache.value(for: cacheKey) {
            try await Self.buildRecommendationBundle(
                kind: kind, watched: watched, provider: provider, titleDetailCache: titleDetailCache
            )
        }
    }

    private struct WatchedSeedRef: Sendable {
        let key: String
        let titleKey: CargoIMDbLiteTitleKey
        let watchedAt: Date
    }

    private func recentWatchedSeeds(for mediaType: CargoIMDbLiteMediaType) -> [WatchedSeedRef] {
        let catalog = coordinator.state.personalCatalog
        var latestByKey: [String: WatchedSeedRef] = [:]
        func record(_ title: CargoPersonalTitle, date: Date) {
            guard title.mediaType == mediaType else { return }
            let rawKey: String? = title.tmdbID.map { "tmdb:\(mediaType.rawValue):\($0)" } ?? title.imdbID
            guard let rawKey, let parsed = CargoIMDbLiteTitleKey(rawKey) else { return }
            if let existing = latestByKey[rawKey], existing.watchedAt >= date { return }
            latestByKey[rawKey] = WatchedSeedRef(key: rawKey, titleKey: parsed, watchedAt: date)
        }
        for event in catalog.viewingHistory {
            record(event.title, date: event.watchedAt)
        }
        for entry in catalog.entries where entry.isWatched == true && entry.episode == nil {
            record(entry.title, date: entry.updatedAt)
        }
        return latestByKey.values.sorted {
            if $0.watchedAt != $1.watchedAt { return $0.watchedAt > $1.watchedAt }
            return $0.key < $1.key
        }
        .prefix(6)
        .map { $0 }
    }

    private nonisolated static func buildRecommendationBundle(
        kind: CargoDiscoverKind,
        watched: [WatchedSeedRef],
        provider: TMDBClient,
        titleDetailCache: CargoIMDbLiteCache<String, CargoIMDbLiteTitle>
    ) async throws -> CargoDiscoverRecommendationBundle {
        var seeds: [CargoPersonalRecommendations.SeedTitle] = []
        for item in watched {
            let detailKey = "\(kind.rawValue)|\(item.key)"
            guard let (details, _) = try? await titleDetailCache.value(for: detailKey, load: {
                try await provider.imdbLiteTitle(for: item.titleKey).remoteTitle(ratings: nil)
            }) else { continue }
            let people = (details.directorOrCreatorCredits ?? [])
                .prefix(2)
                .map { CargoPersonalRecommendations.CreditRef(id: $0.id, name: $0.name) }
            let studios = (details.productionCompanies ?? [])
                .prefix(2)
                .map { CargoPersonalRecommendations.CreditRef(id: $0.id, name: $0.name) }
            seeds.append(CargoPersonalRecommendations.SeedTitle(
                tmdbID: details.tmdbID,
                title: details.title,
                mediaType: kind.mediaType,
                watchedAt: item.watchedAt,
                recommendations: details.recommendations ?? [],
                people: people,
                studios: studios
            ))
        }
        guard !seeds.isEmpty else {
            let empty = CargoDiscoverRecommendationsResponse(kind: kind, sections: [], generatedAt: Date())
            return CargoDiscoverRecommendationBundle(response: empty, forYou: [])
        }

        var personPool: CargoPersonalRecommendations.CandidatePool?
        if let topPerson = CargoPersonalRecommendations.topCredits(from: seeds, selector: \.people, limit: 1).first,
           let person = try? await provider.imdbLitePerson(id: topPerson.id) {
            let items = person.credits.map(\.title).filter { $0.mediaType == kind.mediaType }
            if !items.isEmpty {
                personPool = CargoPersonalRecommendations.CandidatePool(ref: topPerson, items: items)
            }
        }

        var studioPool: CargoPersonalRecommendations.CandidatePool?
        if let topStudio = CargoPersonalRecommendations.topCredits(from: seeds, selector: \.studios, limit: 1).first,
           let page = try? await provider.imdbLiteSearch(CargoIMDbLiteSearchRequest(
               query: "", mediaType: kind.mediaType, companyID: topStudio.id
           )),
           !page.results.isEmpty {
            studioPool = CargoPersonalRecommendations.CandidatePool(ref: topStudio, items: page.results)
        }

        // Visibility (including watched and Not Interested) is applied live at read time so Undo works at once.
        let sections = CargoPersonalRecommendations.sections(
            seeds: seeds,
            personPool: personPool,
            studioPool: studioPool,
            excludedTMDBIDs: []
        )
        let forYou = CargoPersonalRecommendations.forYouHits(
            seeds: seeds,
            personPool: personPool,
            studioPool: studioPool,
            excludedTMDBIDs: []
        )
        let response = CargoDiscoverRecommendationsResponse(kind: kind, sections: sections, generatedAt: Date())
        return CargoDiscoverRecommendationBundle(response: response, forYou: forYou)
    }
}
