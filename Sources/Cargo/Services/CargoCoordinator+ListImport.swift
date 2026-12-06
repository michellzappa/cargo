import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// Reads a list page and returns a review. A paired Mac asks its resident.
    func listImportExtract(_ request: CargoListImportExtractRequest) async throws -> CargoListImportReview {
        if isRemoteClientMode { return try await remoteClientSession.listImportExtract(request) }
        return try await CargoRemoteController(coordinator: self).listImportExtract(request, clientID: nil)
    }

    /// The milestone of a read in progress, for the Import from Link sheet.
    func listImportProgress(id: String) async throws -> CargoListImportProgress? {
        if isRemoteClientMode { return try await remoteClientSession.listImportProgress(id: id) }
        return CargoRemoteController(coordinator: self).listImportProgress(id: id, clientID: nil)
    }

    func listImportCancel(id: String) async throws {
        if isRemoteClientMode { return try await remoteClientSession.listImportCancel(id: id) }
        CargoRemoteController(coordinator: self).listImportCancel(id: id, clientID: nil)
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
