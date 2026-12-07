import CargoRemoteKit
import Foundation

/// The body of the local-only route `/v1/local/extensions` (`cargoctl extensions add|remove|refresh`).
/// The token travels in it, so only the CLI token on this Mac opens the route.
struct CargoLocalExtensionsRequest: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable {
        case add, remove, refresh
    }

    var action: Action
    var url: String?
    var token: String?
    var allowNonLoopback: Bool?
    var id: String?
}

/// The extension routes of the resident API (ADR 0004). Clients list, run and act. Only the
/// local CLI adds, removes and refreshes.
@MainActor
protocol CargoRemoteExtensionsProviding: AnyObject {
    func listExtensions() -> [CargoRemoteExtensionSummary]
    func extensionJobs() -> [CargoRemoteExternalJob]
    func manageExtensions(_ request: CargoLocalExtensionsRequest) async throws -> [CargoRemoteExtensionSummary]
    func extensionCatalog(
        extensionID: String, catalogID: String, request: CargoExtensionCatalogRequest
    ) async throws -> CargoExtensionCatalogResponse
    func extensionActionOptions(
        extensionID: String, actionID: String, title: CargoExtensionTitleRef
    ) async throws -> CargoExtensionOptionsResponse
    func runExtensionAction(
        extensionID: String, actionID: String, request: CargoExtensionRunRequest
    ) async throws -> CargoExtensionRunResponse
    func performExtensionJobAction(
        extensionID: String, jobID: String, action: CargoExtensionJobAction
    ) async throws -> CargoExtensionJobActionResponse
}

extension CargoRemoteController: CargoRemoteExtensionsProviding {
    func listExtensions() -> [CargoRemoteExtensionSummary] {
        coordinator.extensionRegistry.summaries()
    }

    func extensionJobs() -> [CargoRemoteExternalJob] {
        coordinator.extensionRegistry.externalJobs()
    }

    func manageExtensions(_ request: CargoLocalExtensionsRequest) async throws -> [CargoRemoteExtensionSummary] {
        let registry = coordinator.extensionRegistry
        // Only the CLI on this Mac reaches this route, so its errors may name the host.
        return try await translatingExtensionErrors(detailed: true) {
            switch request.action {
            case .add:
                guard let url = request.url, !url.isEmpty else {
                    throw CargoRemoteAPIError.badRequest("Give the extension URL, such as http://127.0.0.1:41200.")
                }
                return [try await registry.register(
                    urlString: url, token: request.token, allowNonLoopback: request.allowNonLoopback ?? false
                )]
            case .remove:
                guard let id = request.id else { throw CargoRemoteAPIError.badRequest("Give the extension ID.") }
                return [try registry.remove(id: id)]
            case .refresh:
                return try await registry.refresh(id: request.id)
            }
        }
    }

    func extensionCatalog(
        extensionID: String, catalogID: String, request: CargoExtensionCatalogRequest
    ) async throws -> CargoExtensionCatalogResponse {
        let registry = coordinator.extensionRegistry
        return try await translatingExtensionErrors {
            try await registry.fetchCatalog(extensionID: extensionID, catalogID: catalogID, request: request)
        }
    }

    func extensionActionOptions(
        extensionID: String, actionID: String, title: CargoExtensionTitleRef
    ) async throws -> CargoExtensionOptionsResponse {
        let registry = coordinator.extensionRegistry
        return try await translatingExtensionErrors {
            try await registry.fetchActionOptions(extensionID: extensionID, actionID: actionID, title: title)
        }
    }

    func runExtensionAction(
        extensionID: String, actionID: String, request: CargoExtensionRunRequest
    ) async throws -> CargoExtensionRunResponse {
        let registry = coordinator.extensionRegistry
        return try await translatingExtensionErrors {
            try await registry.runAction(extensionID: extensionID, actionID: actionID, request: request)
        }
    }

    func performExtensionJobAction(
        extensionID: String, jobID: String, action: CargoExtensionJobAction
    ) async throws -> CargoExtensionJobActionResponse {
        let registry = coordinator.extensionRegistry
        return try await translatingExtensionErrors {
            try await registry.performJobAction(extensionID: extensionID, jobID: jobID, action: action)
        }
    }

    /// Turns registry and client errors into API errors. Unless `detailed` (the local CLI route),
    /// the message is `publicDescription`, which names no host or URL.
    private func translatingExtensionErrors<T>(
        detailed: Bool = false, _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let error as CargoRemoteAPIError {
            throw error
        } catch let error as CargoExtensionRegistryError {
            switch error {
            case .extensionNotFound(let id): throw CargoRemoteAPIError.commandTargetNotFound("the extension \(id)")
            case .catalogNotFound(let id): throw CargoRemoteAPIError.commandTargetNotFound("the catalog \(id)")
            case .actionNotFound(let id): throw CargoRemoteAPIError.commandTargetNotFound("the title action \(id)")
            case .capabilityUnsupported, .invalidRequest:
                throw CargoRemoteAPIError.badRequest(error.errorDescription ?? "The extension cannot do that.")
            case .extensionDisabled, .persistenceFailed:
                throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "The extension failed.")
            }
        } catch let error as CargoExtensionClientError {
            let message = detailed ? (error.errorDescription ?? error.publicDescription) : error.publicDescription
            switch error {
            case .invalidBaseURL, .nonLoopbackNotAllowed, .invalidIdentifier:
                throw CargoRemoteAPIError.badRequest(message)
            case .invalidManifest, .redirectBlocked, .responseTooLarge, .httpError, .malformedResponse, .transport:
                throw CargoRemoteAPIError.commandFailed(message)
            }
        }
    }
}
