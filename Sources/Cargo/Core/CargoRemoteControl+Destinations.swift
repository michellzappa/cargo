import CargoRemoteKit
import Foundation

/// Resident routes for declarative Discover destinations and per-extension destinations (#453).
@MainActor
protocol CargoRemoteDestinationsProviding: AnyObject {
    func discoverDestinations() -> CargoDestinationListResponse
    func discoverDestination(_ request: CargoDestinationPageRequest, clientID: UUID?) async throws -> CargoDestinationPage
    func extensionDestination(
        extensionID: String,
        destinationID: String,
        request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage
}

extension CargoRemoteController: CargoRemoteDestinationsProviding {
    func discoverDestinations() -> CargoDestinationListResponse {
        CargoDestinationListResponse(destinations: CargoDestinationService.destinations(coordinator: coordinator))
    }

    func discoverDestination(
        _ request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage {
        try await translatingExtensionErrors {
            try await CargoDestinationService.fetchDestination(
                controller: self, request: request, clientID: clientID
            )
        }
    }

    func extensionDestination(
        extensionID: String,
        destinationID: String,
        request: CargoDestinationPageRequest,
        clientID: UUID?
    ) async throws -> CargoDestinationPage {
        try await translatingExtensionErrors {
            try await CargoDestinationService.fetchExtensionDestination(
                controller: self,
                extensionID: extensionID,
                destinationID: destinationID,
                request: request,
                clientID: clientID
            )
        }
    }
}
