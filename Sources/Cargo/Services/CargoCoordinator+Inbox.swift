import CargoRemoteKit
import EasySubsKit
import Foundation

// Subtitles and Inbox organization.
// Stored state lives in CargoCoordinator.swift; this file holds the behaviour
// for one concern so the core file stays readable.
extension CargoCoordinator {
    // MARK: - Subtitles

    var openSubtitlesCredentials: OpenSubtitlesCredentials {
        OpenSubtitlesCredentials(
            apiKey: state.settings.openSubtitlesAPIKey,
            username: state.settings.openSubtitlesUsername,
            password: keychain.readOpenSubtitlesPassword() ?? ""
        )
    }

    func saveOpenSubtitlesPassword(_ password: String) throws {
        try keychain.saveOpenSubtitlesPassword(password)
        forgetServiceCheck(CargoServiceSetup.openSubtitles.id)
        scheduleChangeNotification()
    }

    /// Put.io's subtitle for the file in the wanted language, kept aside until the
    /// file has its final name. Best effort; the remote copy is about to go.
    func parkPutIOSubtitle(remoteFileID: Int) async {
        guard let list = try? await putIOClient.fetchSubtitles(fileID: remoteFileID), !list.isEmpty else { return }
        let wanted = state.settings.subtitleLanguage.lowercased()
        let pick = list.first { $0.language.lowercased().hasPrefix(wanted) || $0.key.lowercased().contains(wanted) } ?? list.first!
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("cargo-\(remoteFileID).srt")
        do {
            try await putIOClient.downloadSubtitle(fileID: remoteFileID, key: pick.key, to: temporary)
            try subtitles.park(putIOSubtitle: Data(contentsOf: temporary), remoteFileID: remoteFileID)
            try? FileManager.default.removeItem(at: temporary)
        } catch {
            recordHistory(kind: .warning, title: "Put.io subtitle not saved", detail: error.localizedDescription)
        }
    }

    /// The automatic subtitle step for a file that Cargo just organized. It does nothing when
    /// "Fetch subtitles after organizing" is off, and it never delays the organize step.
    func attachSubtitleAfterOrganize(to video: URL, remoteFileID: Int?) {
        guard state.settings.automaticSubtitlesEnabled else { return }
        Task { await self.attachSubtitle(to: video, remoteFileID: remoteFileID) }
    }

    /// Parked Put.io subtitle if there is one, else OpenSubtitles. Records the outcome.
    @discardableResult
    func attachSubtitle(to video: URL, remoteFileID: Int?, force: Bool = false) async -> SubtitleService.Outcome {
        if !force, SubtitleService.hasSubtitle(video) { return .alreadyPresent }
        if let remoteFileID, let saved = subtitles.claimParked(remoteFileID: remoteFileID, for: video) {
            recordHistory(kind: .success, title: "Subtitle from Put.io", detail: saved.lastPathComponent)
            return .saved(saved, source: "Put.io")
        }
        if force { try? FileManager.default.removeItem(at: SubtitleService.sidecarURL(for: video)) }
        let outcome: SubtitleService.Outcome
        if let openSubtitlesFetch {
            outcome = await openSubtitlesFetch(video)
        } else {
            outcome = await subtitles.fetchFromOpenSubtitles(
                for: video,
                language: state.settings.subtitleLanguage,
                credentials: openSubtitlesCredentials
            )
        }
        switch outcome {
        case .saved(let url, let source):
            recordHistory(kind: .success, title: "Subtitle saved", detail: "\(url.lastPathComponent) · \(source)")
        case .notFound(let reason):
            recordHistory(kind: .warning, title: "No subtitle", detail: "\(video.lastPathComponent): \(reason)")
        case .noCredentials:
            recordHistory(kind: .warning, title: "No subtitle", detail: "\(video.lastPathComponent): OpenSubtitles is not set up")
        case .alreadyPresent:
            break
        }
        return outcome
    }

