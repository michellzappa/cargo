import CargoRemoteKit
import Foundation
import os

// Theater screening links: create (file or series/folder), enrich with TMDB metadata,
// resolve, revoke, extend, and track minimal access metrics.
extension CargoCoordinator: TheaterShareStore {
    // MARK: - Creating shares

    @discardableResult
    func createTheaterShare(
        fileURL: URL,
        title: String? = nil,
        subtitle: String? = nil,
        libraryItemID: String? = nil,
        metadata: TMDBMetadata? = nil,
        options: TheaterCreateOptions? = nil
    ) throws -> TheaterShare {
        let resolvedPath = fileURL.standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory) else {
            throw TheaterError.fileNotFound(resolvedPath)
        }

        let isCollection = isDirectory.boolValue
        let discovered = TheaterMediaEngine.discoverPlayableItems(at: fileURL)
        guard !discovered.isEmpty else {
            throw TheaterError.emptyFolder(resolvedPath)
        }

        let effectiveOptions = options ?? state.settings.defaultTheaterOptions
        let fallbackName = isCollection
            ? fileURL.lastPathComponent
            : fileURL.deletingPathExtension().lastPathComponent
        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? fallbackName

        let resolvedSubtitle: String?
        if let subtitle, !subtitle.isEmpty {
            resolvedSubtitle = subtitle
        } else if isCollection {
            let seasons = Set(discovered.compactMap(\.season))
            if !seasons.isEmpty {
                resolvedSubtitle = "\(seasons.count) season\(seasons.count == 1 ? "" : "s") · \(discovered.count) episode\(discovered.count == 1 ? "" : "s")"
            } else {
                resolvedSubtitle = "\(discovered.count) video\(discovered.count == 1 ? "" : "s")"
            }
        } else {
            resolvedSubtitle = nil
        }

        let now = Date()
        let expiresAt: Date? = effectiveOptions.expiresAfterDays.flatMap { days in
            days > 0 ? now.addingTimeInterval(TimeInterval(days) * 86_400) : nil
        }
        let bookmark = try? fileURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let resolvedMeta = metadata ?? libraryItemID.flatMap { state.metadata[$0] }
        let share = TheaterShare(
            title: resolvedTitle,
            subtitle: resolvedSubtitle,
            filePath: resolvedPath,
            isCollection: isCollection,
            fileBookmark: bookmark,
            libraryItemID: libraryItemID,
            posterURL: resolvedMeta?.largePosterURL?.absoluteString ?? resolvedMeta?.posterURL?.absoluteString,
            year: resolvedMeta?.year,
            overview: resolvedMeta?.overview,
            rating: resolvedMeta?.voteAverage,
            createdAt: now,
            expiresAt: expiresAt,
            maxFullViews: effectiveOptions.maxFullViews.flatMap { $0 > 0 ? $0 : nil },
            allowDownload: effectiveOptions.allowDownload,
            maxUniqueViewers: effectiveOptions.maxUniqueViewers.flatMap { $0 > 0 ? $0 : nil }
        )

        state.theaterShares.insert(share, at: 0)
        try persist()
        // A new link can hold a pending Trash request longer. Refresh the hold and its timer.
        recheckPendingLibraryTrash()
        recordHistory(kind: .info, title: "Created Theater link", detail: share.title)

        // Precedence (ADR 0004): your title and the Library come first, then the file's own tags. A file
        // outside the Library is never guessed on TMDB. "Match on TMDB" is a choice you make.
        if resolvedMeta == nil, libraryItemID != nil, hasTMDBKey {
            let shareID = share.id
            let lookupType: TMDBMetadata.MediaType = (isCollection || discovered.first?.season != nil) ? .tv : .movie
            let (parsedTitle, parsedYear) = LibraryIndex.titleAndYear(from: LibraryOrganizer.displayTitle(for: resolvedTitle))
            Task { @MainActor [weak self] in
                await self?.enrichTheaterShareMetadata(
                    shareID: shareID,
                    title: parsedTitle,
                    year: parsedYear,
                    type: lookupType
                )
            }
        }
        if !isCollection, let video = discovered.first?.fileURL {
            let shareID = share.id
            // The Share prompt hands back the file name when you leave the title alone.
            let titleIsDefault = resolvedTitle == fallbackName && libraryItemID == nil
            Task { @MainActor [weak self] in
                await self?.applyContainerTags(shareID: shareID, video: video, titleIsDefault: titleIsDefault)
            }
        }

