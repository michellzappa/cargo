import CargoRemoteKit
import Foundation

/// Builds, synthesizes, and enriches `CargoDestinationSummary` and `CargoDestinationPage`
/// values for `/v1/discover/destinations`, `/v1/discover/destination`, and
/// `/v1/extensions/{ext}/destinations/{dest}` (ADR 0004, #453).
@MainActor
enum CargoDestinationService {
    private static let durationFacet = CargoDestinationFacet(
        id: "duration",
        label: "Duration",
        options: [
            CargoDestinationFacetOption(id: "short", label: "Under 10 min"),
            CargoDestinationFacetOption(id: "medium", label: "10 to 35 min"),
            CargoDestinationFacetOption(id: "long", label: "35 to 90 min"),
            CargoDestinationFacetOption(id: "feature", label: "90 min+")
        ]
    )

    private static let kindFacet = CargoDestinationFacet(
        id: "kind",
        label: "Type",
        options: [
            CargoDestinationFacetOption(id: "tv", label: "TV"),
            CargoDestinationFacetOption(id: "movie", label: "Movies")
        ]
    )

    private static let tmdbSorts: [CargoDestinationSort] = CargoDiscoverSort.allCases.map {
        CargoDestinationSort(id: $0.rawValue, label: $0.title)
    }

    static func destinations(coordinator: CargoCoordinator) -> [CargoDestinationSummary] {
        let summaries = coordinator.extensionRegistry.summaries()
        var result = CargoRemoteSnapshot.extensionDestinations(summaries)

        // Zero-boilerplate destinations for extensions that expose video sources or catalogs without explicit pages.
        for summary in summaries where summary.enabled && summary.online && summary.destinations.isEmpty {
            guard !summary.videoSources.isEmpty || !summary.catalogs.isEmpty else { continue }
            result.append(defaultExtensionSummary(for: summary))
        }

        if coordinator.youtubeQuickStatus().isReady || !coordinator.extensionRegistry.enabledVideoSources().isEmpty {
            result.append(videoSummary())
        }

        for view in coordinator.state.savedDiscoverViews {
            let subtitle = view.query.searchText.isEmpty ? view.query.kind.title : view.query.searchText
            result.append(
                CargoDestinationSummary(
                    id: "view:\(view.id)",
                    sourceLabel: "Saved View",
                    name: view.name,
                    tagline: subtitle,
                    symbol: "bookmark",
                    kind: .collection,
                    isBuiltIn: true,
                    isPinned: view.pinnedOnHome,
                    supportsSearch: true,
                    supportsSurprise: true,
                    sorts: tmdbSorts
                )
            )
        }

        for service in coordinator.state.myServices {
            result.append(
                CargoDestinationSummary(
                    id: "streamer:\(service.providerID)",
                    sourceLabel: "My Services",
                    name: service.name,
                    tagline: "Movies and TV streaming on \(service.name)",
                    symbol: "play.square.stack",
                    logoURL: service.logoURL,
                    kind: .network,
                    isBuiltIn: true,
                    isPinned: false,
                    supportsSearch: true,
                    supportsSurprise: true,
                    facets: [kindFacet],
                    sorts: tmdbSorts
                )
            )
        }

        for network in coordinator.state.customTVNetworks {
            result.append(
                CargoDestinationSummary(
                    id: "network:\(network.id)",
                    sourceLabel: "TV Network",
                    name: network.name,
                    tagline: network.originCountry ?? "TV series on \(network.name)",
                    symbol: "antenna.radiowaves.left.and.right",
                    logoURL: network.logoURL,
                    kind: .network,
                    isBuiltIn: true,
                    isPinned: false,
                    supportsSearch: true,
                    supportsSurprise: true,
                    sorts: tmdbSorts
                )
            )
        }

        return result
    }