    /// Every video under a library item that has no subtitle yet.
    func fetchSubtitles(for item: LibraryItem) async -> (saved: Int, failed: Int) {
        guard let root = libraryRootURL() else { return (0, 0) }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        var saved = 0, failed = 0
        for video in Self.videoFiles(of: item, root: root) where !SubtitleService.hasSubtitle(video) {
            if case .saved = await attachSubtitle(to: video, remoteFileID: nil) { saved += 1 } else { failed += 1 }
        }
        return (saved, failed)
    }

    /// The video files of one library item: the file of a movie, else every video in its folder.
    nonisolated static func videoFiles(of item: LibraryItem, root: URL) -> [URL] {
        let url = root.appendingPathComponent(item.relativePath)
        if item.kind == .movie { return [url] }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        return enumerator.allObjects.compactMap { $0 as? URL }.filter { LibraryOrganizer.isMediaFile(named: $0.lastPathComponent) }
    }

    @discardableResult
    func organizeInboxFile(at sourceURL: URL, shelf: CargoShelf? = nil) throws -> URL {
        defer { refreshInboxListing() }
        guard let rootURL = libraryRootURL() else {
            throw SettingsError.inboxFileMissing
        }

        let inboxURL = rootURL.appendingPathComponent(
            state.settings.stagingDirectoryName,
            isDirectory: true
        ).standardizedFileURL
        let normalizedSourceURL = sourceURL.standardizedFileURL
        // The same check as `skipInboxFile`: the file sits below the Inbox folder after symlinks resolve.
        let resolvedSourceURL = TheaterPathPolicy.resolved(sourceURL)
        guard TheaterPathPolicy.isInside(resolvedSourceURL, root: inboxURL),
              resolvedSourceURL != TheaterPathPolicy.resolved(inboxURL),
              FileManager.default.fileExists(atPath: normalizedSourceURL.path) else {
            throw SettingsError.inboxFileMissing
        }

        let preview = LibraryOrganizer.preview(
            for: normalizedSourceURL.lastPathComponent,
            settings: state.settings,
            shelf: shelf,
            existingShows: state.libraryItems
        )
        guard let relativePath = preview.relativePath else {
            throw SettingsError.ambiguousMedia
        }

        let isAccessingScopedResource = rootURL.startAccessingSecurityScopedResource()
        defer {
            if isAccessingScopedResource {
                rootURL.stopAccessingSecurityScopedResource()
            }
        }

        let destinationURL = rootURL.appendingPathComponent(relativePath)
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw SettingsError.destinationAlreadyExists
        }
        do {
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.moveItem(at: normalizedSourceURL, to: destinationURL)
        } catch {
            throw SettingsError.unableToMoveFile
        }
        moveInboxSubtitles(of: normalizedSourceURL, to: destinationURL)
        removeEmptyInboxFolders(afterMoving: normalizedSourceURL, rootURL: rootURL)
        recordHistory(
            kind: .success,
            title: "Organized",
            detail: "\(normalizedSourceURL.lastPathComponent) → \(destinationURL.path)"
        )
        attachSubtitleAfterOrganize(to: destinationURL, remoteFileID: nil)
        return destinationURL
    }

    /// Moves the `.srt` and `.vtt` files that sat beside an Inbox video to its new place, with the
    /// video's new name. `oldVideoURL` is where the video was. Records one History line.
    func moveInboxSubtitles(of oldVideoURL: URL, to newVideoURL: URL) {
        let moved = InboxSidecars.move(sidecarsOf: oldVideoURL, to: newVideoURL)
        guard !moved.isEmpty else { return }
        recordHistory(
            kind: .info,
            title: "Subtitles moved",
            detail: moved.map(\.lastPathComponent).joined(separator: ", ")
        )
    }

    // MARK: - Scan

    /// Looks at the Inbox now and organizes what "Organize and rename Inbox media" allows. A
    /// companion that writes finished files into `_Inbox` calls this after its atomic rename
    /// (`POST /v1/inbox/scan`, `cargoctl inbox scan`). A file that Cargo cannot name stays in the
    /// Inbox for review. A scan that starts while another runs reports and organizes nothing.
    func scanInboxNow() async -> CargoInboxScanResult {
        let automatic = state.settings.automaticOrganizationEnabled
        guard let rootURL = libraryRootURL() else {
            return CargoInboxScanResult(found: 0, automaticOrganization: automatic)
        }
        let stagingDirectoryName = state.settings.stagingDirectoryName
        let files = await Task.detached(priority: .utility) {
            Self.scanInbox(root: rootURL, stagingDirectoryName: stagingDirectoryName)
        }.value
        guard !manualInboxScanRunning else {
            return CargoInboxScanResult(found: files.count, waiting: files.map(\.lastPathComponent), automaticOrganization: automatic)
        }
        manualInboxScanRunning = true
        defer { manualInboxScanRunning = false }

        var result = CargoInboxScanResult(found: files.count, automaticOrganization: automatic)
        for file in files {
            guard automatic else {
                result.waiting.append(file.lastPathComponent)
                continue
            }
            do {
                let filePath = TheaterPathPolicy.resolved(file).path
                if let job = state.localJobs.first(where: {
                    $0.status == .needsReview && $0.destination.map { TheaterPathPolicy.resolved(URL(fileURLWithPath: $0)).path } == filePath
                }) {
                    _ = try await organizeLocalJobRouted(jobID: job.id)
                } else {
                    _ = try await organizeInboxFileRouted(at: file)
                }
                result.organized.append(file.lastPathComponent)
            } catch SettingsError.ambiguousMedia {
                result.waiting.append(file.lastPathComponent)
            } catch {
                result.failed.append(.init(name: file.lastPathComponent, reason: error.localizedDescription))
            }
        }
        if !result.organized.isEmpty { await scanLibrary() }
        refreshInboxListing()
        recordHistory(kind: .info, title: "Inbox scan", detail: result.summary)
        return result
    }

    // MARK: - Snapshot

    /// The most Inbox files one snapshot lists.
    static let remoteInboxItemLimit = 200

    /// The last Inbox listing for clients: paths inside the Inbox only, never an absolute path.
    func remoteInboxItems() -> [CargoRemoteInboxItem] {
        guard !inboxListing.isEmpty, let rootPath = state.settings.libraryRootPath else { return [] }
        let inboxPath = URL(fileURLWithPath: rootPath, isDirectory: true)
            .appendingPathComponent(state.settings.stagingDirectoryName, isDirectory: true)
            .standardizedFileURL.path
        let inboxPrefix = inboxPath.hasSuffix("/") ? inboxPath : inboxPath + "/"
        let resolvedPrefix = TheaterPathPolicy.resolved(URL(fileURLWithPath: inboxPath, isDirectory: true)).path + "/"
        let jobs = state.localJobs
            .filter { $0.status == .needsReview }
            .reduce(into: [String: UUID]()) { result, job in
                if let destination = job.destination { result[destination] = job.id }
            }
        return inboxListing.prefix(Self.remoteInboxItemLimit).map { url in
            let path = url.standardizedFileURL.path
            let relative: String
            if path.hasPrefix(inboxPrefix) {
                relative = String(path.dropFirst(inboxPrefix.count))
            } else if path.hasPrefix(resolvedPrefix) {
                relative = String(path.dropFirst(resolvedPrefix.count))
            } else {
                relative = url.lastPathComponent
            }
            let name = url.lastPathComponent
            return CargoRemoteInboxItem(
                id: relative,
                name: name,
                title: LibraryOrganizer.displayTitle(for: name),
                jobID: jobs[url.path] ?? jobs[path],
                canOrganize: LibraryOrganizer.preview(for: name, settings: state.settings).relativePath != nil,
                replaces: inboxReplacement(forFileNamed: name)?.replacement
            )
        }
    }

    // MARK: - Items without a job

    /// The file of one Inbox item ID from a client (`organizeInboxItem`, `skipInboxItem`). The ID must be
    /// well formed and in the current listing, and the file must sit below the Inbox folder after symlinks
    /// resolve. Throws `inboxFileMissing` otherwise. The path never leaves the resident.
    func inboxFileURL(forItemID id: String) throws -> URL {
        guard CargoInboxItemID.isWellFormed(id),
              remoteInboxItems().contains(where: { $0.id == id }),
              let rootURL = libraryRootURL() else {
            throw SettingsError.inboxFileMissing
        }
        let inboxURL = rootURL.appendingPathComponent(state.settings.stagingDirectoryName, isDirectory: true)
        let fileURL = TheaterPathPolicy.resolved(inboxURL.appendingPathComponent(id))
        guard TheaterPathPolicy.isInside(fileURL, root: inboxURL),
              fileURL != TheaterPathPolicy.resolved(inboxURL),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            throw SettingsError.inboxFileMissing
        }
        return fileURL
    }

    /// Organizes one Inbox item by ID. A tracked file goes through its job, so the job leaves the list.
    @discardableResult
    func organizeInboxItemRouted(id: String) async throws -> URL? {
        if try await executeRemoteIfNeeded(.organizeInboxItem(id: id)) { return nil }
        let fileURL = try inboxFileURL(forItemID: id)
        if let jobID = remoteInboxItems().first(where: { $0.id == id })?.jobID {
            return try await organizeLocalJobRouted(jobID: jobID)
        }
        return try await organizeInboxFileRouted(at: fileURL)
    }

    /// Skips one Inbox item by ID: the file goes to the macOS Trash.
    func skipInboxItemRouted(id: String) async throws {
        if try await executeRemoteIfNeeded(.skipInboxItem(id: id)) { return }
        let fileURL = try inboxFileURL(forItemID: id)
        if let jobID = remoteInboxItems().first(where: { $0.id == id })?.jobID {
            try skipInboxJob(jobID: jobID)
        } else {
            try skipInboxFile(at: fileURL)
        }
    }

    // MARK: - Skip

    /// Skip: moves the file of one waiting Inbox job to the macOS Trash and
    /// removes the job. `cargoctl inbox skip`, iPhone and the Mac window use it.
    /// A remote client sends `skipInboxJob`; the resident resolves the path.
    func skipInboxJobRouted(jobID: UUID) async throws {
        if try await executeRemoteIfNeeded(.skipInboxJob(id: jobID)) { return }
        try skipInboxJob(jobID: jobID)
    }

    func skipInboxJob(jobID: UUID) throws {
        guard let job = state.localJobs.first(where: { $0.id == jobID }),
              job.status == .needsReview,
              let sourcePath = job.destination else {
            throw SettingsError.inboxFileMissing
        }
        if removeInboxJobWithoutFile(job, sourceURL: URL(fileURLWithPath: sourcePath)) { return }
        try skipInboxFile(at: URL(fileURLWithPath: sourcePath))
    }

    /// The file left the Inbox outside Cargo: there is nothing to move, so only the entry goes.
    /// False while the file exists, or while the Inbox folder is away (unmounted volume).
    private func removeInboxJobWithoutFile(_ job: LocalSyncJob, sourceURL: URL) -> Bool {
        guard !FileManager.default.fileExists(atPath: sourceURL.path), let rootURL = libraryRootURL() else {
            return false
        }
        let isAccessingScopedResource = rootURL.startAccessingSecurityScopedResource()
        defer {
            if isAccessingScopedResource {
                rootURL.stopAccessingSecurityScopedResource()
            }
        }
        let inboxURL = rootURL.appendingPathComponent(state.settings.stagingDirectoryName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: inboxURL.path) else { return false }
        state.localJobs.removeAll { $0.id == job.id }
        recordHistory(kind: .info, title: "Skipped", detail: "\(sourceURL.lastPathComponent) was already gone")
        refreshInboxListing()
        return true
    }

    /// Moves one file inside the Inbox folder to the macOS Trash. The file must
    /// sit below the Inbox folder after symlinks resolve. A waiting job for the
    /// file leaves the list, so the Inbox does not show a missing file.
    func skipInboxFile(at sourceURL: URL) throws {
        defer { refreshInboxListing() }
        guard let rootURL = libraryRootURL() else {
            throw SettingsError.inboxFileMissing
        }
        let isAccessingScopedResource = rootURL.startAccessingSecurityScopedResource()
        defer {
            if isAccessingScopedResource {
                rootURL.stopAccessingSecurityScopedResource()
            }
        }
        let inboxURL = rootURL.appendingPathComponent(state.settings.stagingDirectoryName, isDirectory: true)
        let fileURL = TheaterPathPolicy.resolved(sourceURL)
        guard TheaterPathPolicy.isInside(fileURL, root: inboxURL),
              fileURL != TheaterPathPolicy.resolved(inboxURL),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            throw SettingsError.inboxFileMissing
        }
        do {
            try FileManager.default.trashItem(at: fileURL, resultingItemURL: nil)
        } catch {
            throw SettingsError.unableToMoveFile
        }
        removeEmptyInboxFolders(afterMoving: sourceURL.standardizedFileURL, rootURL: rootURL)
        state.localJobs.removeAll { job in
            job.status == .needsReview
                && job.destination.map { TheaterPathPolicy.resolved(URL(fileURLWithPath: $0)) } == fileURL
        }
        recordHistory(kind: .info, title: "Skipped", detail: "\(fileURL.lastPathComponent) moved to the Trash")
    }

    func removeEmptyInboxFolders(afterMoving sourceURL: URL, rootURL: URL) {
        let inboxURL = rootURL.appendingPathComponent(
            state.settings.stagingDirectoryName,
            isDirectory: true
        ).standardizedFileURL
        let inboxPrefix = inboxURL.path.hasSuffix("/") ? inboxURL.path : inboxURL.path + "/"
        var folderURL = sourceURL.deletingLastPathComponent().standardizedFileURL
        let fileManager = FileManager.default

        while folderURL != inboxURL && folderURL.path.hasPrefix(inboxPrefix) {
            guard let children = try? fileManager.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: nil,
                options: []
            ) else {
                break
            }

            let directoryPaths = Set(children.compactMap { child -> String? in
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    return nil
                }
                return child.path
            })
            let mediaFiles = children.filter {
                !directoryPaths.contains($0.path) && LibraryOrganizer.isMediaFile(named: $0.lastPathComponent)
            }

            if state.settings.automaticInboxCleanupEnabled {
                // Once a processed folder has no media or subfolders left, all other
                // files in it are sidecars/cruft and can be removed with the folder.
                guard directoryPaths.isEmpty, mediaFiles.isEmpty else { break }
                children
                    .filter { !directoryPaths.contains($0.path) }
                    .forEach { try? fileManager.removeItem(at: $0) }
            } else {
                let metadata = children.filter { $0.lastPathComponent == ".DS_Store" }
                let meaningfulChildren = children.filter { $0.lastPathComponent != ".DS_Store" }
                guard meaningfulChildren.isEmpty else { break }
                metadata.forEach { try? fileManager.removeItem(at: $0) }
            }

            guard let remaining = try? fileManager.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: nil,
                options: []
            ), remaining.isEmpty else {
                break
            }
            try? fileManager.removeItem(at: folderURL)
            guard !fileManager.fileExists(atPath: folderURL.path) else { break }
            folderURL = folderURL.deletingLastPathComponent()
        }
    }
}