        // Make one streamlined MP4 per video file now, one at a time, so the link is ready for viewers.
        let files = discovered.map(\.fileURL)
        Task.detached(priority: .utility) {
            for file in files {
                await TheaterMediaEngine.shared.prepareStreamAndWait(for: file)
            }
        }

        return share
    }

    /// Creates a share for a local file path that came from the CLI. The resolved path
    /// (symlinks and `..` followed) must sit inside the library folder.
    @discardableResult
    func createTheaterShare(
        scopedFileURL: URL,
        title: String? = nil,
        options: TheaterCreateOptions? = nil
    ) throws -> TheaterShare {
        guard let root = libraryRootURL() else {
            throw SettingsError.libraryRootMissing
        }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        let real = try TheaterPathPolicy.authorize(scopedFileURL, allowedRoots: [root])
        return try createTheaterShare(fileURL: real, title: title, options: options)
    }

    /// Step 3 of the Theater precedence: fills what the share still lacks from the container tags of
    /// its video (title only when you gave none, overview and year when empty).
    func applyContainerTags(shareID: UUID, video: URL, titleIsDefault: Bool) async {
        let probe = await TheaterMediaEngine.shared.probe(fileURL: video)
        guard let index = state.theaterShares.firstIndex(where: { $0.id == shareID }) else { return }
        let before = TheaterLocalMetadata.Fields(
            title: state.theaterShares[index].title,
            overview: state.theaterShares[index].overview,
            year: state.theaterShares[index].year
        )
        let after = TheaterLocalMetadata.filled(before, with: probe.containerTags, titleIsDefault: titleIsDefault)
        guard after != before else { return }
        state.theaterShares[index].title = after.title
        state.theaterShares[index].overview = after.overview
        state.theaterShares[index].year = after.year
        persistQuietly()
    }

    /// "Match on TMDB": the explicit choice for a file outside the Library. Searches TMDB for `title`
    /// (the share title when nil) and `year`, then sets the poster, year, overview and rating of the share.
    /// Your own title stays. Throws when TMDB has no key here or finds nothing.
    @discardableResult
    func matchTheaterShareOnTMDB(idOrToken: String, title: String? = nil, year: Int? = nil) async throws -> TheaterShare {
        let trimmed = idOrToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let share = state.theaterShares.first(where: {
            $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.token.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw TheaterError.shareNotFound(trimmed)
        }
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { throw TheaterError.tmdbKeyMissing }
        let wanted = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let (parsedTitle, parsedYear) = LibraryIndex.titleAndYear(from: LibraryOrganizer.displayTitle(for: wanted ?? share.title))
        let type: TMDBMetadata.MediaType = share.isCollection ? .tv : .movie
        let meta: TMDBMetadata
        do {
            meta = try await TMDBClient(apiKey: key).search(title: parsedTitle, year: year ?? parsedYear, type: type)
        } catch {
            throw TheaterError.tmdbNoMatch(wanted ?? share.title)
        }
        guard let index = state.theaterShares.firstIndex(where: { $0.id == share.id }) else {
            throw TheaterError.shareNotFound(trimmed)
        }
        state.theaterShares[index].posterURL = meta.largePosterURL?.absoluteString ?? meta.posterURL?.absoluteString
        state.theaterShares[index].year = meta.year
        state.theaterShares[index].overview = meta.overview
        state.theaterShares[index].rating = meta.voteAverage
        try persist()
        recordHistory(kind: .info, title: "Matched Theater link on TMDB", detail: share.title)
        return state.theaterShares[index]
    }

    /// Looks up TMDB poster, year, rating, and short overview for a Theater share
    /// created from a local file or folder outside the enriched library.
    func enrichTheaterShareMetadata(
        shareID: UUID,
        title: String,
        year: Int?,
        type: TMDBMetadata.MediaType
    ) async {
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { return }
        let client = TMDBClient(apiKey: key)
        guard let meta = try? await client.search(title: title, year: year, type: type) else { return }
        guard let index = state.theaterShares.firstIndex(where: { $0.id == shareID }) else { return }
        if state.theaterShares[index].posterURL == nil {
            state.theaterShares[index].posterURL = meta.largePosterURL?.absoluteString ?? meta.posterURL?.absoluteString
        }
        if state.theaterShares[index].year == nil {
            state.theaterShares[index].year = meta.year
        }
        if state.theaterShares[index].overview == nil {
            state.theaterShares[index].overview = meta.overview
        }
        if state.theaterShares[index].rating == nil {
            state.theaterShares[index].rating = meta.voteAverage
        }
        persistQuietly()
    }

    /// Creates a Theater share for a Library movie, an entire TV show folder, or one episode.
    @discardableResult
    func createTheaterShare(
        forLibraryItem item: LibraryItem,
        season: Int? = nil,
        episode: Int? = nil,
        title: String? = nil,
        options: TheaterCreateOptions? = nil
    ) throws -> TheaterShare {
        guard let root = libraryRootURL() else {
            throw SettingsError.libraryRootMissing
        }
        let meta = state.metadata[item.id]
        switch item.kind {
        case .movie, .video:
            let url = root.appendingPathComponent(item.relativePath)
            return try createTheaterShare(
                fileURL: url,
                title: title ?? item.displayTitle,
                subtitle: nil,
                libraryItemID: item.id,
                metadata: meta,
                options: options
            )

        case .show:
            // When season and episode are provided, share that single episode file.
            if let season, let episode {
                let label = CargoEpisodeCode.text(season: season, episode: episode)
                guard let episodeURL = episodeFileURL(for: item, season: season, episode: episode) else {
                    throw TheaterError.episodeNotFound("\(item.displayTitle) \(label)")
                }
                return try createTheaterShare(
                    fileURL: episodeURL,
                    title: title ?? "\(item.title) · \(label)",
                    subtitle: "Season \(season) · Episode \(episode)",
                    libraryItemID: item.id,
                    metadata: meta,
                    options: options
                )
            }
            // Otherwise share the entire TV show folder as a browsable series screening.
            let showURL = root.appendingPathComponent(item.relativePath)
            return try createTheaterShare(
                fileURL: showURL,
                title: title ?? item.displayTitle,
                subtitle: nil,
                libraryItemID: item.id,
                metadata: meta,
                options: options
            )
        }
    }

    /// Lists all video files present on disk for a TV show in the Library, keyed by (season, episode).
    func episodeFiles(for show: LibraryItem) -> [(season: Int, episode: Int, url: URL)] {
        guard show.kind == .show, let root = libraryRootURL() else { return [] }
        let showURL = root.appendingPathComponent(show.relativePath)
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        let items = TheaterMediaEngine.discoverPlayableItems(at: showURL)
        return items.compactMap { item in
            guard let season = item.season, let episode = item.episode else { return nil }
            return (season, episode, item.fileURL)
        }
    }

    func episodeFileURL(for show: LibraryItem, season: Int, episode: Int) -> URL? {
        episodeFiles(for: show).first { $0.season == season && $0.episode == episode }?.url
    }

    // MARK: - Managing shares

    func revokeTheaterShare(id: UUID) throws {
        guard let index = state.theaterShares.firstIndex(where: { $0.id == id }) else {
            throw TheaterError.shareNotFound(id.uuidString.lowercased())
        }
        let token = state.theaterShares[index].token
        let title = state.theaterShares[index].title
        state.theaterShares[index].revokedAt = Date()
        try persist()
        recheckPendingLibraryTrash()
        recordHistory(kind: .info, title: "Revoked Theater link", detail: title)
        Task { await TheaterMediaEngine.shared.cleanupSession(token: token) }
        pruneTheaterStreams()
    }

    func revokeTheaterShare(idOrToken: String) throws {
        let trimmed = idOrToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let share = state.theaterShares.first(where: {
            $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.token.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw TheaterError.shareNotFound(trimmed)
        }
        try revokeTheaterShare(id: share.id)
    }

    func deleteTheaterShare(id: UUID) throws {
        guard let index = state.theaterShares.firstIndex(where: { $0.id == id }) else {
            throw TheaterError.shareNotFound(id.uuidString.lowercased())
        }
        let token = state.theaterShares[index].token
        state.theaterShares.remove(at: index)
        try persist()
        recheckPendingLibraryTrash()
        Task { await TheaterMediaEngine.shared.cleanupSession(token: token) }
        pruneTheaterStreams()
    }

    func deleteTheaterShare(idOrToken: String) throws {
        let trimmed = idOrToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let share = state.theaterShares.first(where: {
            $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.token.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw TheaterError.shareNotFound(trimmed)
        }
        try deleteTheaterShare(id: share.id)
    }

    func extendTheaterShare(id: UUID, extraDays: Int = 7, extraViews: Int = 3) throws {
        guard let index = state.theaterShares.firstIndex(where: { $0.id == id }) else {
            throw TheaterError.shareNotFound(id.uuidString.lowercased())
        }
        let now = Date()
        if extraDays > 0 {
            let base = max(now, state.theaterShares[index].expiresAt ?? now)
            state.theaterShares[index].expiresAt = base.addingTimeInterval(TimeInterval(extraDays) * 86_400)
        }
        if extraViews > 0, let maxViews = state.theaterShares[index].maxFullViews {
            state.theaterShares[index].maxFullViews = maxViews + extraViews
        }
        state.theaterShares[index].revokedAt = nil
        try persist()
        recheckPendingLibraryTrash()
    }

    func setTheaterShareAllowDownload(id: UUID, allowDownload: Bool) throws {
        guard let index = state.theaterShares.firstIndex(where: { $0.id == id }) else {
            throw TheaterError.shareNotFound(id.uuidString.lowercased())
        }
        state.theaterShares[index].allowDownload = allowDownload
        try persist()
    }

    @discardableResult
    func updateTheaterShare(
        idOrToken: String,
        expiresAfterDays: Int? = nil,
        maxFullViews: Int? = nil,
        maxUniqueViewers: Int? = nil,
        allowDownload: Bool? = nil
    ) throws -> TheaterShare {
        let trimmed = idOrToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = state.theaterShares.firstIndex(where: {
            $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.token.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw TheaterError.shareNotFound(trimmed)
        }
        let now = Date()
        if let days = expiresAfterDays {
            state.theaterShares[index].expiresAt = days > 0
                ? now.addingTimeInterval(TimeInterval(days) * 86_400)
                : nil
            state.theaterShares[index].revokedAt = nil
        }
        if let views = maxFullViews {
            state.theaterShares[index].maxFullViews = views > 0 ? views : nil
            state.theaterShares[index].revokedAt = nil
        }
        if let viewers = maxUniqueViewers {
            state.theaterShares[index].maxUniqueViewers = viewers > 0 ? viewers : nil
        }
        if let allowDownload {
            state.theaterShares[index].allowDownload = allowDownload
        }
        try persist()
        recheckPendingLibraryTrash()
        return state.theaterShares[index]
    }

    // MARK: - Cache location

    /// Moves the caches that follow the library root to `<libraryRoot>/.cargo-cache`: the Theater
    /// and playback cache, the key-frame index and the local video art. The seek previews
    /// (`CargoSeekPreviews`) get the same root and never had a folder on the internal disk. Keeps them with the library
    /// root. Deletes the old folders on the internal disk and logs the bytes freed.
    func startTheaterCache() {
        drivesTheaterCache = true
        pushTheaterCacheRoot(libraryRootURL())
        Task.detached(priority: .utility) {
            let old: [(name: String, remove: () -> Int64?)] = [
                ("theater cache", TheaterMediaEngine.removeLegacyCache),
                ("key-frame index", CargoVODHLS.removeLegacyIndex),
                ("local video art", CargoLocalVideoArt.removeLegacyFolder)
            ]
            let logger = Logger(subsystem: "app.cargo.Cargo", category: "theater-media")
            for (name, remove) in old {
                guard let bytes = remove() else { continue }
                let freed = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                logger.info("removed the old \(name, privacy: .public) on the internal disk: \(freed, privacy: .public) (\(bytes, privacy: .public) bytes) freed")
            }
        }
    }

    func pushTheaterCacheRoot(_ root: URL?) {
        CargoLocalVideoArt.shared.setLibraryRoot(root)
        Task {
            await TheaterMediaEngine.shared.setLibraryRoot(root)
            await CargoVODHLS.shared.setLibraryRoot(root)
            await CargoSeekPreviews.shared.setLibraryRoot(root)
        }
    }

    func cleanupEndedTheaterCaches() {
        let now = Date()
        for share in state.theaterShares where share.status(at: now) != .active {
            let token = share.token
            Task { await TheaterMediaEngine.shared.cleanupSession(token: token) }
        }
        pruneTheaterStreams()
    }

    /// Keeps the shared MP4 copies of files that an active share still serves. Removes the rest.
    func pruneTheaterStreams() {
        let now = Date()
        let roots = state.theaterShares
            .filter { $0.status(at: now) == .active }
            .compactMap { resolveFileURL(for: $0) }
        Task.detached(priority: .utility) {
            let keep = Set(roots.flatMap { TheaterMediaEngine.discoverPlayableItems(at: $0) }
                .map { TheaterMediaEngine.streamKey(for: $0.fileURL) })
            await TheaterMediaEngine.shared.pruneStreams(keeping: keep)
        }
    }

    // MARK: - Public URL & Tailscale Funnel

    func theaterURLString(for share: TheaterShare) -> String {
        TheaterFunnelService.shareURLString(
            token: share.token,
            settings: state.settings,
            cachedExposure: theaterExposureStatus
        )
    }

    func refreshTheaterExposureStatus() async {
        theaterExposureStatus = await TheaterFunnelService.exposureStatus(settings: state.settings)
    }

    func enableTheaterFunnel() async throws -> TheaterExposureStatus {
        _ = try await TheaterFunnelService.enableFunnel(port: state.settings.theaterPort)
        let status = await TheaterFunnelService.exposureStatus(settings: state.settings)
        theaterExposureStatus = status
        return status
    }

    func disableTheaterFunnel() async throws -> TheaterExposureStatus {
        try await TheaterFunnelService.disableFunnel()
        let status = await TheaterFunnelService.exposureStatus(settings: state.settings)
        theaterExposureStatus = status
        return status
    }

    // MARK: - TheaterShareStore conformance

    func share(forToken token: String) -> TheaterShare? {
        state.theaterShares.first { $0.token == token }
    }

    func resolveFileURL(for share: TheaterShare) -> URL? {
        if let bookmark = share.fileBookmark {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return resolved
            }
        }
        return URL(fileURLWithPath: share.filePath)
    }

    func recordViewerAccess(token: String, viewerHash: String, now: Date) -> TheaterAccessDecision {
        guard let index = state.theaterShares.firstIndex(where: { $0.token == token }) else {
            return .notFound
        }
        if state.theaterShares[index].uniqueViewerHashes.contains(viewerHash) {
            state.theaterShares[index].lastAccessedAt = now
            return .allowed
        }
        if let maxUnique = state.theaterShares[index].maxUniqueViewers,
           maxUnique > 0,
           state.theaterShares[index].uniqueViewerHashes.count >= maxUnique {
            state.theaterShares[index].blockedViewerAttempts += 1
            persistQuietly()
            return .viewerLimitReached
        }
        state.theaterShares[index].uniqueViewerHashes.append(viewerHash)
        state.theaterShares[index].lastAccessedAt = now
        persistQuietly()
        return .allowed
    }

    func recordFullView(token: String, sessionID: String, itemIndex: Int, now: Date) -> Bool {
        guard let index = state.theaterShares.firstIndex(where: { $0.token == token }) else {
            return false
        }
        let dedupeKey = "\(sessionID):\(itemIndex)"
        if state.theaterShares[index].completedSessionIDs.contains(dedupeKey) {
            return false
        }
        state.theaterShares[index].completedSessionIDs.append(dedupeKey)
        if state.theaterShares[index].completedSessionIDs.count > 400 {
            state.theaterShares[index].completedSessionIDs.removeFirst()
        }

        if state.theaterShares[index].isCollection {
            let itemKey = String(itemIndex)
            state.theaterShares[index].itemFullViews[itemKey, default: 0] += 1
            // For a series/folder, fullViews reflects the maximum complete passes across episodes
            // so watching episodes 1..10 once counts as 1 pass rather than expiring after ep 3.
            state.theaterShares[index].fullViews = state.theaterShares[index].itemFullViews.values.max() ?? 1
        } else {
            state.theaterShares[index].fullViews += 1
        }

        state.theaterShares[index].lastAccessedAt = now
        let title = state.theaterShares[index].title
        let views = state.theaterShares[index].fullViews
        persistQuietly()
        recordHistory(kind: .info, title: "Theater screening watched", detail: "\(title) · view \(views)")
        return true
    }

    func recordDownload(token: String, now: Date) {
        guard let index = state.theaterShares.firstIndex(where: { $0.token == token }) else { return }
        state.theaterShares[index].downloads += 1
        state.theaterShares[index].lastAccessedAt = now
        persistQuietly()
    }
}
