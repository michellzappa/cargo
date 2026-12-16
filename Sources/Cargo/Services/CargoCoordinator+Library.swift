import CargoRemoteKit
import Foundation

// Library scan, TMDB/OMDb metadata, completeness.
// Stored state lives in CargoCoordinator.swift; this file holds the behaviour
// for one concern so the core file stays readable.
extension CargoCoordinator {
    // MARK: - Library

    var hasTMDBKey: Bool { !(keychain.readTMDBKey() ?? "").isEmpty }
    var hasOMDBKey: Bool { !(keychain.readOMDBKey() ?? "").isEmpty }

    func saveTMDBKey(_ key: String) throws {
        try keychain.saveTMDBKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
        discoverMetadata.removeAll()
        forgetServiceCheck(CargoServiceSetup.tmdb.id)
        scheduleChangeNotification()
    }

    func saveOMDBKey(_ key: String) throws {
        try keychain.saveOMDBKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
        forgetServiceCheck(CargoServiceSetup.omdb.id)
        scheduleChangeNotification()
    }

    /// Looks up a Discover title on demand. Library enrichment remains persisted
    /// in CargoState; this cache is intentionally session-only because Discover
    /// titles are supplied by Chill and may change between catalog refreshes.
    func fetchDiscoverMetadata(
        title: String,
        year: Int?,
        type: TMDBMetadata.MediaType,
        imdbID: String?
    ) async throws -> TMDBMetadata {
        guard let key = keychain.readTMDBKey(), !key.isEmpty else {
            throw TMDBClient.ClientError.missingKey
        }
        let cacheKey = [type.rawValue, imdbID ?? "", title, year.map(String.init) ?? ""].joined(separator: "|")
        if let cached = discoverMetadata[cacheKey] { return cached }
        let client = TMDBClient(apiKey: key)
        let metadata: TMDBMetadata
        if let imdbID, imdbID.hasPrefix("tt") {
            metadata = try await client.find(imdbID: imdbID)
        } else {
            metadata = try await client.search(title: title, year: year, type: type)
        }
        discoverMetadata[cacheKey] = metadata
        return metadata
    }

    func fetchDiscoverRatings(imdbID: String, timeout: TimeInterval = 15) async throws -> OMDBRatings {
        guard let key = keychain.readOMDBKey(), !key.isEmpty else {
            throw OMDBClient.ClientError.missingKey
        }
        if let cached = discoverRatingsCache.ratings(for: imdbID) { return cached }
        let ratings = try await OMDBClient(apiKey: key).ratings(imdbID: imdbID, timeout: timeout)
        discoverRatingsCache.store(ratings, for: imdbID)
        return ratings
    }


