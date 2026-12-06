import CargoRemoteKit
import Foundation

// The media file names of one Library title (#275), for the title pages on Mac, iPhone and Apple TV and for
// `cargoctl library files`. Only the last path component leaves the resident, never a folder or a path.

extension CargoCoordinator {
    /// The files of one Library item: one file for a movie or a video, one per episode file for a series.
    /// Nil when the Library has no item with this ID.
    func libraryFiles(itemID: String) -> CargoLibraryFiles? {
        guard let item = state.libraryItems.first(where: { $0.id == itemID }) else { return nil }
        switch item.kind {
        case .movie, .video:
            let files = CargoLibraryFiles.fileName(ofPath: item.relativePath).map {
                [CargoLibraryFile(fileName: $0, sizeBytes: item.sizeBytes)]
            } ?? []
            return CargoLibraryFiles(libraryItemID: item.id, files: files)
        case .show:
            let files = episodeFiles(for: item).compactMap { file -> CargoLibraryFile? in
                guard let name = CargoLibraryFiles.fileName(ofPath: file.url.lastPathComponent) else { return nil }
                return CargoLibraryFile(season: file.season, episode: file.episode, fileName: name)
            }
            return CargoLibraryFiles(libraryItemID: item.id, files: files)
        }
    }
}

/// Resident-only reads that the HTTP API adds beyond `CargoRemoteControlling`.
@MainActor
protocol CargoRemoteLibraryFilesProviding: AnyObject {
    func libraryFiles(itemID: String) -> CargoLibraryFiles?
}

extension CargoRemoteController: CargoRemoteLibraryFilesProviding {
    func libraryFiles(itemID: String) -> CargoLibraryFiles? {
        coordinator.libraryFiles(itemID: itemID)
    }
}
