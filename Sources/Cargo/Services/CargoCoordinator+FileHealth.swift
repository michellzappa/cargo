import CargoRemoteKit
import Foundation

// File health checks (#104). The resident probes each library video file once, and again when its size or
// modification time changes. The rules live in CargoRemoteKit (`CargoFileHealth`). This file lists the files,
// runs the probes in the background and feeds the rules the cache.

extension CargoCoordinator {
    /// Probes that run at the same time. The pass is a background job and the SSD is shared with playback.
    private static let fileHealthParallelism = 2
    /// The pass saves its work after this many probes, so a quit does not lose it.
    private static let fileHealthSaveEvery = 20
    /// TMDB lookups per pass. The next pass does the rest.
    private static let fileHealthReferenceBudget = 40

    private nonisolated static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    private struct HealthFile: Sendable {
        let path: String
        let size: Int64
        let modifiedAt: Date
        let sidecarLanguages: [String]
    }

    // MARK: - Report

    /// What the person wants from the files. The subtitle language comes from the EasySubs settings.
    var healthExpectations: CargoHealthExpectations {
        let settings = state.settings
        let language = settings.subtitleLanguage.trimmingCharacters(in: .whitespaces)
        return CargoHealthExpectations(subtitleLanguages: settings.automaticSubtitlesEnabled && !language.isEmpty ? [language] : [])
    }

    /// The report of the resident's own cache.
    func fileHealthReport(now: Date = Date()) -> CargoFileHealthReport {
        var owners: [String: LibraryItem] = [:]
        var expected = 0
        // Downloaded videos have no subtitles, TMDB runtime or episode: the checks skip them.
        for item in state.libraryItems where item.kind != .video {
            expected += item.kind == .movie ? 1 : item.episodeCount
            owners[item.relativePath] = item
        }
        var files: [CargoHealthFileInput] = []
        for (path, entry) in state.fileHealth {
            guard let item = Self.owner(of: path, in: owners) else { continue }
            let position = item.kind == .show ? LibraryIndex.seasonEpisode(from: (path as NSString).lastPathComponent) : nil
            files.append(CargoHealthFileInput(
                libraryItemID: item.id, title: item.displayTitle, path: path,
                season: position?.0, episode: position?.1, entry: entry
            ))
        }
        return CargoFileHealth.report(
            files: files, references: state.healthReferences, expectations: healthExpectations,
            waiting: max(0, expected - files.count), now: now
        )
    }

    /// The report the Mac shows. A Mac that connects to a resident shows the resident's report.
    var dashboardFileHealth: CargoFileHealthReport? {
        if isRemoteClientMode { return remoteClientSession.snapshot?.fileHealth }
        return fileHealthReport()
    }

