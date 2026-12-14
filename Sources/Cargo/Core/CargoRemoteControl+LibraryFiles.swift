import CargoRemoteKit
import Foundation

// The media file names of one Library title (#275), for the title pages on Mac, iPhone and Apple TV and for
// `cargoctl library files`. Only the last path component leaves the resident, never a folder or a path. Each
// movie and episode file also carries its format from the file health cache (#531).

extension CargoCoordinator {
    /// The files of one Library item: one file for a movie or a video, one per episode file for a series.
    /// Nil when the Library has no item with this ID.
    func libraryFiles(itemID: String) -> CargoLibraryFiles? {
        guard let item = state.libraryItems.first(where: { $0.id == itemID }) else { return nil }
        let root = libraryRootURL()
        switch item.kind {
        case .movie, .video:
            // A video has no format: the file health pass skips videos.
            let format = item.kind == .movie
                ? root.flatMap { mediaFormat(of: $0.appendingPathComponent(item.relativePath), root: $0) }
                : nil
            let files = CargoLibraryFiles.fileName(ofPath: item.relativePath).map {
                [CargoLibraryFile(fileName: $0, sizeBytes: item.sizeBytes, format: format)]
            } ?? []
            return CargoLibraryFiles(libraryItemID: item.id, files: files)
        case .show:
            let files = episodeFiles(for: item).compactMap { file -> CargoLibraryFile? in
                guard let name = CargoLibraryFiles.fileName(ofPath: file.url.lastPathComponent) else { return nil }
                return CargoLibraryFile(
                    season: file.season, episode: file.episode, fileName: name,
                    format: root.flatMap { mediaFormat(of: file.url, root: $0) }
                )
            }
            return CargoLibraryFiles(libraryItemID: item.id, files: files)
        }
    }

    /// The format of one file from the file health cache (#531). It runs no probe. Only the format leaves the
    /// resident, never the path that keys the cache.
    private func mediaFormat(of url: URL, root: URL) -> CargoMediaFormat? {
        guard let key = Self.fileHealthKey(of: url, root: root) else { return nil }
        return state.fileHealth[key]?.probe.format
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
