import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// Resolves one Discover query. A paired client asks the resident.
    func discover(_ query: CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.discover(query)
        }
        return try await CargoRemoteController(coordinator: self).discover(query, clientID: nil)
    }

    /// The streaming services Discover offers for the resident's region.
    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await client.discoverStreamers(kind: kind)
        }
        return try await CargoRemoteController(coordinator: self).discoverStreamers(kind: kind)
    }

    var dashboardMyServices: [CargoMyService] {
        state.myServices
    }

    var dashboardSavedDiscoverViews: [CargoSavedDiscoverView] {
        if isRemoteClientMode { return remoteClientSession.snapshot?.savedDiscoverViews ?? [] }
        return state.savedDiscoverViews
    }

    var dashboardCustomTVNetworks: [CargoTVNetwork] {
        if isRemoteClientMode { return remoteClientSession.snapshot?.customTVNetworks ?? [] }
        return state.customTVNetworks
    }

    func discoverKeywords(query: String) async throws -> [CargoDiscoverKeyword] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.discoverKeywords(query: query)
        }
        return try await CargoRemoteController(coordinator: self).discoverKeywords(query: query)
    }

    func discoverCollections(query: String) async throws -> [CargoDiscoverCollection] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.discoverCollections(query: query)
        }
        return try await CargoRemoteController(coordinator: self).discoverCollections(query: query)
    }

    func discoverNetworks(query: String? = nil) async throws -> CargoDiscoverNetworksResponse {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.discoverNetworks(query: query)
        }
        return try await CargoRemoteController(coordinator: self).discoverNetworks(query: query)
    }

    @discardableResult
    func discoverSavedViews(_ request: CargoSavedDiscoverViewRequest) async throws -> [CargoSavedDiscoverView] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            let updated = try await client.discoverSavedViews(request)
            await refreshRemoteStateAfterChange()
            return updated
        }
        return try await CargoRemoteController(coordinator: self).discoverSavedViews(request)
    }

    @discardableResult
    func discoverCustomNetworks(_ request: CargoCustomNetworkRequest) async throws -> [CargoTVNetwork] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            let updated = try await client.discoverCustomNetworks(request)
            await refreshRemoteStateAfterChange()
            return updated
        }
        return try await CargoRemoteController(coordinator: self).discoverCustomNetworks(request)
    }

    func discoverRecommendations(kind: CargoDiscoverKind, showWatched: Bool = false) async throws -> CargoDiscoverRecommendationsResponse {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.discoverRecommendations(kind: kind, showWatched: showWatched)
        }
        return try await CargoRemoteController(coordinator: self).discoverRecommendations(
            kind: kind, showWatched: showWatched, clientID: nil
        )
    }

    var dashboardDestinations: [CargoDestinationSummary] {
        if isRemoteClientMode {
            return remoteClientSession.snapshot?.extensionDestinations ?? []
        }
        return CargoDestinationService.destinations(coordinator: self)
    }

    func loadDiscoverDestinations() async throws -> [CargoDestinationSummary] {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.discoverDestinations().destinations
        }
        return CargoDestinationService.destinations(coordinator: self)
    }

    func loadDiscoverDestination(_ request: CargoDestinationPageRequest) async throws -> CargoDestinationPage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.discoverDestination(request)
        }
        return try await CargoRemoteController(coordinator: self).discoverDestination(request, clientID: nil)
    }

    func loadExtensionVideoChannel(
        extensionID: String,
        sourceID: String,
        channelID: String,
        cursor: String? = nil
    ) async throws -> CargoExtensionVideoChannelResponse {
        let request = CargoExtensionVideoChannelRequest(channelID: channelID, cursor: cursor)
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.extensionVideoChannel(extensionID: extensionID, sourceID: sourceID, request: request)
        }
        return try await CargoRemoteController(coordinator: self).extensionVideoChannel(
            extensionID: extensionID, sourceID: sourceID, request: request
        )
    }

    private func refreshRemoteStateAfterChange() async {
        guard isRemoteClientMode else { return }
        await remoteClientSession.refresh()
    }
}
