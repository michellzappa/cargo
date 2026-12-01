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
}
