import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// Reads a list page and returns a review. A paired Mac asks its resident.
    func listImportExtract(url: String) async throws -> CargoListImportReview {
        if isRemoteClientMode { return try await remoteClientSession.listImportExtract(url: url) }
        return try await CargoRemoteController(coordinator: self).listImportExtract(url: url, clientID: nil)
    }

    func listImportConfirm(_ request: CargoListImportConfirmRequest) async throws -> CargoListImportResult {
        if isRemoteClientMode { return try await remoteClientSession.listImportConfirm(request) }
        return try CargoRemoteController(coordinator: self).listImportConfirm(request, clientID: nil)
    }

    /// Where a saved title came from, when it came from an imported list.
    func listProvenance(forKey key: String) -> CargoListProvenance? {
        dashboardIMDbLiteBookmarks.provenance(forKey: key)
    }
}