    static func fetchExtensionDestination(
        controller: CargoRemoteController,
        extensionID: String,
        destinationID: String,
        request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage {
        let cleanRequest = request.sanitized()
        let coordinator = controller.coordinator
        if destinationID == "default",
           let summary = coordinator.extensionRegistry.summaries().first(where: { $0.id == extensionID }),
           summary.enabled, summary.online,
           !summary.destinations.contains(where: { $0.id == "default" }),
           (!summary.videoSources.isEmpty || !summary.catalogs.isEmpty) {
            return try await buildDefaultExtensionPage(
                summary: summary, controller: controller, request: cleanRequest, clientID: clientID
            )
        }
        let rawPage = try await coordinator.extensionRegistry.fetchDestination(
            extensionID: extensionID, destinationID: destinationID, request: cleanRequest
        )
        return await enrichPage(
            rawPage, extensionID: extensionID, controller: controller, clientID: clientID
        )
    }

    static func fetchDestination(
        controller: CargoRemoteController,
        request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage {
        let cleanRequest = request.sanitized()
        guard let id = cleanRequest.destinationID, !id.isEmpty else {
            throw CargoRemoteAPIError.badRequest("Give a destinationID.")
        }

        if id.hasPrefix("ext:") {
            let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3,
                  CargoExtensionProtocol.isValidIdentifier(parts[1]),
                  CargoExtensionProtocol.isValidIdentifier(parts[2]) else {
                throw CargoRemoteAPIError.badRequest("Give a valid extension destination ID.")
            }
            return try await fetchExtensionDestination(
                controller: controller, extensionID: parts[1], destinationID: parts[2],
                request: cleanRequest, clientID: clientID
            )
        }

        if id == "video" {
            return try await buildVideoPage(controller: controller, request: cleanRequest)
        }

        if id.hasPrefix("view:") {
            let viewID = String(id.dropFirst(5))
            guard let view = controller.coordinator.state.savedDiscoverViews.first(where: { $0.id == viewID }) else {
                throw CargoExtensionRegistryError.destinationNotFound(id)
            }
            let summary = CargoDestinationSummary(
                id: id,
                sourceLabel: "Saved View",
                name: view.name,
                tagline: view.query.searchText.isEmpty ? view.query.kind.title : view.query.searchText,
                symbol: "bookmark",
                kind: .collection,
                isBuiltIn: true,
                isPinned: view.pinnedOnHome,
                supportsSearch: true,
                supportsSurprise: true,
                sorts: tmdbSorts
            )
            return try await buildTMDBPage(
                summary: summary,
                baseQuery: view.query,
                allowKindOverride: false,
                controller: controller,
                request: cleanRequest,
                clientID: clientID
            )
        }

        if id.hasPrefix("streamer:"), let providerID = Int(id.dropFirst(9)), providerID > 0 {
            let configured = controller.coordinator.state.myServices.first { $0.providerID == providerID }
            let knownName: String? = configured?.name
            let logoURL: String? = configured?.logoURL
            let resolvedName: String?
            let resolvedLogo: String?
            if let knownName {
                resolvedName = knownName
                resolvedLogo = logoURL
            } else {
                let streamers = (try? await controller.discoverStreamers(kind: .tv)) ?? []
                if let match = streamers.first(where: { $0.providerID == providerID }) {
                    resolvedName = match.name
                    resolvedLogo = match.logoURL
                } else {
                    let movieStreamers = (try? await controller.discoverStreamers(kind: .movie)) ?? []
                    let movieMatch = movieStreamers.first(where: { $0.providerID == providerID })
                    resolvedName = movieMatch?.name
                    resolvedLogo = movieMatch?.logoURL
                }
            }
            guard let name = resolvedName else {
                throw CargoExtensionRegistryError.destinationNotFound(id)
            }
            let summary = CargoDestinationSummary(
                id: id,
                sourceLabel: "My Services",
                name: name,
                tagline: "Movies and TV streaming on \(name)",
                symbol: "play.square.stack",
                logoURL: resolvedLogo,
                kind: .network,
                isBuiltIn: true,
                isPinned: false,
                supportsSearch: true,
                supportsSurprise: true,
                facets: [kindFacet],
                sorts: tmdbSorts
            )
            let kind: CargoDiscoverKind = cleanRequest.facets["kind"] == "movie" ? .movie : .tv
            let baseQuery = CargoDiscoverQuery(kind: kind, source: .streamer(providerID: providerID, name: name))
            return try await buildTMDBPage(
                summary: summary,
                baseQuery: baseQuery,
                allowKindOverride: true,
                controller: controller,
                request: cleanRequest,
                clientID: clientID
            )
        }

        if id.hasPrefix("network:"), let networkID = Int(id.dropFirst(8)), networkID > 0 {
            let network = try await resolveNetwork(id: networkID, controller: controller)
            guard let network else {
                throw CargoExtensionRegistryError.destinationNotFound(id)
            }
            let summary = CargoDestinationSummary(
                id: id,
                sourceLabel: "TV Network",
                name: network.name,
                tagline: network.originCountry ?? "TV series on \(network.name)",
                symbol: "antenna.radiowaves.left.and.right",
                logoURL: network.logoURL,
                kind: .network,
                isBuiltIn: true,
                isPinned: false,
                supportsSearch: true,
                supportsSurprise: true,
                sorts: tmdbSorts
            )
            let baseQuery = CargoDiscoverQuery(kind: .tv, source: .network(id: network.id, name: network.name))
            return try await buildTMDBPage(
                summary: summary,
                baseQuery: baseQuery,
                allowKindOverride: false,
                controller: controller,
                request: cleanRequest,
                clientID: clientID
            )
        }

        throw CargoExtensionRegistryError.destinationNotFound(id)
    }

    // MARK: - Zero-boilerplate summaries and pages

    private static func defaultExtensionSummary(for summary: CargoRemoteExtensionSummary) -> CargoDestinationSummary {
        CargoDestinationSummary(
            id: "ext:\(summary.id):default",
            extensionID: summary.id,
            destinationID: "default",
            sourceLabel: summary.name,
            name: summary.name,
            tagline: summary.description,
            symbol: "play.tv",
            logoURL: nil,
            kind: summary.videoSources.isEmpty ? .collection : .channel,
            isBuiltIn: false,
            isPinned: false,
            supportsSearch: summary.videoSources.contains(where: \.supportsSearch),
            supportsSurprise: true,
            facets: summary.videoSources.isEmpty ? [] : [durationFacet],
            sorts: []
        )
    }

    private static func buildDefaultExtensionPage(
        summary: CargoRemoteExtensionSummary,
        controller: CargoRemoteController,
        request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage {
        let destSummary = defaultExtensionSummary(for: summary)
        let coordinator = controller.coordinator
        let excludedVideos = coordinator.youtubeDiscoverExcludedVideoIDs()

        if let collectionID = request.collectionID, !collectionID.isEmpty {
            if collectionID.hasPrefix("vid:") {
                let sourceID = String(collectionID.dropFirst(4))
                let title = summary.videoSources.first(where: { $0.id == sourceID })?.name ?? sourceID
                let feed: CargoExtensionVideoFeedResponse
                if !request.query.isEmpty,
                   summary.videoSources.first(where: { $0.id == sourceID })?.supportsSearch == true {
                    feed = try await coordinator.extensionRegistry.searchVideo(
                        extensionID: summary.id, sourceID: sourceID,
                        request: CargoExtensionVideoSearchRequest(query: request.query, cursor: request.cursor, limit: 40)
                    )
                } else {
                    feed = try await coordinator.extensionRegistry.fetchVideoFeed(
                        extensionID: summary.id, sourceID: sourceID,
                        request: CargoExtensionVideoFeedRequest(cursor: request.cursor, limit: 40)
                    )
                }
                let items = feed.items.compactMap { item -> CargoDestinationItem? in
                    guard matchesVideoFilter(item, query: request.query, durationFacet: request.facets["duration"]) else {
                        return nil
                    }
                    let hit = item.searchHit(extensionID: summary.id, sourceID: sourceID)
                    return CargoDestinationItem(videoHit: hit, isWatched: excludedVideos.contains(item.id))
                }
                return CargoDestinationPage(
                    destination: destSummary,
                    title: title,
                    subtitle: summary.name,
                    breadcrumbs: [
                        CargoDestinationBreadcrumb(collectionID: nil, title: summary.name),
                        CargoDestinationBreadcrumb(collectionID: collectionID, title: title)
                    ],
                    sections: [
                        CargoDestinationSection(
                            type: .grid,
                            id: collectionID,
                            title: title,
                            items: items,
                            nextCursor: feed.nextCursor,
                            hasMore: feed.hasMore
                        )
                    ]
                ).sanitized()
            }

            if collectionID.hasPrefix("cat:") {
                let parts = collectionID.dropFirst(4).split(separator: ":", maxSplits: 1).map(String.init)
                let catalogID = parts.first ?? ""
                let kindRaw = parts.count > 1 ? parts[1] : "tv"
                let kind: CargoDiscoverKind = kindRaw == "movie" ? .movie : .tv
                let catalogName = summary.catalogs.first(where: { $0.id == catalogID })?.name ?? catalogID
                let page = try await controller.discover(
                    CargoDiscoverQuery(
                        kind: kind,
                        source: .extensionCatalog(extensionID: summary.id, catalogID: catalogID, name: catalogName),
                        searchText: request.query,
                        page: max(1, Int(request.cursor ?? "") ?? 1)
                    ),
                    clientID: clientID
                )
                let index = controller.titleStateIndex(clientID: clientID)
                let items = page.results.map { hit in
                    let watched = hit.ref.map { index.state(for: $0).isWatched } ?? false
                    return CargoDestinationItem(hit: hit, isWatched: watched)
                }
                return CargoDestinationPage(
                    destination: destSummary,
                    title: catalogName,
                    subtitle: summary.name,
                    breadcrumbs: [
                        CargoDestinationBreadcrumb(collectionID: nil, title: summary.name),
                        CargoDestinationBreadcrumb(collectionID: collectionID, title: catalogName)
                    ],
                    sections: [
                        CargoDestinationSection(
                            type: .grid,
                            id: collectionID,
                            title: catalogName,
                            items: items,
                            nextCursor: page.nextPage.map(String.init),
                            hasMore: page.nextPage != nil
                        )
                    ]
                ).sanitized()
            }
        }

        // Root page for extension with no declared destinations.
        var sections: [CargoDestinationSection] = []
        var tiles: [CargoDestinationTile] = []

        for source in summary.videoSources {
            tiles.append(CargoDestinationTile(
                title: source.name,
                subtitle: "Video source",
                symbol: "play.tv",
                collectionID: "vid:\(source.id)"
            ))
        }
        for catalog in summary.catalogs {
            let kindRaw = catalog.kinds.first?.rawValue ?? "tv"
            tiles.append(CargoDestinationTile(
                title: catalog.name,
                subtitle: catalog.group ?? "Catalog",
                symbol: "film.stack",
                collectionID: "cat:\(catalog.id):\(kindRaw)"
            ))
        }
        if tiles.count > 1 {
            sections.append(CargoDestinationSection(type: .tiles, id: "portals", title: "Collections", tiles: tiles))
        }

        var firstHero: CargoDestinationItem?
        for source in summary.videoSources.prefix(4) {
            guard let feed = try? await coordinator.extensionRegistry.fetchVideoFeed(
                extensionID: summary.id, sourceID: source.id,
                request: CargoExtensionVideoFeedRequest(limit: 16)
            ) else { continue }
            let items = feed.items.compactMap { item -> CargoDestinationItem? in
                guard matchesVideoFilter(item, query: request.query, durationFacet: request.facets["duration"]) else {
                    return nil
                }
                let hit = item.searchHit(extensionID: summary.id, sourceID: source.id)
                return CargoDestinationItem(videoHit: hit, isWatched: excludedVideos.contains(item.id))
            }
            guard !items.isEmpty else { continue }
            if firstHero == nil { firstHero = items.first }
            sections.append(CargoDestinationSection(
                type: .shelf,
                id: "shelf-vid-\(source.id)",
                title: source.name,
                layout: items.contains(where: \.isLive) ? .live : .landscape,
                seeAllCollectionID: "vid:\(source.id)",
                items: items
            ))
        }

        for catalog in summary.catalogs.prefix(4) {
            let kind: CargoDiscoverKind = catalog.kinds.contains(.tv) ? .tv : .movie
            guard let page = try? await controller.discover(
                CargoDiscoverQuery(
                    kind: kind,
                    source: .extensionCatalog(extensionID: summary.id, catalogID: catalog.id, name: catalog.name),
                    searchText: request.query,
                    page: 1
                ),
                clientID: clientID
            ), !page.results.isEmpty else { continue }
            let index = controller.titleStateIndex(clientID: clientID)
            let items = page.results.prefix(20).map { hit in
                let watched = hit.ref.map { index.state(for: $0).isWatched } ?? false
                return CargoDestinationItem(hit: hit, isWatched: watched)
            }
            if firstHero == nil { firstHero = items.first }
            sections.append(CargoDestinationSection(
                type: .shelf,
                id: "shelf-cat-\(catalog.id)",
                title: catalog.name,
                subtitle: catalog.group,
                layout: catalog.presentation == .episode ? .landscape : .poster,
                seeAllCollectionID: "cat:\(catalog.id):\(kind.rawValue)",
                items: Array(items)
            ))
        }

        if let hero = firstHero {
            sections.insert(CargoDestinationSection(
                type: .hero, id: "hero", title: hero.title, subtitle: hero.subtitle,
                backdropURL: hero.imageURL, heroItem: hero
            ), at: 0)
        }

        return CargoDestinationPage(
            destination: destSummary,
            title: summary.name,
            subtitle: summary.description,
            breadcrumbs: [],
            sections: sections
        ).sanitized()
    }

    // MARK: - Built-in Video portal

    private static func videoSummary() -> CargoDestinationSummary {
        CargoDestinationSummary(
            id: "video",
            sourceLabel: "Built-in",
            name: "Video",
            tagline: "Open video, talks, channels and feeds",
            symbol: "play.tv",
            kind: .channel,
            isBuiltIn: true,
            isPinned: true,
            supportsSearch: true,
            supportsSurprise: true,
            facets: [durationFacet]
        )
    }

    private static func buildVideoPage(
        controller: CargoRemoteController,
        request: CargoDestinationPageRequest
    ) async throws -> CargoDestinationPage {
        let summary = videoSummary()
        let coordinator = controller.coordinator
        let excluded = coordinator.youtubeDiscoverExcludedVideoIDs()
        let videoSources = coordinator.extensionRegistry.enabledVideoSources()
        let durationFilter = request.facets["duration"]
        let queryText = request.query.trimmingCharacters(in: .whitespacesAndNewlines)

        if let collectionID = request.collectionID, !collectionID.isEmpty {
            if collectionID.hasPrefix("src:") {
                let parts = collectionID.dropFirst(4).split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { throw CargoExtensionRegistryError.destinationNotFound(collectionID) }
                let extID = parts[0]
                let sourceID = parts[1]
                let sourceSummary = videoSources.first { $0.extensionID == extID && $0.source.id == sourceID }
                let feed: CargoExtensionVideoFeedResponse
                if !queryText.isEmpty, sourceSummary?.source.supportsSearch == true {
                    feed = try await coordinator.extensionRegistry.searchVideo(
                        extensionID: extID, sourceID: sourceID,
                        request: CargoExtensionVideoSearchRequest(query: queryText, cursor: request.cursor, limit: 40)
                    )
                } else {
                    feed = try await coordinator.extensionRegistry.fetchVideoFeed(
                        extensionID: extID, sourceID: sourceID,
                        request: CargoExtensionVideoFeedRequest(cursor: request.cursor, limit: 40)
                    )
                }
                let items = feed.items.compactMap { item -> CargoDestinationItem? in
                    guard matchesVideoFilter(item, query: queryText, durationFacet: durationFilter) else { return nil }
                    return CargoDestinationItem(
                        videoHit: item.searchHit(extensionID: extID, sourceID: sourceID),
                        isWatched: excluded.contains(item.id)
                    )
                }
                let title = sourceSummary?.source.name ?? sourceID
                return CargoDestinationPage(
                    destination: summary,
                    title: title,
                    subtitle: sourceSummary?.extensionName ?? "Video source",
                    breadcrumbs: [
                        CargoDestinationBreadcrumb(collectionID: nil, title: "Video"),
                        CargoDestinationBreadcrumb(collectionID: collectionID, title: title)
                    ],
                    sections: [
                        CargoDestinationSection(
                            type: .grid, id: collectionID, title: title, items: items,
                            nextCursor: feed.nextCursor, hasMore: feed.hasMore
                        )
                    ]
                ).sanitized()
            }

            if collectionID.hasPrefix("row:") {
                let rowID = String(collectionID.dropFirst(4))
                let state = await coordinator.youtubeDiscoverState(row: rowID, refresh: false)
                guard let row = state.rows.first(where: { $0.id == rowID }) else {
                    throw CargoExtensionRegistryError.destinationNotFound(collectionID)
                }
                let items = row.items.compactMap { item -> CargoDestinationItem? in
                    guard matchesHitFilter(item.hit, query: queryText, durationFacet: durationFilter) else { return nil }
                    let watched = item.videoID.map { excluded.contains($0) } ?? false
                    return CargoDestinationItem(videoHit: item.hit, isWatched: watched)
                }
                return CargoDestinationPage(
                    destination: summary,
                    title: row.title,
                    breadcrumbs: [
                        CargoDestinationBreadcrumb(collectionID: nil, title: "Video"),
                        CargoDestinationBreadcrumb(collectionID: collectionID, title: row.title)
                    ],
                    sections: [CargoDestinationSection(type: .grid, id: collectionID, title: row.title, items: items)]
                ).sanitized()
            }
        }

        // Search or filtered root view
        if !queryText.isEmpty || durationFilter != nil {
            var collected: [CargoDestinationItem] = []
            if !queryText.isEmpty, let searchState = try? await controller.youtubeSearch(query: queryText) {
                for hit in searchState.hits where matchesHitFilter(hit, query: "", durationFacet: durationFilter) {
                    collected.append(CargoDestinationItem(videoHit: hit, isWatched: false))
                }
            }
            let discoverState = await coordinator.youtubeDiscoverState(row: nil, refresh: false)
            var seenIDs = Set(collected.map(\.id))
            for row in discoverState.rows {
                for item in row.items {
                    guard seenIDs.insert(item.hit.id).inserted,
                          matchesHitFilter(item.hit, query: queryText, durationFacet: durationFilter) else { continue }
                    let watched = item.videoID.map { excluded.contains($0) } ?? false
                    collected.append(CargoDestinationItem(videoHit: item.hit, isWatched: watched))
                }
            }
            return CargoDestinationPage(
                destination: summary,
                title: "Video",
                subtitle: queryText.isEmpty ? "Filtered videos" : "Results for \(queryText)",
                sections: [
                    CargoDestinationSection(
                        type: .grid, id: "search-results",
                        title: queryText.isEmpty ? "Filtered Videos" : "Search Results",
                        items: Array(collected.prefix(CargoExtensionProtocol.maxSectionItems))
                    )
                ]
            ).sanitized()
        }

        let state = await coordinator.youtubeDiscoverState(row: nil, refresh: false)
        var sections: [CargoDestinationSection] = []
        var tiles: [CargoDestinationTile] = videoSources.map {
            CargoDestinationTile(
                title: $0.source.name,
                subtitle: $0.extensionName,
                symbol: "play.tv",
                collectionID: "src:\($0.extensionID):\($0.source.id)"
            )
        }
        if state.rows.contains(where: { $0.id == CargoYouTubeDiscoverPlan.liveNowRowID && !$0.items.isEmpty }) {
            tiles.insert(CargoDestinationTile(
                title: "Live now",
                subtitle: "Streams currently on air",
                symbol: "dot.radiowaves.left.and.right",
                collectionID: "row:\(CargoYouTubeDiscoverPlan.liveNowRowID)"
            ), at: 0)
        }

        var heroCandidate: CargoDestinationItem?
        var shelves: [CargoDestinationSection] = []
        for row in state.rows where !row.items.isEmpty {
            let mapped = row.items.prefix(24).map { item -> CargoDestinationItem in
                let watched = item.videoID.map { excluded.contains($0) } ?? false
                return CargoDestinationItem(videoHit: item.hit, isWatched: watched)
            }
            if heroCandidate == nil { heroCandidate = mapped.first }
            shelves.append(
                CargoDestinationSection(
                    type: .shelf,
                    id: "row-\(row.id)",
                    title: row.title,
                    layout: row.id == CargoYouTubeDiscoverPlan.liveNowRowID ? .live : .landscape,
                    seeAllCollectionID: "row:\(row.id)",
                    items: Array(mapped)
                )
            )
        }
        if let hero = heroCandidate {
            sections.append(CargoDestinationSection(
                type: .hero, id: "hero", title: hero.title, subtitle: hero.subtitle,
                backdropURL: hero.imageURL, heroItem: hero
            ))
        }
        if !tiles.isEmpty {
            sections.append(CargoDestinationSection(type: .tiles, id: "sources", title: "Sources", tiles: tiles))
        }
        sections += shelves
        return CargoDestinationPage(
            destination: summary,
            title: "Video",
            subtitle: summary.tagline,
            sections: sections
        ).sanitized()
    }

    // MARK: - TMDB-backed built-in destinations (Saved View / Streamer / Network)

    private static func buildTMDBPage(
        summary: CargoDestinationSummary,
        baseQuery: CargoDiscoverQuery,
        allowKindOverride: Bool,
        controller: CargoRemoteController,
        request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage {
        var query = baseQuery
        if allowKindOverride, let kindFacet = request.facets["kind"], let parsed = CargoDiscoverKind(rawValue: kindFacet) {
            switch query.source {
            case .streamer(let pid, let name):
                query.kind = parsed
                query.source = .streamer(providerID: pid, name: name)
            default:
                query.kind = parsed
            }
        }
        if let sortID = request.sort, let parsedSort = CargoDiscoverSort(rawValue: sortID) {
            query.filters.sortBy = parsedSort
        }
        if !request.query.isEmpty {
            query.searchText = request.query
        }
        query.page = max(1, Int(request.cursor ?? "") ?? 1)

        let page = try await controller.discover(query, clientID: clientID)
        let index = controller.titleStateIndex(clientID: clientID)
        let items = page.results.map { hit -> CargoDestinationItem in
            let watched = hit.ref.map {
                let state = index.state(for: $0)
                return state.isWatched || state.series?.isWatchedToEnd == true
            } ?? false
            return CargoDestinationItem(hit: hit, isWatched: watched)
        }

        var sections: [CargoDestinationSection] = []
        if query.page == 1, request.query.isEmpty, let hero = items.first {
            sections.append(CargoDestinationSection(
                type: .hero, id: "hero", title: hero.title, subtitle: hero.subtitle,
                backdropURL: hero.imageURL, heroItem: hero
            ))
        }
        sections.append(CargoDestinationSection(
            type: .grid,
            id: "titles",
            title: query.kind.title,
            items: items,
            nextCursor: page.nextPage.map(String.init),
            hasMore: page.nextPage != nil
        ))

        return CargoDestinationPage(
            destination: summary,
            title: summary.name,
            subtitle: summary.tagline,
            sections: sections
        ).sanitized()
    }

    private static func resolveNetwork(
        id: Int,
        controller: CargoRemoteController
    ) async throws -> CargoTVNetwork? {
        let countries = CargoTVNetworks.withCustom(
            controller.coordinator.state.customTVNetworks, region: TMDBClient.watchRegion
        )
        if let known = countries.flatMap(\.networks).first(where: { $0.id == id }) {
            return known
        }
        let provider = try controller.imdbLiteProvider()
        return try? await provider.networkDetail(id: id)
    }

    // MARK: - Extension page enrichment

    private struct CatalogKey: Hashable, Sendable {
        let mediaType: CargoIMDbLiteMediaType
        let tmdbID: Int?
        let imdbID: String?
        let title: String
        let year: Int?
        let season: Int?
        let episode: Int?

        init(_ item: CargoExtensionCatalogItem) {
            self.mediaType = item.mediaType
            self.tmdbID = item.tmdbID
            self.imdbID = item.imdbID
            self.title = item.title
            self.year = item.year
            self.season = item.season
            self.episode = item.episode
        }
    }

    private static func enrichPage(
        _ page: CargoDestinationPage,
        extensionID: String,
        controller: CargoRemoteController,
        clientID: UUID?
    ) async -> CargoDestinationPage {
        let coordinator = controller.coordinator
        let summary = coordinator.extensionRegistry.summaries().first(where: { $0.id == extensionID })
        let defaultVideoSourceID = summary?.videoSources.first?.id
        let excludedVideos = coordinator.youtubeDiscoverExcludedVideoIDs()
        let titleIndex = controller.titleStateIndex(clientID: clientID)

        // Match any catalogItem entries on TMDB in bounded concurrency (6 at a time).
        var uniqueItems: [CatalogKey: CargoExtensionCatalogItem] = [:]
        func collect(_ item: CargoDestinationItem?) {
            guard let item, item.hit == nil, let catalogItem = item.catalogItem else { return }
            let key = CatalogKey(catalogItem)
            if uniqueItems[key] == nil { uniqueItems[key] = catalogItem }
        }
        for section in page.sections {
            collect(section.heroItem)
            for item in section.items { collect(item) }
        }

        var matchedCatalogHits: [CatalogKey: CargoIMDbLiteSearchHit] = [:]
        if !uniqueItems.isEmpty, let provider = try? controller.imdbLiteProvider() {
            let pairs = Array(uniqueItems)
            let limit = 6
            var results: [CatalogKey: CargoIMDbLiteSearchHit] = [:]
            await withTaskGroup(of: (CatalogKey, CargoIMDbLiteSearchHit?).self) { group in
                var next = 0
                func start() {
                    guard next < pairs.count else { return }
                    let (key, item) = pairs[next]
                    next += 1
                    group.addTask {
                        (key, await CargoRemoteController.matchCatalogItem(item, provider: provider))
                    }
                }
                for _ in 0..<limit { start() }
                while let (key, hit) = await group.next() {
                    if let hit { results[key] = hit }
                    start()
                }
            }
            let libraryEnriched = controller.imdbLiteLibraryStatus(Array(results.values), clientID: clientID)
            var byRowKey: [String: CargoIMDbLiteSearchHit] = [:]
            for hit in libraryEnriched { byRowKey[hit.rowKey] = hit }
            for (key, hit) in results {
                matchedCatalogHits[key] = byRowKey[hit.rowKey] ?? hit
            }
        }

        func enrichItem(_ item: CargoDestinationItem) -> CargoDestinationItem {
            var hit = item.hit
            if hit == nil, let catalogItem = item.catalogItem {
                hit = matchedCatalogHits[CatalogKey(catalogItem)]
            } else if let existing = hit {
                hit = controller.imdbLiteLibraryStatus([existing], clientID: clientID).first ?? existing
            }

            var videoHit = item.videoHit
            var resolvedVideoID: String?
            if let existingVideo = videoHit {
                switch existingVideo.ref {
                case .extensionVideo(_, _, let id), .youtubeVideo(let id): resolvedVideoID = id
                case .release, .chillEpisode: break
                }
            } else if let videoItem = item.videoItem,
                      let sourceID = item.target?.sourceID ?? defaultVideoSourceID {
                videoHit = videoItem.searchHit(extensionID: extensionID, sourceID: sourceID)
                resolvedVideoID = videoItem.id
            }

            let titleWatched = hit?.ref.map {
                let state = titleIndex.state(for: $0)
                return state.isWatched || state.series?.isWatchedToEnd == true
            } ?? false
            let videoWatched = resolvedVideoID.map { excludedVideos.contains($0) } ?? false
            let isWatched = item.isWatched || titleWatched || videoWatched

            let subtitle: String? = {
                if let explicit = item.subtitle { return explicit }
                if let videoHit, let row = CargoYouTubeResultRow(hit: videoHit) { return row.detailLine }
                if let hit {
                    let parts = [hit.year.map(String.init), hit.episodeLabel].compactMap { $0 }
                    return parts.isEmpty ? nil : parts.joined(separator: " · ")
                }
                return nil
            }()

            return CargoDestinationItem(
                id: item.id,
                title: item.title,
                subtitle: subtitle,
                imageURL: item.imageURL ?? videoHit?.artworkURL ?? hit?.stillURL ?? hit?.posterURL,
                badge: item.badge,
                isLive: item.isLive || videoHit?.isLive == true,
                isWatched: isWatched,
                hit: hit,
                videoHit: videoHit,
                catalogItem: item.catalogItem,
                videoItem: item.videoItem,
                target: item.target
            )
        }

        let sections = page.sections.map { section in
            CargoDestinationSection(
                type: section.type,
                id: section.id,
                title: section.title,
                subtitle: section.subtitle,
                backdropURL: section.backdropURL,
                target: section.target,
                heroItem: section.heroItem.map(enrichItem),
                layout: section.layout,
                seeAllCollectionID: section.seeAllCollectionID,
                tiles: section.tiles,
                channels: section.channels,
                items: section.items.map(enrichItem),
                nextCursor: section.nextCursor,
                hasMore: section.hasMore
            )
        }

        return CargoDestinationPage(
            destination: page.destination,
            title: page.title,
            subtitle: page.subtitle,
            breadcrumbs: page.breadcrumbs,
            sections: sections
        ).sanitized()
    }

    // MARK: - Filter helpers

    private static func matchesVideoFilter(
        _ item: CargoExtensionVideoItem,
        query: String,
        durationFacet: String?
    ) -> Bool {
        if !query.isEmpty {
            let matchTitle = item.title.localizedCaseInsensitiveContains(query)
            let matchChannel = item.channelName?.localizedCaseInsensitiveContains(query) ?? false
            if !matchTitle && !matchChannel { return false }
        }
        return matchesDuration(item.durationSeconds, facet: durationFacet)
    }

    private static func matchesHitFilter(
        _ hit: CargoSearchHit,
        query: String,
        durationFacet: String?
    ) -> Bool {
        if !query.isEmpty {
            let matchTitle = hit.title.localizedCaseInsensitiveContains(query)
            let matchChannel = hit.channel?.localizedCaseInsensitiveContains(query) ?? false
            if !matchTitle && !matchChannel { return false }
        }
        return matchesDuration(hit.durationSeconds, facet: durationFacet)
    }

    private static func matchesDuration(_ seconds: Int?, facet: String?) -> Bool {
        guard let facet, !facet.isEmpty else { return true }
        guard let seconds, seconds > 0 else { return false }
        switch facet {
        case "short": return seconds <= 600
        case "medium": return (601...2100).contains(seconds)
        case "long": return (2101...5400).contains(seconds)
        case "feature": return seconds > 5400
        default: return true
        }
    }
}
