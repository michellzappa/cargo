import CargoRemoteKit
import Foundation

// Thumbnails and lengths of local videos (files on a video shelf with no YouTube ID). `CargoLocalVideoArt`
// does the work. This file feeds it the library after a scan.

extension CargoCoordinator {
    /// Starts a background pass after a library scan. It does nothing on a client or while the volume is offline.
    func scheduleLocalVideoArtPass() {
        guard !isRemoteClientMode, watchlistLibraryAvailable == true, let root = libraryRootURL() else { return }
        let files = state.libraryItems
            .filter { $0.kind == .video && $0.videoID == nil }
            .map { CargoLocalVideoArt.File(path: $0.relativePath, url: root.appendingPathComponent($0.relativePath)) }
        Task(priority: .utility) { [weak self] in
            let changed = await Task.detached(priority: .utility) { () -> Bool in
                let accessing = root.startAccessingSecurityScopedResource()
                defer { if accessing { root.stopAccessingSecurityScopedResource() } }
                return await CargoLocalVideoArt.shared.refresh(files)
            }.value
            if changed { self?.scheduleChangeNotification() }
        }
    }
}
