import CargoRemoteKit
import Foundation

/// A Fix Match pick (#496): the TMDB title the person chose for one library item.
struct CargoMetadataOverride: Codable, Equatable, Sendable {
    let mediaType: TMDBMetadata.MediaType
    let tmdbID: Int
    let setAt: Date
}

enum CargoFixMatchError: LocalizedError, Equatable {
    case itemMissing
    case refused(String)
    case noKey

    var errorDescription: String? {
        switch self {
        case .itemMissing: "No library title has that ID."
        case .refused(let reason): reason
        case .noKey: TMDBClient.ClientError.missingKey.errorDescription
        }
    }
}

extension CargoCoordinator {
    /// Fix Match. In remote mode the paired resident runs it.
    func setLibraryMatch(itemID: String, tmdbID: Int, mediaType: CargoIMDbLiteMediaType) async throws {
        if try await executeRemoteIfNeeded(.setLibraryMatch(libraryItemID: itemID, tmdbID: tmdbID, mediaType: mediaType)) {
            return
        }
        try await setLocalLibraryMatch(itemID: itemID, tmdbID: tmdbID, mediaType: mediaType)
    }

    /// Reset Match. In remote mode the paired resident runs it.
    func clearLibraryMatch(itemID: String) async throws {
        if try await executeRemoteIfNeeded(.clearLibraryMatch(libraryItemID: itemID)) { return }
        try await clearLocalLibraryMatch(itemID: itemID)
    }

    /// Stores the pick and reads the title from TMDB at once, so the poster, the title page and the watched
    /// state follow the new match. A pick that does not fit the item kind is refused. Viewing history keeps
    /// the IDs it has.
    func setLocalLibraryMatch(itemID: String, tmdbID: Int, mediaType: CargoIMDbLiteMediaType) async throws {
        guard let item = state.libraryItems.first(where: { $0.id == itemID }) else { throw CargoFixMatchError.itemMissing }
        let kind: CargoRemoteLibraryKind = item.kind.twin()
        if let reason = CargoFixMatch.refusal(pick: mediaType, kind: kind) {
            throw CargoFixMatchError.refused(reason)
        }
        guard tmdbID > 0, let type = TMDBMetadata.MediaType(rawValue: mediaType.rawValue) else {
            throw CargoFixMatchError.refused("TMDB has no match.")
        }
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { throw CargoFixMatchError.noKey }
        // Read first: a wrong ID changes nothing.
        let metadata = try await TMDBClient(apiKey: key).metadata(tmdbID: tmdbID, type: type)
        state.metadataOverrides[itemID] = CargoMetadataOverride(mediaType: type, tmdbID: tmdbID, setAt: Date())
        state.metadata[itemID] = metadata
        state.metadataMisses[itemID] = nil
        recordHistory(kind: .info, title: "Matched \(item.title)", detail: "\(metadata.title) · \(metadata.pageURL.absoluteString)")
        try persist()
    }

    /// Forgets the pick and looks the title up again by its file title.
    func clearLocalLibraryMatch(itemID: String) async throws {
        guard let item = state.libraryItems.first(where: { $0.id == itemID }) else { throw CargoFixMatchError.itemMissing }
        guard state.metadataOverrides.removeValue(forKey: itemID) != nil else { return }
        state.metadata[itemID] = nil
        state.metadataMisses[itemID] = nil
        recordHistory(kind: .info, title: "Reset match of \(item.title)", detail: "Cargo looks it up by the file title again.")
        try persist()
        await enrichMetadata()
    }
}
