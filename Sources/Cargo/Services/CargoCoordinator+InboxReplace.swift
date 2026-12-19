import CargoRemoteKit
import Foundation

// Replace: an Inbox file that is a better release of a movie the Library already holds takes the place of
// that movie's file. The organizer never overwrites, so without this step the better file stays in the Inbox
// ("A file already exists"). The old file goes to the macOS Trash, where the person can still get it back.
// Nothing runs on its own: the person taps Replace on the Inbox row, after the undo wait.
extension CargoCoordinator {
    /// The Library movie that the Inbox file `name` replaces. Nil unless the Library holds the same movie
    /// (same library key), the resident has measured that file, and the name of the new file beats it
    /// on resolution or dynamic range under the hardware quality profile (`CargoBetterRelease`).
    func inboxReplacement(forFileNamed name: String) -> (item: LibraryItem, replacement: CargoInboxReplacement)? {
        guard LibraryOrganizer.preview(for: name, settings: state.settings).kind == .movie,
              let key = LibraryOrganizer.libraryKey(for: name, settings: state.settings),
              let item = state.libraryItems.first(where: {
                  $0.kind == .movie
                      && LibraryOrganizer.libraryKey(
                          movie: URL(fileURLWithPath: $0.relativePath).deletingPathExtension().lastPathComponent
                      ) == key
              }),
              let better = CargoBetterRelease(files: libraryFiles(itemID: item.id)),
              better.accepts(title: name, size: nil, profile: state.settings.hardwareQualityProfile)
        else { return nil }
        return (item, CargoInboxReplacement(libraryItemID: item.id, line: better.replacesLine))
    }

    /// Replaces the Library movie with one Inbox item by ID (`replaceInboxItem`).
    @discardableResult
    func replaceInboxItemRouted(id: String) async throws -> URL? {
        if try await executeRemoteIfNeeded(.replaceInboxItem(id: id)) { return nil }
        let fileURL = try inboxFileURL(forItemID: id)
        let jobID = remoteInboxItems().first(where: { $0.id == id })?.jobID
        return try await replaceInboxFile(at: fileURL, jobID: jobID)
    }

    /// Puts the old movie file in the macOS Trash, then organizes the Inbox file into the Library. A tracked
    /// file goes through its job. When the organize step fails, the old file comes back.
    @discardableResult
    func replaceInboxFile(at fileURL: URL, jobID: UUID?) async throws -> URL? {
        guard let match = inboxReplacement(forFileNamed: fileURL.lastPathComponent) else {
            throw SettingsError.nothingToReplace
        }
        let item = match.item
        guard !isPendingLibraryTrash(itemID: item.id),
              !screenPlayers.contains(where: { $0.libraryItemID == item.id }) else {
            throw SettingsError.replaceBlocked
        }
        // The old video, its subtitle files and the rest of its companions. The new file brings its own
        // subtitles, or the automatic fetch gets them after the organize step.
        var moved: [(trashed: URL, original: URL)] = []
        func restore() {
            for entry in moved.reversed() { try? FileManager.default.moveItem(at: entry.trashed, to: entry.original) }
        }
        do {
            try withTrashTarget(relativePath: item.relativePath) { _, video in
                guard protectingShares(for: video, now: Date()).isEmpty else { throw SettingsError.replaceBlocked }
                var companions = [SubtitleService.sidecarURL(for: video)]
                let stem = video.deletingPathExtension()
                let folder = video.deletingLastPathComponent()
                let prefix = stem.lastPathComponent + "."
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                where name.hasPrefix(prefix) && (name.hasSuffix(".srt") || name.hasSuffix(".vtt")) {
                    companions.append(folder.appendingPathComponent(name))
                }
                for url in [video] + companions where FileManager.default.fileExists(atPath: url.path) {
                    var result: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                    if let trashed = result as URL? { moved.append((trashed, url)) }
                }
            }
        } catch {
            restore()
            throw error
        }
        do {
            let destination: URL?
            if let jobID {
                destination = try await organizeLocalJobRouted(jobID: jobID)
            } else {
                destination = try await organizeInboxFileRouted(at: fileURL)
            }
            recordHistory(kind: .success, title: "Replaced", detail: "\(item.title): \(match.replacement.line)")
            await scanLibrary()
            return destination
        } catch {
            restore()
            recordHistory(
                kind: .warning, title: "Replace failed",
                detail: "\(item.title) stays as it was. \(error.localizedDescription)"
            )
            throw error
        }
    }
}