    private static func owner(of path: String, in owners: [String: LibraryItem]) -> LibraryItem? {
        if let movie = owners[path] { return movie }
        var folder = (path as NSString).deletingLastPathComponent
        while !folder.isEmpty {
            if let show = owners[folder] { return show }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    // MARK: - Pass

    /// Starts a background pass after a library scan. It does nothing while a pass runs, on a client, or while
    /// the library volume is offline.
    func scheduleFileHealthPass() {
        guard !isRemoteClientMode, !fileHealthPassRunning, watchlistLibraryAvailable == true else { return }
        fileHealthPassRunning = true
        Task(priority: .utility) { [weak self] in
            await self?.runFileHealthPass()
            self?.fileHealthPassRunning = false
        }
    }

    private func runFileHealthPass() async {
        guard let root = libraryRootURL() else { return }
        let items = state.libraryItems.filter { $0.kind != .video }
        let listing = await Task.detached(priority: .utility) { () -> [String: [HealthFile]]? in
            let accessing = root.startAccessingSecurityScopedResource()
            defer { if accessing { root.stopAccessingSecurityScopedResource() } }
            guard (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
            var result: [String: [HealthFile]] = [:]
            for item in items { result[item.id] = Self.listFiles(of: item, root: root) }
            return result
        }.value
        guard let listing else { return }

        // Keep the entries of files that are still there. Refresh the sidecar languages of those that did not change.
        let all = listing.values.joined()
        let live = Set(all.map(\.path))
        var changed = false
        for path in state.fileHealth.keys where !live.contains(path) {
            state.fileHealth[path] = nil
            changed = true
        }
        var pending: [(HealthFile, URL)] = []
        // Only ffprobe reads the format. Without it, an old entry stays as it is, so the pass does not probe it again.
        let readsFormat = TheaterMediaEngine.ffprobePath() != nil
        for file in all {
            if var entry = state.fileHealth[file.path], entry.matches(sizeBytes: file.size, modifiedAt: file.modifiedAt),
               !(readsFormat && Self.needsFormatProbe(entry.probe)) {
                if entry.sidecarLanguages != file.sidecarLanguages {
                    entry.sidecarLanguages = file.sidecarLanguages
                    state.fileHealth[file.path] = entry
                    changed = true
                }
            } else {
                pending.append((file, root.appendingPathComponent(file.path)))
            }
        }
        if changed { persistQuietly(); scheduleChangeNotification() }

        await refreshHealthReferences(items: items)
        guard !pending.isEmpty else { return }

        var sinceSave = 0
        var index = 0
        while index < pending.count {
            guard watchlistLibraryAvailable == true else { break }
            let batch = Array(pending[index..<min(index + Self.fileHealthParallelism, pending.count)])
            index += batch.count
            let accessing = root.startAccessingSecurityScopedResource()
            let results = await withTaskGroup(of: (HealthFile, CargoFileProbe?).self) { group in
                for (file, url) in batch { group.addTask { (file, await CargoFileProber.probe(url)) } }
                var collected: [(HealthFile, CargoFileProbe?)] = []
                for await result in group { collected.append(result) }
                return collected
            }
            if accessing { root.stopAccessingSecurityScopedResource() }
            for (file, probe) in results {
                guard let probe else { continue }
                state.fileHealth[file.path] = CargoFileHealthEntry(
                    sizeBytes: file.size, modifiedAt: file.modifiedAt, probedAt: Date(), probe: probe,
                    sidecarLanguages: file.sidecarLanguages
                )
                sinceSave += 1
            }
            if sinceSave >= Self.fileHealthSaveEvery {
                sinceSave = 0
                persistQuietly()
                scheduleChangeNotification()
            }
        }
        if sinceSave > 0 { persistQuietly() }
        scheduleChangeNotification()
    }

    /// The video files of one library item with their size, modification time and sidecar subtitle languages.
    private nonisolated static func listFiles(of item: LibraryItem, root: URL) -> [HealthFile] {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let base = root.appendingPathComponent(item.relativePath)
        var urls: [URL] = []
        if item.kind == .movie {
            urls = [base]
        } else if let enumerator = manager.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            urls = enumerator.allObjects.compactMap { $0 as? URL }.filter { LibraryOrganizer.isMediaFile(named: $0.lastPathComponent) }
        }
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let size = values.fileSize,
                  let modified = values.contentModificationDate else { return nil }
            let path = fileHealthKey(of: url, root: root) ?? item.relativePath
            return HealthFile(path: path, size: Int64(size), modifiedAt: modified, sidecarLanguages: sidecarLanguages(of: url))
        }
    }

    /// The key of one file in `state.fileHealth`: its path relative to the library root, after symlinks. Nil when
    /// the file is not inside the root. The health pass and the Library files (#531) use this one rule.
    nonisolated static func fileHealthKey(of url: URL, root: URL) -> String? {
        let rootPath = root.resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath().path
        return resolved.hasPrefix(rootPath + "/") ? String(resolved.dropFirst(rootPath.count + 1)) : nil
    }

    /// A readable video probe from before #531 has no format. The pass probes it once more to fill it.
    nonisolated static func needsFormatProbe(_ probe: CargoFileProbe) -> Bool {
        probe.readable && probe.videoStreams > 0 && probe.format == nil
    }

    /// `Name.en.srt` gives "en". `Name.srt` gives "und", because the file does not say.
    private nonisolated static func sidecarLanguages(of video: URL) -> [String] {
        let stem = video.deletingPathExtension().lastPathComponent
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: video.deletingLastPathComponent().path)) ?? []
        var languages: [String] = []
        for name in siblings where name.hasPrefix(stem + ".") {
            let url = URL(fileURLWithPath: name)
            guard subtitleExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let middle = String(url.deletingPathExtension().lastPathComponent.dropFirst(stem.count)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            languages.append(middle.isEmpty ? "und" : (middle.split(separator: ".").last.map(String.init) ?? "und"))
        }
        return languages
    }

    // MARK: - TMDB

    private func refreshHealthReferences(items: [LibraryItem]) async {
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { return }
        let client = TMDBClient(apiKey: key)
        var budget = Self.fileHealthReferenceBudget
        let now = Date()
        var changed = false
        for item in items where budget > 0 {
            guard let meta = state.metadata[item.id] else { continue }
            let seasons = Set(item.episodes.keys)
            if let existing = state.healthReferences[item.id], !existing.needsRefresh(seasons: seasons, now: now) { continue }
            budget -= 1
            guard let reference = try? await client.healthReference(
                tmdbID: meta.tmdbID, type: meta.mediaType, seasons: Array(seasons), now: now
            ) else { continue }
            state.healthReferences[item.id] = reference
            changed = true
        }
        let ids = Set(items.map(\.id))
        for id in state.healthReferences.keys where !ids.contains(id) {
            state.healthReferences[id] = nil
            changed = true
        }
        if changed { persistQuietly(); scheduleChangeNotification() }
    }

    // MARK: - Action

    /// The Mac's Fetch Subtitles action. A Mac that connects to a resident asks the resident.
    func requestLibrarySubtitles(for item: LibraryItem) async throws {
        if try await executeRemoteIfNeeded(.fetchLibrarySubtitles(id: item.id)) { return }
        try await fetchLibrarySubtitles(id: item.id)
    }

    /// Fetches the missing subtitles of one library title, then checks its files again.
    @discardableResult
    func fetchLibrarySubtitles(id: String) async throws -> (saved: Int, failed: Int) {
        guard let item = state.libraryItems.first(where: { $0.id == id }) else {
            throw CargoRemoteAPIError.badRequest("No library title has the ID \(id).")
        }
        let result = await fetchSubtitles(for: item)
        scheduleFileHealthPass()
        return result
    }
}