    /// Rescans the SSD every cycle. Directory listings only, but off the main
    /// actor: a volume that blocks `open()` must not freeze the app.
    /// Sizes come from this scan, so the disk summary updates with it.
    func scanLibrary() async {
        guard let root = libraryRootURL() else {
            watchlistLibraryAvailable = false
            return
        }
        let settings = state.settings
        let scan = await Task.detached(priority: .utility) { () -> (items: [LibraryItem], volume: LibraryVolume?)? in
            let accessing = root.startAccessingSecurityScopedResource()
            defer { if accessing { root.stopAccessingSecurityScopedResource() } }
            guard (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
            return (LibraryIndex.scan(root: root, settings: settings), LibraryVolume.measure(root))
        }.value
        guard state.settings.libraryRootPath == settings.libraryRootPath,
              state.settings.libraryRootBookmark == settings.libraryRootBookmark else { return }
        watchlistLibraryAvailable = scan != nil
        guard let scan else { return }
        var changed = false
        if scan.items != state.libraryItems {
            let previousItems = state.libraryItems
            state.libraryItems = scan.items
            changed = true
            emitLibraryImportedHooks(previous: previousItems, current: scan.items)
        }
        let libraryChanged = changed
        if let volume = scan.volume, updateLibraryDisk(volume) { changed = true }
        if changed { persistQuietly() }
        runLibraryCleanupIfNeeded(libraryChanged: libraryChanged)
        scheduleFileHealthPass()
        scheduleLocalVideoArtPass()
        scheduleKeyframePrescan()
    }

    /// Builds the disk summary, adds today's sample to the history and warns once.
    /// Returns true when the saved state changed.
    private func updateLibraryDisk(_ volume: LibraryVolume, now: Date = Date()) -> Bool {
        let before = (state.diskHistory, state.diskWarningActive)
        state.diskHistory = CargoDiskHistory.record(
            state.diskHistory, usedBytes: max(0, volume.totalBytes - volume.freeBytes), at: now
        )
        let titles = state.libraryItems.map {
            CargoLibraryDiskSummary.Title(shelfID: $0.shelfID, kind: $0.kind.twin(), bytes: $0.sizeBytes)
        }
        let summary = CargoLibraryDiskSummary.make(
            now: now, totalBytes: volume.totalBytes, freeBytes: volume.freeBytes, titles: titles,
            shelves: state.settings.shelves, history: state.diskHistory
        )
        libraryDiskSummary = summary
        let step = CargoDiskWarning.step(reason: CargoDiskWarning.reason(for: summary), wasActive: state.diskWarningActive)
        state.diskWarningActive = step.active
        if let warning = step.post {
            let message = warning.message(for: summary)
            if state.settings.notificationsEnabled { onDiskWarning?(message.title, message.body) }
        }
        return before.0 != state.diskHistory || before.1 != state.diskWarningActive
    }

    /// Library item for a watchlist entry: by TMDB id when both sides have
    /// metadata, else by title and year.
    func libraryItem(for watchlistItem: IMDbWatchlistItem) -> LibraryItem? {
        state.libraryItem(matching: watchlistItem)
    }

    static func normalizedTitle(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Fills in TMDB metadata for library and watchlist entries that lack it
    /// or whose copy is a week old — a handful per cycle, to stay polite.
    func enrichMetadata(limit: Int = 40) async {
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { return }
        let client = TMDBClient(apiKey: key)
        var budget = limit
        var changed = false

        func needsLookup(_ id: String) -> Bool {
            if let existing = state.metadata[id], !existing.isStale { return false }
            if let missed = state.metadataMisses[id], Date().timeIntervalSince(missed) < 7 * 86_400 { return false }
            return true
        }
        func store(_ id: String, _ lookup: () async throws -> TMDBMetadata) async -> Bool {
            budget -= 1
            do {
                state.metadata[id] = try await lookup()
                state.metadataMisses[id] = nil
                return true
            } catch TMDBClient.ClientError.notFound {
                state.metadataMisses[id] = Date()
                return true
            } catch {
                // Network or key trouble: stop for this cycle rather than burn the budget.
                budget = 0
                tmdbStatus = error.localizedDescription
                return false
            }
        }

        // A downloaded video never gets a TMDB match. A Fix Match pick reads its title by ID and never
        // runs the title search (#496).
        for item in state.libraryItems where budget > 0 && item.kind != .video && needsLookup(item.id) {
            let kind: TMDBMetadata.MediaType = item.kind == .movie ? .movie : .tv
            if let pick = state.metadataOverrides[item.id] {
                changed = await store(item.id) { try await client.metadata(tmdbID: pick.tmdbID, type: pick.mediaType) } || changed
            } else {
                changed = await store(item.id) { try await client.search(title: item.title, year: item.year, type: kind) } || changed
            }
        }
        let watchlistItems = state.imdbWatchlistItems + state.clientWatchlists.values.flatMap(\.items)
        for item in watchlistItems where budget > 0 && item.id.hasPrefix("tt") && needsLookup(item.id) {
            changed = await store(item.id) { try await client.find(imdbID: item.id) } || changed
        }
        if changed { persistQuietly() }
    }


    /// Forget misses so the next cycle tries them again (after a rename, say).
    func retryMetadataMisses() {
        state.metadataMisses.removeAll()
        persistQuietly()
        Task { await enrichMetadata() }
    }

    /// Season → episode numbers TMDB says exist but the disk lacks.
    func missingEpisodes(for item: LibraryItem) -> [Int: [Int]] {
        guard item.kind == .show, let counts = state.metadata[item.id]?.episodeCounts else { return [:] }
        var missing: [Int: [Int]] = [:]
        for (season, count) in counts where count > 0 {
            // Only seasons the library has started; unaired future seasons are noise.
            guard let have = item.episodes[season] else { continue }
            let gaps = (1...count).filter { !have.contains($0) }
            if !gaps.isEmpty { missing[season] = gaps }
        }
        return missing
    }

    /// Searches Put.io for the show and queues any video whose name carries a
    /// missing SxxEyy. Returns what was queued and what is still missing.
    func findMissingOnPutIO(for item: LibraryItem) async throws -> (queued: [String], stillMissing: Int) {
        let missing = missingEpisodes(for: item)
        let wanted = Set(missing.flatMap { season, episodes in episodes.map { String(format: "S%02dE%02d", season, $0) } })
        guard !wanted.isEmpty else { return ([], 0) }
        let results = try await putIOClient.searchFiles(query: item.title)
        var queued: [String] = []
        var found = Set<String>()
        for file in results where file.isMediaFile {
            guard let (season, episode) = LibraryIndex.seasonEpisode(from: file.name) else { continue }
            let marker = String(format: "S%02dE%02d", season, episode)
            guard wanted.contains(marker), !found.contains(marker) else { continue }
            found.insert(marker)
            var remote = file
            remote.path = file.name
            enqueueLocalSync(remoteFile: remote)
            queued.append(file.name)
        }
        if !queued.isEmpty {
            recordHistory(kind: .info, title: "Queued from Put.io search", detail: "\(item.displayTitle): \(queued.joined(separator: ", "))")
            Task { await runBackgroundCycle() }
        }
        return (queued, wanted.count - found.count)
    }


}

/// Free and total bytes of the volume that holds the library root.
struct LibraryVolume: Sendable {
    let totalBytes: Int64
    let freeBytes: Int64

    static func measure(_ root: URL) -> LibraryVolume? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let values = try? root.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity,
              total > 0 else { return nil }
        return LibraryVolume(totalBytes: Int64(total), freeBytes: Int64(free))
    }
}
