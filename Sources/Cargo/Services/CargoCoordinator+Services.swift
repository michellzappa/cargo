import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// A paired client asks the resident. The resident answers itself.
    private func servicesCall<T>(
        remote: (CargoRemoteAPIClient) async throws -> T,
        local: (CargoRemoteController) async throws -> T
    ) async throws -> T {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else {
                throw CargoRemoteAPIClient.ClientError.invalidResponse
            }
            return try await remote(client)
        }
        return try await local(CargoRemoteController(coordinator: self))
    }

    func servicesConfig() async throws -> CargoServicesConfig {
        try await servicesCall(remote: { try await $0.servicesConfig() }, local: { try await $0.servicesConfig() })
    }

    func setServices(_ services: [CargoMyService]) async throws -> CargoServicesConfig {
        let config = try await servicesCall(
            remote: { try await $0.setServices(services) },
            local: { try await $0.setServices(CargoServicesSetRequest(services: services)) }
        )
        watchlistServiceReport = nil
        return config
    }

    func availability(key: String) async throws -> CargoTitleAvailability {
        try await servicesCall(remote: { try await $0.availability(key: key) }, local: { try await $0.availability(key: key) })
    }

    /// Builds a fresh report and keeps it for the Watchlist filter.
    @discardableResult
    func refreshWatchlistServices() async throws -> CargoWatchlistServiceReport {
        let report = try await servicesCall(
            remote: { try await $0.watchlistServiceReport() }, local: { try await $0.watchlistServiceReport() }
        )
        watchlistServiceReport = report
        return report
    }
}
