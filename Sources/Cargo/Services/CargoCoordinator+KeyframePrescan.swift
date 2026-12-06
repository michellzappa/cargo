import Foundation

// Feeds the key-frame pre-scan (`CargoKeyframePrescan`) after a library scan.
// A newly organized title comes first, so its first play is seekable.

extension CargoCoordinator {
    /// Sends every video file of the library to the pre-scan, newest title
    /// first. The pre-scan skips the files it has settled in this run, so a
    /// scan every cycle costs one directory walk. It does nothing on a client
    /// or while the volume is offline.
    func scheduleKeyframePrescan() {
        guard !isRemoteClientMode, watchlistLibraryAvailable == true, let root = libraryRootURL() else { return }
        let items = state.libraryItems.sorted { $0.addedAt > $1.addedAt }
        Task.detached(priority: .background) {
            let accessing = root.startAccessingSecurityScopedResource()
            let files = CargoCoordinator.keyframePrescanFiles(items: items, root: root)
            if accessing { root.stopAccessingSecurityScopedResource() }
            await CargoKeyframePrescan.shared.enqueue(files, root: root)
        }
    }

    /// The video files of the items, in item order. A show item is a folder:
    /// its files come in path order.
    nonisolated static func keyframePrescanFiles(items: [LibraryItem], root: URL) -> [CargoKeyframePrescan.File] {
        let fileManager = FileManager.default
        var files: [CargoKeyframePrescan.File] = []
        for item in items {
            let url = root.appendingPathComponent(item.relativePath)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if !isDirectory.boolValue {
                if LibraryIndex.videoExtensions.contains(url.pathExtension.lowercased()) {
                    files.append(CargoKeyframePrescan.File(path: item.relativePath, url: url))
                }
                continue
            }
            guard let enumerator = fileManager.enumerator(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            var found: [CargoKeyframePrescan.File] = []
            while let file = enumerator.nextObject() as? URL {
                guard LibraryIndex.videoExtensions.contains(file.pathExtension.lowercased()) else { continue }
                found.append(CargoKeyframePrescan.File(path: item.relativePath + "/" + file.lastPathComponent, url: file))
            }
            files.append(contentsOf: found.sorted { $0.url.path < $1.url.path })
        }
        return files
    }
}
