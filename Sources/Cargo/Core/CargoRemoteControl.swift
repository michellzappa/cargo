import CargoRemoteKit
import Foundation

/// In-memory presence for the resident process. A client must heartbeat before
/// the lease expires; this avoids claiming that a laptop is connected forever
/// after sleep, termination, or a network change.
@MainActor
final class CargoRemotePresenceRegistry {
    static let didChange = Notification.Name("CargoRemotePresenceRegistry.didChange")

    let residentID: UUID
    private struct Entry {
        var peer: CargoRemotePeer
    }

    /// The screens the resident remembers. The coordinator sets it.
    var knownScreens: () -> [CargoRemoteKnownScreen] = { [] }

    private let residentName: String
    private let leaseDuration: TimeInterval
    private var entries: [UUID: Entry] = [:]
    private(set) var revision: UInt64 = 0

    init(
        residentID: UUID = UUID(),
        residentName: String = Host.current().localizedName ?? "Cargo",
        leaseDuration: TimeInterval = 45
    ) {
        self.residentID = residentID
        self.residentName = residentName
        self.leaseDuration = leaseDuration
    }

    func register(_ registration: CargoRemotePresenceRegistration, now: Date = Date()) -> CargoRemotePresence {
        let connectedAt = entries[registration.id]?.peer.connectedAt ?? now
        entries[registration.id] = Entry(peer: CargoRemotePeer(
            id: registration.id,
            name: registration.name,
            platform: registration.platform,
            connectedAt: connectedAt,
            lastSeenAt: now
        ))
        revision &+= 1
        notifyChange()
        return snapshot(now: now)
    }

    func heartbeat(_ heartbeat: CargoRemotePresenceHeartbeat, now: Date = Date()) -> CargoRemotePresence? {
        pruneExpired(now: now)
        guard var entry = entries[heartbeat.id] else { return nil }
        entry.peer = CargoRemotePeer(
            id: entry.peer.id,
            name: entry.peer.name,
            platform: entry.peer.platform,
            connectedAt: entry.peer.connectedAt,
            lastSeenAt: now
        )
        entries[heartbeat.id] = entry
        revision &+= 1
        notifyChange()
        return snapshot(now: now)
    }

    func unregister(_ heartbeat: CargoRemotePresenceHeartbeat, now: Date = Date()) -> CargoRemotePresence? {
        pruneExpired(now: now)
        guard entries.removeValue(forKey: heartbeat.id) != nil else { return nil }
        revision &+= 1
        notifyChange()
        return snapshot(now: now)
    }

    /// The connected client with this ID, or nil when its lease expired.
    func peer(id: UUID, now: Date = Date()) -> CargoRemotePeer? {
        pruneExpired(now: now)
        return entries[id]?.peer
    }

    func snapshot(now: Date = Date()) -> CargoRemotePresence {
        pruneExpired(now: now)
        return CargoRemotePresence(
            residentName: residentName,
            revision: revision,
            generatedAt: now,
            clients: entries.values.map(\.peer).sorted { $0.connectedAt < $1.connectedAt },
            knownScreens: knownScreens()
        )
    }

    private func pruneExpired(now: Date) {
        let expired = entries.filter { now.timeIntervalSince($0.value.peer.lastSeenAt) > leaseDuration }.map(\.key)
        guard !expired.isEmpty else { return }
        for id in expired { entries.removeValue(forKey: id) }
        revision &+= 1
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

enum CargoRemoteLinkSanitizer {
    private static let sensitiveQueryNames = Set(["access_token", "download_token", "token"])
    private static let sensitiveFeedQuerySubstrings = [
        "passkey", "pass", "token", "key", "secret", "auth", "sig", "hash", "credential", "session"
    ]

    static func sanitize(_ link: String) -> String {
        guard let components = URLComponents(string: link) else { return link }
        let containsSensitiveQuery = components.queryItems?.contains { item in
            sensitiveQueryNames.contains(item.name.lowercased())
        } == true
        return containsSensitiveQuery ? "" : link
    }

    /// Strips credentials and token-like query parameters from a feed URL so
    /// passkeys never appear in snapshots, API responses, CLI or MCP output.
    static func sanitizeFeedURL(_ link: String) -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else { return "" }
        components.user = nil
        components.password = nil
        if let items = components.queryItems {
            let safeItems = items.filter { !isSensitiveFeedQueryItem($0) }
            components.queryItems = safeItems.isEmpty ? nil : safeItems
        }
        return components.string ?? ""
    }

    private static func isSensitiveFeedQueryItem(_ item: URLQueryItem) -> Bool {
        let lowerName = item.name.lowercased()
        if sensitiveFeedQuerySubstrings.contains(where: { lowerName.contains($0) }) {
            return true
        }
        if let value = item.value, looksLikeToken(value) {
            return true
        }
        return false
    }

    private static func looksLikeToken(_ value: String) -> Bool {
        guard value.count >= 16 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let hasLetter = value.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        let hasDigit = value.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        return hasLetter && hasDigit
    }
}

extension CargoRemoteSnapshot {
    /// The title states the snapshot serves. `seriesMetadata` adds the TMDB status of series the lists do not hold.
    func makeTitleStates(seriesMetadata: [CargoRemoteTitleMetadata] = []) -> [String: CargoTitleState] {
        CargoTitleStateIndex(
            personalCatalog: personalCatalog, saved: imdbLiteBookmarks,
            importedWatchlist: watchlist,
            library: library,
            subscriptions: subscriptions,
            playbackProgress: playbackProgress,
            syncJobs: syncJobs,
            transfers: transfers,
            seriesMetadata: seriesMetadata,
            externalJobs: externalJobs ?? []
        ).allStates()
    }

    /// Rehydrates the remote-safe projection into the local display models.
    /// Local settings are deliberately supplied by the client; credentials,
    /// bookmarks, and absolute paths never cross the remote boundary.
    func dashboardState(preserving base: CargoState) -> CargoState {
        var state = base
        state.transfers = transfers.map {
            RemoteTransfer(
                id: $0.id,
                name: $0.name,
                posterURL: $0.posterURL,
                status: $0.status.twin(),
                progress: $0.progress,
                sizeBytes: $0.sizeBytes,
                updatedAt: $0.updatedAt,
                problem: $0.problem
            )
        }
        state.remoteFiles = files.map {
            RemoteFile(
                id: $0.id,
                name: $0.name,
                path: $0.remotePath,
                posterURL: $0.posterURL,
                type: $0.type.twin(),
                parentID: $0.parentID,
                sizeBytes: $0.sizeBytes,
                createdAt: $0.createdAt
            )
        }
        state.remoteMediaFiles = mediaFiles.map {
            RemoteFile(
                id: $0.id,
                name: $0.name,
                path: $0.remotePath,
                posterURL: $0.posterURL,
                type: $0.type.twin(),
                parentID: $0.parentID,
                sizeBytes: $0.sizeBytes,
                createdAt: $0.createdAt
            )
        }
        state.remoteFolders = state.remoteFiles.filter(\.isFolder)
        state.remoteArchiveFiles = state.remoteFiles.filter(\.isArchive)
        state.localJobs = syncJobs.map {
            LocalSyncJob(
                id: $0.id,
                remoteFileID: $0.remoteFileID,
                name: $0.displayName ?? $0.name,
                status: $0.status.twin(),
                progress: $0.progress,
                destination: nil,
                errorMessage: $0.hasError ? "Remote job failed" : nil,
                posterURL: $0.posterURL,
                updatedAt: $0.updatedAt
            )
        }
        state.libraryItems = library.map {
            LibraryItem(
                id: $0.id,
                kind: $0.kind.twin(),
                title: $0.title,
                year: $0.year,
                relativePath: $0.relativePath,
                sizeBytes: $0.sizeBytes,
                addedAt: $0.addedAt,
                episodes: $0.episodes,
                shelfID: $0.shelfID,
                videoID: $0.videoID,
                channel: $0.channel,
                durationSeconds: $0.durationSeconds,
                uploadDate: $0.uploadDate,
                channelID: $0.channelID
            )
        }
        state.settings.shelves = shelves
        state.youtubeJobs = downloadJobs ?? []
        state.youtubeFollows = youtubeFollows ?? []
        state.savedDiscoverViews = savedDiscoverViews ?? []
        state.customTVNetworks = customTVNetworks ?? []
        state.followedListSources = followedListSources ?? []
        state.imdbWatchlistItems = watchlist.map {
            IMDbWatchlistItem(id: $0.id, title: $0.title, year: $0.year, titleType: $0.titleType, addedAt: $0.addedAt)
        }
        state.imdbLiteBookmarks = imdbLiteBookmarks
        state.personalCatalog = personalCatalog
        state.history = history.map {
            CargoHistoryEntry(id: $0.id, date: $0.date, kind: $0.kind.twin(), title: $0.title, detail: $0.detail)
        }
        state.subscriptions = subscriptions.map {
            Subscription(
                id: $0.id,
                kind: SubscriptionKind($0.kind),
                quality: $0.quality.map(QualityProfile.init),
                backfill: $0.backfill.twin(),
                paused: $0.paused,
                createdAt: $0.createdAt,
                lastCheckedAt: $0.lastCheckedAt,
                lastError: $0.lastError
            )
        }
        state.episodeLedger = episodeLedger.map {
            EpisodeLedgerEntry(
                imdbID: $0.imdbID,
                season: $0.season,
                episode: $0.episode,
                state: $0.state.twin(),
                subscriptionID: $0.subscriptionID,
                releaseTitle: $0.releaseTitle,
                putIOTransferID: $0.putIOTransferID,
                airedAt: $0.airedAt,
                updatedAt: $0.updatedAt,
                attempts: $0.attempts,
                nextAttemptAt: $0.nextAttemptAt
            )
        }
        state.playbackProgress = Dictionary(
            playbackProgress.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        state.lastUpdated = lastUpdated
        return state
    }
}

extension ChillReleaseInfo {
    init(_ remote: CargoRemoteReleaseInfo) {
        title = remote.title
        year = remote.year
        season = remote.season
        episode = remote.episode
        episodeEnd = remote.episodeEnd
        resolution = remote.resolution
        quality = remote.quality
        source = remote.source
        codec = remote.codec
        hdr = remote.hdr
        audio = remote.audio
        group = remote.group
        container = remote.container
        language = remote.language
        region = remote.region
        size = remote.size
        bitDepth = remote.bitDepth
        edition = remote.edition
        complete = remote.complete
    }
}

extension ChillSearchResult {
    init(_ remote: CargoRemoteSearchResult) {
        id = remote.id
        title = remote.title
        indexer = remote.indexer
        link = remote.link
        imdbID = remote.imdbID
        peers = remote.peers
        seeders = remote.seeders
        size = remote.size
        source = remote.source
        uploadedAt = remote.uploadedAt
        releaseInfo = remote.releaseInfo.map(ChillReleaseInfo.init)
    }
}

enum CargoRemoteControlError: LocalizedError, Equatable, Sendable {
    case targetNotFound(String)

    var errorDescription: String? {
        switch self {
        case .targetNotFound(let target):
            "Cargo could not find \(target). Refresh and try again."
        }
    }
}

@MainActor
protocol CargoRemoteControlling: AnyObject {
    func snapshot(clientID: UUID?) -> CargoRemoteSnapshot
    /// Puts the fields that change without a new snapshot into a kept one.
    func refreshLiveFields(of snapshot: inout CargoRemoteSnapshot)
    /// Every saved position, for the small update of the event feed.
    func playbackUpdate() -> (progress: [CargoRemotePlaybackProgress], lastUpdated: Date?)?
    func search(query: String) async throws -> CargoRemoteSearchState
    func imdbLiteTitle(for key: CargoIMDbLiteTitleKey) async throws -> CargoIMDbLiteTitle
    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason
    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage
    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre]
    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage
    func discover(_ query: CargoDiscoverQuery, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage
    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer]
    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany]
    func imdbLiteTrending(page: Int, showWatched: Bool, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage
    func imdbLitePerson(id: Int, clientID: UUID?) async throws -> CargoIMDbLitePerson
    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage
    func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest, clientID: UUID?) throws -> CargoRemoteSnapshot
    func listImportExtract(_ request: CargoListImportExtractRequest, clientID: UUID?) async throws -> CargoListImportReview
    func listImportProgress(id: String, clientID: UUID?) -> CargoListImportProgress?
    func listImportCancel(id: String, clientID: UUID?)
    func listImportConfirm(_ request: CargoListImportConfirmRequest, clientID: UUID?) throws -> CargoListImportResult
    func followedListSources() -> [CargoFollowedListSource]
    func followListSource(_ request: CargoFollowedListFollowRequest) throws -> CargoFollowedListSource
    func unfollowListSource(_ request: CargoFollowedListUnfollowRequest) throws -> CargoFollowedListUnfollowResponse
    func setListSourcePaused(_ request: CargoFollowedListPauseRequest) throws -> CargoFollowedListSource
    func checkFollowedListSources(_ request: CargoFollowedListCheckRequest) async throws -> [CargoFollowedListSource]
    func hardwareQualityProfile() -> CargoHardwareQualityProfile
    func setHardwareQualityProfile(_ profile: CargoHardwareQualityProfile) throws -> CargoHardwareQualityProfile
    func qualityUpgradeCandidates() -> [CargoQualityUpgradeCandidate]
    func execute(_ command: CargoRemoteCommand, clientID: UUID?) async throws -> CargoRemoteSnapshot
}

extension CargoRemoteControlling {
    func followedListSources() -> [CargoFollowedListSource] { [] }
    func followListSource(_ request: CargoFollowedListFollowRequest) throws -> CargoFollowedListSource {
        throw CargoRemoteAPIError.commandFailed("Not implemented.")
    }
    func unfollowListSource(_ request: CargoFollowedListUnfollowRequest) throws -> CargoFollowedListUnfollowResponse {
        CargoFollowedListUnfollowResponse(removed: false)
    }
    func setListSourcePaused(_ request: CargoFollowedListPauseRequest) throws -> CargoFollowedListSource {
        throw CargoRemoteAPIError.notFound
    }
    func checkFollowedListSources(_ request: CargoFollowedListCheckRequest) async throws -> [CargoFollowedListSource] {
        []
    }
    func hardwareQualityProfile() -> CargoHardwareQualityProfile { .appleTV4K }
    func setHardwareQualityProfile(_ profile: CargoHardwareQualityProfile) throws -> CargoHardwareQualityProfile {
        profile
    }
    func qualityUpgradeCandidates() -> [CargoQualityUpgradeCandidate] { [] }
    func refreshLiveFields(of snapshot: inout CargoRemoteSnapshot) {}
    func playbackUpdate() -> (progress: [CargoRemotePlaybackProgress], lastUpdated: Date?)? { nil }
}

/// The single application-facing boundary for future resident API transports.
@MainActor
final class CargoRemoteController: CargoRemoteControlling {
    let coordinator: CargoCoordinator
    private let imdbLiteClient: TMDBClient?

    init(coordinator: CargoCoordinator, imdbLiteClient: TMDBClient? = nil) {
        self.coordinator = coordinator
        self.imdbLiteClient = imdbLiteClient
    }

    func snapshot(clientID: UUID? = nil) -> CargoRemoteSnapshot {
        // Remote clients need the resident to restore its saved Apple TV
        // session even when the Mac Settings page has not been opened.
        coordinator.appleTVPlayback.start()
        let state = coordinator.state
        let clientWatchlist = coordinator.activePersonalWatchlist(for: clientID)
        let watchlistItems = coordinator.watchlistItems(for: clientID)
        let savedTitles = imdbLiteLibraryStatus(state.imdbLiteBookmarks.map(\.title), clientID: clientID)
        let bookmarks = zip(state.imdbLiteBookmarks, savedTitles).map { bookmark, title in
            CargoIMDbLiteBookmark(title: title, savedAt: bookmark.savedAt)
        }
        let posters = coordinator.posterIndex()
        let watchlistIndex = CargoWatchlistIndex(state)
        var snapshot = CargoRemoteSnapshot(
            generatedAt: Date(),
            lastUpdated: state.lastUpdated,
            putIO: CargoRemoteConnection(connected: coordinator.isConnected, status: coordinator.putIOStatus),
            chill: CargoRemoteConnection(connected: coordinator.isChillConnected, status: coordinator.chillStatus),
            appleTV: appleTVConnection,
            disk: coordinator.diskUsage.map(CargoRemoteDiskUsage.init),
            remoteFolderID: coordinator.remoteFolderID,
            remoteFolderName: coordinator.remoteFolderName,
            canGoBackRemoteFolder: coordinator.canGoBackRemoteFolder,
            transfers: state.transfers.map { transfer in
                let presentation = mediaPresentation(for: transfer.name, posters: posters)
                return CargoRemoteTransfer(
                    transfer,
                    displayName: presentation.displayName,
                    posterURL: presentation.posterURL
                )
            },
            files: state.remoteFiles.map { file in
                CargoRemoteFile(file, posterURL: mediaPresentation(for: file.name, posters: posters).posterURL)
            },
            mediaFiles: state.remoteMediaFiles.map { file in
                CargoRemoteFile(file, posterURL: mediaPresentation(for: file.name, posters: posters).posterURL)
            },
            syncJobs: state.localJobs.map { job in
                let presentation = mediaPresentation(for: job.name, posters: posters)
                return CargoRemoteSyncJob(
                    job,
                    displayName: presentation.displayName,
                    posterURL: presentation.posterURL
                )
            },
            library: state.libraryItems.map { item in
                let meta = state.metadata[item.id]
                let cached = meta?.imdbID.flatMap { coordinator.titleEnrichment.cachedEnrichment(imdbID: $0) }
                return CargoRemoteLibraryItem(
                    item,
                    metadata: meta,
                    enrichment: cached,
                    manualMatch: state.metadataOverrides[item.id] != nil
                )
            },
            shelves: state.settings.shelves,
            watchlist: watchlistItems.map { item in
                CargoRemoteWatchlistItem(item, metadata: state.metadata[item.id], progress: coordinator.watchlistProgress(for: item, in: watchlistIndex))
            },
            imdbLiteBookmarks: bookmarks,
            personalCatalog: state.personalCatalog,
            pendingLibraryTrash: state.libraryTrashQueue.map(\.display),
            libraryAvailable: coordinator.watchlistLibraryAvailable,
            history: state.history.map(CargoRemoteHistoryEntry.init),
            chillSearch: CargoRemoteSearchState(
                query: coordinator.chillSearchQuery,
                status: coordinator.chillSearchStatus,
                results: coordinator.chillSearchResults.map(CargoRemoteSearchResult.init)
            ),
            watchlistStatus: clientWatchlist?.status ?? coordinator.imdbWatchlistStatus,
            watchlistURL: clientID == nil ? state.settings.imdbWatchlistURL : clientWatchlist?.url,
            subscriptions: state.subscriptions.map(CargoRemoteSubscription.init),
            subscriptionSchedule: coordinator.subscriptionSchedule(),
            episodeLedger: state.episodeLedger.map(CargoRemoteEpisodeLedgerEntry.init),
            theaterShares: state.theaterShares.map { share in
                let exists = coordinator.resolveFileURL(for: share).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                return CargoRemoteTheaterShare(
                    share,
                    shareURL: coordinator.theaterURLString(for: share),
                    fileExists: exists
                )
            },
            playbackProgress: savedProgress(),
            qualityProfile: CargoRemoteQualityProfile(state.settings.qualityProfile),
            theaterSharingEnabled: state.settings.theaterEnabled
        )
        snapshot.youtube = coordinator.youtubeQuickStatus().connection
        let theaterDefaults = state.settings.defaultTheaterOptions
        snapshot.theaterDefaults = CargoRemoteTheaterDefaults(
            expiresAfterDays: theaterDefaults.expiresAfterDays, maxFullViews: theaterDefaults.maxFullViews,
            maxUniqueViewers: theaterDefaults.maxUniqueViewers, allowDownload: theaterDefaults.allowDownload
        )
        if let exposure = coordinator.theaterExposureStatus {
            let isPublic = exposure.mode == .customDomain || exposure.funnelActive
            snapshot.theaterReach = isPublic ? CargoRemoteTheaterReach.publicInternet : CargoRemoteTheaterReach.privateNetwork
        }
        snapshot.downloadJobs = state.youtubeJobs
        snapshot.youtubeFollows = state.youtubeFollows
        snapshot.libraryDisk = coordinator.libraryDiskSummary
        snapshot.libraryCleanup = coordinator.libraryCleanupReport()
        snapshot.fileHealth = coordinator.fileHealthReport()
        snapshot.extensions = coordinator.extensionRegistry.summaries()
        snapshot.externalJobs = coordinator.extensionRegistry.externalJobs()
        snapshot.inboxItems = coordinator.remoteInboxItems()
        snapshot.upcomingEpisodes = coordinator.upcomingSubscriptionEpisodes()
        snapshot.savedDiscoverViews = state.savedDiscoverViews.isEmpty ? nil : state.savedDiscoverViews
        snapshot.customTVNetworks = state.customTVNetworks.isEmpty ? nil : state.customTVNetworks
        snapshot.followedListSources = state.followedListSources.isEmpty ? nil : state.followedListSources
        snapshot.hardwareQualityProfile = state.settings.hardwareQualityProfile
        snapshot.filmLists = coordinator.filmLists.isEmpty ? nil : coordinator.filmLists
        let upgrades = coordinator.qualityUpgradeCandidates().map(\.id)
        snapshot.qualityUpgradeIDs = upgrades.isEmpty ? nil : upgrades
        snapshot.titleStates = snapshot.makeTitleStates(seriesMetadata: state.seriesStatusMetadata)
        return snapshot
    }

    private var appleTVConnection: CargoRemoteConnection {
        CargoRemoteConnection(connected: coordinator.appleTVPlayback.isConnected, status: coordinator.appleTVPlayback.statusText)
    }

    private func savedProgress() -> [CargoRemotePlaybackProgress] {
        let libraryIDs = Set(coordinator.state.libraryItems.map(\.id))
        return coordinator.state.playbackProgress.values
            .filter { libraryIDs.contains($0.libraryItemID) }
            .sorted { $0.id < $1.id }
    }

    func playbackUpdate() -> (progress: [CargoRemotePlaybackProgress], lastUpdated: Date?)? {
        (savedProgress(), coordinator.state.lastUpdated)
    }

    func refreshLiveFields(of snapshot: inout CargoRemoteSnapshot) {
        snapshot.generatedAt = Date()
        snapshot.lastUpdated = coordinator.state.lastUpdated
        snapshot.playbackProgress = savedProgress()
        snapshot.appleTV = appleTVConnection
        snapshot.disk = coordinator.diskUsage.map(CargoRemoteDiskUsage.init)
        snapshot.libraryAvailable = coordinator.watchlistLibraryAvailable
    }

    private func mediaPresentation(
        for name: String, posters: LibraryOrganizer.PosterIndex
    ) -> (displayName: String, posterURL: String?) {
        let title = LibraryOrganizer.displayTitle(for: name)
        return (title, posters.posterURL(forTitle: title)?.absoluteString)
    }

    /// Per-client search: runs against Chill and returns the results without
    /// touching the resident's own Discover page.
    func search(query: String) async throws -> CargoRemoteSearchState {
        let results = try await coordinator.chillReleases(matching: query)
        return CargoRemoteSearchState(
            query: query,
            status: "\(results.count) result\(results.count == 1 ? "" : "s")",
            results: results.map(CargoRemoteSearchResult.init)
        )
    }

    func imdbLiteTitle(for key: CargoIMDbLiteTitleKey) async throws -> CargoIMDbLiteTitle {
        try await imdbLiteTitle(for: key, mustBeFresh: false)
    }

    /// The saved title page when there is one, else a new one. `mustBeFresh` always asks the sources.
    func imdbLiteTitle(for key: CargoIMDbLiteTitleKey, mustBeFresh: Bool) async throws -> CargoIMDbLiteTitle {
        var title: CargoIMDbLiteTitle
        if imdbLiteClient != nil {
            title = try await loadTitle(for: key, saved: nil).value
        } else {
            title = try await coordinator.titleCache.titles.value(for: key.text, mustBeFresh: mustBeFresh) { saved in
                try await self.loadTitle(for: key, saved: saved)
            }
        }
        // The Library can change after the save, so the saved page does not hold its state.
        if let recommendations = title.recommendations, !recommendations.isEmpty {
            title.recommendations = imdbLiteLibraryStatus(recommendations, clientID: nil)
        }
        return title
    }

    /// Asks TMDB for the title, and OMDb, IMDb and Wikidata at the same time for the rest.
    private func loadTitle(
        for key: CargoIMDbLiteTitleKey, saved: CargoIMDbLiteTitle?
    ) async throws -> CargoAnswerCache<CargoIMDbLiteTitle>.Loaded {
        let details: TMDBClient.IMDbLiteDetails
        do {
            details = try await imdbLiteProvider().imdbLiteTitle(for: key)
        } catch TMDBClient.ClientError.notFound {
            throw CargoRemoteAPIError.titleNotFound
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
        async let enrichmentRead = titleEnrichment(imdbID: details.imdbID, isSeries: details.type == .tv)
        var ratings: OMDBRatings?
        let wantsRatings = details.imdbID != nil && coordinator.hasOMDBKey
        if let imdbID = details.imdbID, wantsRatings {
            ratings = try? await coordinator.fetchDiscoverRatings(imdbID: imdbID, timeout: 4)
        }
        let enrichment = await enrichmentRead
        var title = details.remoteTitle(ratings: ratings, enrichment: enrichment)
        if let saved, saved.tmdbID == title.tmdbID {
            if ratings == nil {
                title.imdbRating = saved.imdbRating
                title.rottenTomatoes = saved.rottenTomatoes
                title.metacritic = saved.metacritic
                title.awards = saved.awards
            }
            if enrichment == nil { title.enrichment = saved.enrichment }
        }
        let isComplete = (ratings != nil || !wantsRatings) && (enrichment != nil || details.imdbID == nil)
        return .init(
            value: title, isComplete: isComplete,
            keys: [CargoIMDbLiteTitleKey.tmdb(details.type, title.tmdbID).text, details.imdbID].compactMap { $0 }
        )
    }

    private func titleEnrichment(imdbID: String?, isSeries: Bool) async -> CargoTitleEnrichment? {
        guard let imdbID else { return nil }
        return await coordinator.titleEnrichment.enrichment(imdbID: imdbID, isSeries: isSeries, timeout: 5)
    }

    private func loadSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        do {
            return try await imdbLiteProvider().imdbLiteSeason(tmdbID: tmdbID, season: season)
        } catch TMDBClient.ClientError.notFound {
            throw CargoRemoteAPIError.titleNotFound
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        try await imdbLiteSeason(tmdbID: tmdbID, season: season, mustBeFresh: false)
    }

    /// The saved season when there is one, else a new one. `mustBeFresh` always asks TMDB.
    func imdbLiteSeason(tmdbID: Int, season: Int, mustBeFresh: Bool) async throws -> CargoIMDbLiteSeason {
        let rawSeason: CargoIMDbLiteSeason
        if imdbLiteClient != nil {
            rawSeason = try await loadSeason(tmdbID: tmdbID, season: season)
        } else {
            let key = CargoTitleCache.seasonKey(tmdbID: tmdbID, season: season)
            rawSeason = try await coordinator.titleCache.seasons.value(for: key, mustBeFresh: mustBeFresh) { _ in
                .init(value: try await self.loadSeason(tmdbID: tmdbID, season: season), isComplete: true, keys: [key])
            }
        }

        let state = coordinator.state
        let matchingShow = state.libraryItems.first { item in
            item.kind == .show &&
            state.metadata[item.id]?.mediaType == .tv &&
            state.metadata[item.id]?.tmdbID == tmdbID
        }
        let imdbID = matchingShow.flatMap { state.metadata[$0.id]?.imdbID }
            ?? state.metadata.values.first { $0.mediaType == .tv && $0.tmdbID == tmdbID && $0.imdbID != nil }?.imdbID
            ?? state.subscriptions.first { $0.tmdbID == tmdbID }?.imdbID
        let normalizedIMDbID = imdbID.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let ledgerByKey = Dictionary(
            state.episodeLedger.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let annotatedEpisodes = rawSeason.episodes.map { episode in
            let inLibrary = matchingShow.map {
                ($0.episodes[episode.seasonNumber] ?? []).contains(episode.episodeNumber)
            } ?? false
            let libraryItemID = inLibrary ? matchingShow?.id : nil
            let ledgerState = normalizedIMDbID.flatMap { id in
                ledgerByKey[EpisodeLedgerEntry.key(imdbID: id, season: episode.seasonNumber, episode: episode.episodeNumber)]?.state.rawValue
            }
            return CargoIMDbLiteEpisode(
                seasonNumber: episode.seasonNumber,
                episodeNumber: episode.episodeNumber,
                title: episode.title,
                overview: episode.overview,
                airDate: episode.airDate,
                runtimeMinutes: episode.runtimeMinutes,
                stillURL: episode.stillURL,
                tmdbRating: episode.tmdbRating,
                libraryItemID: libraryItemID,
                ledgerState: ledgerState,
                // A saved season can be older than the air date.
                isAired: episode.isAired || TMDBClient.isEpisodeAired(episode.airDate, today: Date())
            )
        }

        return CargoIMDbLiteSeason(
            tmdbID: rawSeason.tmdbID,
            seasonNumber: rawSeason.seasonNumber,
            name: rawSeason.name,
            overview: rawSeason.overview,
            airDate: rawSeason.airDate,
            posterURL: rawSeason.posterURL,
            episodes: annotatedEpisodes
        )
    }

    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        guard let search = request.validated() else {
            throw CargoRemoteAPIError.badRequest("Provide one title query, company ID, or genre ID and a valid page.")
        }
        // A text search shows everything. A genre or company list is a Discover list.
        let plain = search.providerRequest
        let at: @Sendable (Int) -> CargoIMDbLiteSearchRequest = { page in
            CargoIMDbLiteSearchRequest(
                query: plain.query, mediaType: plain.mediaType, companyID: plain.companyID, genreID: plain.genreID, page: page
            )
        }
        return try await imdbLitePage(
            { .search(at($0)) }, page: search.page, clientID: clientID,
            context: search.isBrowse ? .discover : .search, showWatched: search.showWatched == true
        ) { provider, page in
            try await provider.imdbLiteSearch(at(page))
        }
    }

    func imdbLiteTrending(page: Int, showWatched: Bool, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        try await imdbLitePage(
            { .trending($0) }, page: page, clientID: clientID, context: .discover, showWatched: showWatched
        ) { provider, page in
            try await provider.imdbLiteTrending(page: page)
        }
    }

    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        guard request.isValid else { throw CargoRemoteAPIError.badRequest("Choose Movies or TV and a valid page.") }
        let mediaType = request.mediaType
        return try await imdbLitePage(
            { .recent(CargoIMDbLiteRecentRequest(mediaType: mediaType, page: $0)) }, page: request.page,
            clientID: clientID, context: .discover, showWatched: request.showWatched == true
        ) { provider, page in
            try await provider.imdbLiteRecent(CargoIMDbLiteRecentRequest(mediaType: mediaType, page: page))
        }
    }

    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        do {
            let provider = try imdbLiteProvider()
            let (genres, _) = try await coordinator.imdbLiteGenreCache.value(for: provider.apiKey) {
                try await provider.imdbLiteGenres()
            }
            return genres
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    /// One provider list page with library status and the title visibility rule. A page that loses titles to
    /// the rule is topped up from the next provider pages.
    private func imdbLitePage(
        _ key: (Int) -> CargoIMDbLitePageKey, page firstPage: Int, clientID: UUID?,
        context: CargoTitleVisibility.Context, showWatched: Bool,
        load: @escaping @Sendable (TMDBClient, Int) async throws -> CargoIMDbLiteSearchPage
    ) async throws -> CargoIMDbLiteSearchPage {
        do {
            let provider = try imdbLiteProvider()
            let index = titleStateIndex(clientID: clientID)
            var hits: [CargoIMDbLiteSearchHit] = []
            var pageNumber = firstPage
            var nextPage: Int?
            var cachedAt: Date?
            for _ in 0..<Self.discoverFillPages {
                let number = pageNumber
                let (page, pageCachedAt) = try await coordinator.imdbLitePageCache.value(
                    for: CargoIMDbLiteProviderPageKey(apiKey: provider.apiKey, page: key(number))
                ) {
                    try await load(provider, number)
                }
                hits += titleVisibility(
                    imdbLiteLibraryStatus(page.results, clientID: clientID), in: context, showWatched: showWatched, index: index
                )
                nextPage = page.nextPage
                cachedAt = pageCachedAt
                guard hits.count < Self.discoverFillTarget, let following = page.nextPage else { break }
                pageNumber = following
            }
            return CargoIMDbLiteSearchPage(results: hits, nextPage: nextPage, cachedAt: cachedAt)
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func imdbLitePerson(id: Int, clientID: UUID?) async throws -> CargoIMDbLitePerson {
        do {
            let person = try await imdbLiteProvider().imdbLitePerson(id: id)
            let titles = imdbLiteLibraryStatus(person.credits.map(\.title), clientID: clientID)
            let credits = zip(person.credits, titles).map { credit, title in
                CargoIMDbLitePersonCredit(
                    title: title, actingRoles: credit.actingRoles, crewJobs: credit.crewJobs,
                    isActing: credit.isActing, isCrew: credit.isCrew
                )
            }
            return CargoIMDbLitePerson(
                id: person.id, name: person.name, profileURL: person.profileURL, biography: person.biography, credits: credits
            )
        } catch TMDBClient.ClientError.notFound {
            throw CargoRemoteAPIError.personNotFound
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage {
        do {
            return try await imdbLiteProvider().imdbLitePeople(query: query, page: page)
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest, clientID: UUID?) throws -> CargoRemoteSnapshot {
        guard let key = CargoIMDbLiteTitleKey(request.key),
              case .tmdb(let type, let id) = key else {
            throw CargoRemoteAPIError.badRequest("Use a typed TMDB movie or series key.")
        }
        let titleKey = "tmdb:\(type.rawValue):\(id)"
        var nextState = coordinator.state
        let exists = nextState.imdbLiteBookmarks.contains { $0.id == titleKey }
        let hookTitle: CargoIMDbLiteSearchHit?
        if request.isSaved {
            guard let source = request.title, source.id == titleKey,
                  let title = Self.bookmarkTitle(source) else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or series that matches the bookmark key.")
            }
            if exists { return snapshot(clientID: clientID) }
            hookTitle = title
            nextState.imdbLiteBookmarks.insert(CargoIMDbLiteBookmark(title: title, savedAt: Date()), at: 0)
            // A save ends the trash hiding and the dismissal, and clears Watched and Not Interested.
            nextState.personalCatalog.noteSaved(title.personalTitle)
        } else {
            guard exists else { return snapshot(clientID: clientID) }
            hookTitle = nextState.imdbLiteBookmarks.first { $0.id == titleKey }?.title
            let removed = hookTitle?.personalTitle
            nextState.imdbLiteBookmarks.removeAll { $0.id == titleKey }
            // Remove from Watchlist also dismisses an imported IMDb row, so the title leaves the Watchlist.
            if let removed, nextState.hasImportedRow(for: removed) {
                nextState.personalCatalog.setDismissed(removed, at: Date())
            }
        }
        nextState.lastUpdated = Date()
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save the bookmark. Try again.")
        }
        coordinator.state = nextState
        if let hookTitle {
            let personal = hookTitle.personalTitle
            coordinator.emitExtensionHook(
                request.isSaved ? .watchlistAdded : .watchlistRemoved,
                title: CargoExtensionTitleRef(
                    mediaType: personal.mediaType, tmdbID: id, imdbID: personal.imdbID,
                    title: personal.title, year: personal.year
                )
            )
        }
        return snapshot(clientID: clientID)
    }

    static func bookmarkTitle(_ source: CargoIMDbLiteSearchHit) -> CargoIMDbLiteSearchHit? {
        let name = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 300 else { return nil }
        let poster: String? = source.posterURL.flatMap { value in
            guard let url = URL(string: value), url.scheme == "https", url.host == "image.tmdb.org",
                  url.port == nil, url.user == nil, url.password == nil else { return nil }
            return url.absoluteString
        }
        let imdbID = CargoIMDbLiteKey.normalized(source.imdbID).flatMap { $0.hasPrefix("tt") ? $0 : nil }
        let rating = source.tmdbRating.flatMap { (0...10).contains($0) ? $0 : nil }
        return CargoIMDbLiteSearchHit(
            tmdbID: source.tmdbID, imdbID: imdbID, mediaType: source.mediaType, title: name, year: source.year,
            overview: source.overview.map { String($0.prefix(1400)) }, posterURL: poster, tmdbRating: rating,
            libraryItemID: nil, isWatchlisted: false
        )
    }

    func imdbLiteLibraryStatus(_ hits: [CargoIMDbLiteSearchHit], clientID: UUID?) -> [CargoIMDbLiteSearchHit] {
        guard !hits.isEmpty else { return [] }
        let state = coordinator.state
        func typedKey(_ metadata: TMDBMetadata) -> String {
            "tmdb:\(metadata.mediaType.rawValue):\(metadata.tmdbID)"
        }
        let library = Dictionary(state.libraryItems.compactMap { item in
            state.metadata[item.id].map { (typedKey($0), item.id) }
        }, uniquingKeysWith: { first, _ in first })
        let watchlist = coordinator.watchlistItems(for: clientID)
        let watchlistIDs = Set(watchlist.map(\.id))
        let watchlistByKey = Dictionary(watchlist.compactMap { item in
            state.metadata[item.id].map { (typedKey($0), item.id) }
        }, uniquingKeysWith: { first, _ in first })

        return hits.map { hit in
            let key = "tmdb:\(hit.mediaType.rawValue):\(hit.tmdbID)"
            let libraryID = library[key]
            let watchlistID = watchlistByKey[key]
            let libraryIMDbID = libraryID.flatMap { state.metadata[$0]?.imdbID }
            let imdbID = hit.imdbID ?? libraryIMDbID ?? watchlistID
            var status = CargoIMDbLiteSearchHit(
                tmdbID: hit.tmdbID, imdbID: imdbID, mediaType: hit.mediaType, title: hit.title, year: hit.year,
                overview: hit.overview, posterURL: hit.posterURL, tmdbRating: hit.tmdbRating,
                libraryItemID: libraryID,
                isWatchlisted: watchlistID != nil || imdbID.map(watchlistIDs.contains) == true,
                returningSeason: hit.returningSeason
            )
            status.rankLabel = hit.rankLabel
            return status
        }
    }

    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        do {
            return try await imdbLiteProvider().imdbLiteCompanies(query: query)
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
    }

    func imdbLiteProvider() throws -> TMDBClient {
        if let imdbLiteClient { return imdbLiteClient }
        guard let apiKey = coordinator.keychain.readTMDBKey(), !apiKey.isEmpty else {
            throw CargoRemoteAPIError.metadataUnavailable
        }
        return TMDBClient(apiKey: apiKey)
    }

    func execute(_ command: CargoRemoteCommand, clientID: UUID? = nil) async throws -> CargoRemoteSnapshot {
        var createdTheaterLink: CargoRemoteTheaterLink?
        var started = CargoRemoteCommandResult()
        switch command {
        case .prepareLibraryTrash(let id):
            let plan = try coordinator.prepareLocalLibraryTrash(itemID: id, clientID: clientID)
            var result = snapshot(clientID: clientID)
            result.libraryTrashPlan = plan
            return result
        case .confirmLibraryTrash(let id):
            try coordinator.confirmLocalLibraryTrash(planID: id, clientID: clientID)
        case .cancelLibraryTrash(let id):
            try coordinator.cancelLocalLibraryTrash(id: id)
        case .runLibraryCleanup:
            coordinator.runLibraryCleanup()
        case .fetchLibrarySubtitles(let id):
            try await coordinator.fetchLibrarySubtitles(id: id)
        case .editPersonalCatalog(let change):
            try await coordinator.applyPersonalCatalogChangeLoadingEpisodes(change)
        case .refresh:
            await coordinator.refreshFromPutIO(force: true)
        case .searchChill(let query):
            await coordinator.searchChill(query: query)
        case .sendChillResult(let id):
            guard let result = coordinator.chillSearchResults.first(where: { $0.id == id }) else {
                throw CargoRemoteControlError.targetNotFound("Chill release \(id)")
            }
            started.transferID = try await coordinator.sendChillResult(result)
        case .sendChillRelease(let url, let title):
            started.transferID = try await coordinator.sendChillRelease(url: url, title: title)
        case .sendWatchlistRelease(let imdbID, let url, let title, let requestID):
            guard let item = coordinator.watchlistItems(for: clientID).first(where: { $0.id == imdbID }) else {
                throw CargoRemoteControlError.targetNotFound("watchlist title \(imdbID)")
            }
            try await coordinator.sendWatchlistRelease(for: item, url: url, title: title, requestID: requestID)
            started.transferID = coordinator.state.watchlistAcquisitions[requestID]?.transferID
        case .addTransfer(let url):
            started.transferID = try await coordinator.addTransfer(url: url)
        case .cancelTransfer(let id):
            try await coordinator.cancelTransfer(id: id)
        case .retryTransfer(let id):
            try await coordinator.retryTransfer(id: id)
        case .cleanFinishedTransfers:
            try await coordinator.cleanFinishedTransfers()
        case .requestExtraction(let remoteFileID):
            try await coordinator.requestExtraction(remoteFileID: remoteFileID)
        case .openRemoteFolder(let remoteFolderID):
            try await coordinator.openRemoteFolder(remoteFolderID: remoteFolderID)
        case .goBackRemoteFolder:
            try await coordinator.goBackRemoteFolder()
        case .deleteRemoteFile(let remoteFileID):
            try await coordinator.deleteRemoteFile(remoteFileID: remoteFileID)
        case .enqueueLocalSync(let remoteFileID):
            coordinator.enqueueLocalSync(remoteFileID: remoteFileID)
            started.jobID = coordinator.state.localJobs.first { $0.remoteFileID == remoteFileID }?.id.uuidString
            // Queue the resident-side work and return immediately. Downloads
            // can outlive a phone request; progress is delivered by the
            // revisioned snapshot feed instead of holding an HTTP request open.
            Task { @MainActor in
                await coordinator.processLocalSync(remoteFileID: remoteFileID)
                await coordinator.scanLibrary()
            }
        case .organizeLocalJob(let id):
            _ = try await coordinator.organizeLocalJobRouted(jobID: id)
            await coordinator.scanLibrary()
        case .skipInboxJob(let id):
            try coordinator.skipInboxJob(jobID: id)
        case .organizeInboxItem(let id):
            _ = try await coordinator.organizeInboxItemRouted(id: id)
            await coordinator.scanLibrary()
        case .skipInboxItem(let id):
            try await coordinator.skipInboxItemRouted(id: id)
        case .replaceInboxItem(let id):
            _ = try await coordinator.replaceInboxItemRouted(id: id)
        case .saveShelf(let shelf):
            try coordinator.saveShelf(shelf)
        case .removeShelf(let id):
            try coordinator.removeShelf(id: id)
        case .moveToShelf(let libraryItemID, let shelfID):
            try coordinator.moveLocalLibraryItem(itemID: libraryItemID, shelfID: shelfID)
            await coordinator.scanLibrary()
        case .setLibraryMatch(let libraryItemID, let tmdbID, let mediaType):
            try await coordinator.setLocalLibraryMatch(itemID: libraryItemID, tmdbID: tmdbID, mediaType: mediaType)
        case .clearLibraryMatch(let libraryItemID):
            try await coordinator.clearLocalLibraryMatch(itemID: libraryItemID)
        case .youtubeGet(let videoID):
            started.jobID = try coordinator.getYouTubeVideo(id: videoID).id
        case .youtubeFollow(let channel):
            try await coordinator.followYouTubeChannel(channel)
        case .youtubeUnfollow(let channelID):
            try coordinator.unfollowYouTubeChannel(channelID: channelID)
        case .refreshWatchlist:
            _ = await coordinator.refreshIMDbWatchlist(force: true)
        case .refreshPersonalWatchlist(let url):
            guard let clientID else {
                throw CargoRemoteControlError.targetNotFound("connected Cargo client")
            }
            _ = await coordinator.refreshClientWatchlist(for: clientID, requestedURL: url)
        case .clearFailedJobs:
            coordinator.clearFailedJobs()
        case .clearHistory:
            coordinator.clearHistory()
        case .addSeriesSubscription(let imdbID, let tmdbID, let title, let year, let backfill):
            try await coordinator.subscribeSeriesFromRemote(
                imdbID: imdbID,
                tmdbID: tmdbID,
                title: title,
                year: year,
                backfill: backfill?.twin() ?? .newOnly
            )
        case .refreshSubscriptionSchedule(let onlyIfMissing):
            try await coordinator.refreshSubscriptionSchedules(onlyIfMissing: onlyIfMissing)
        case .addFeedSubscription(let url, let title, let keywords, let unwantedKeywords, let backfill):
            try coordinator.addFeedSubscription(
                url: url,
                title: title,
                keywords: keywords,
                unwantedKeywords: unwantedKeywords,
                backfill: backfill?.twin() ?? .newOnly
            )
        case .removeSubscription(let id):
            do {
                try coordinator.removeSubscription(id: id)
            } catch SubscriptionError.subscriptionNotFound {
                throw CargoRemoteControlError.targetNotFound("subscription \(id.uuidString.lowercased())")
            }
        case .setSubscriptionPaused(let id, let paused):
            do {
                try coordinator.setSubscriptionPaused(id: id, paused: paused)
            } catch SubscriptionError.subscriptionNotFound {
                throw CargoRemoteControlError.targetNotFound("subscription \(id.uuidString.lowercased())")
            }
        case .refreshFilmLists:
            coordinator.startFilmListRefresh(force: true)
        case .checkSubscriptions(let id):
            do {
                try await coordinator.checkSubscriptionsNow(id: id)
            } catch SubscriptionError.subscriptionNotFound {
                throw CargoRemoteControlError.targetNotFound("subscription \(id?.uuidString.lowercased() ?? "")")
            }
        case .getSeason(let subscriptionID, let season):
            do {
                try await coordinator.getSeasonNow(subscriptionID: subscriptionID, season: season)
            } catch SubscriptionError.subscriptionNotFound {
                throw CargoRemoteControlError.targetNotFound("subscription \(subscriptionID.uuidString.lowercased())")
            }
        case .setSubscriptionQuality(let id, let profile):
            do {
                try coordinator.setSubscriptionQuality(id: id, profile: profile.map(QualityProfile.init))
            } catch SubscriptionError.subscriptionNotFound {
                throw CargoRemoteControlError.targetNotFound("subscription \(id.uuidString.lowercased())")
            }
        case .setEpisodeLedgerState(let imdbID, let season, let episode, let state):
            try coordinator.setEpisodeLedgerState(
                imdbID: imdbID,
                season: season,
                episode: episode,
                state: state.twin()
            )
        case .createTheaterShare(let filePath, let libraryItemID, let season, let episode, let title, let expiresAfterDays, let maxFullViews, let maxUniqueViewers, let allowDownload):
            // A paired client may share a library item only. A file path is a local-only
            // operation (`createLocalTheaterShare`). Fail closed.
            guard filePath == nil else { throw TheaterError.filePathNotAllowedRemotely }
            guard let libraryItemID, !libraryItemID.isEmpty else {
                throw CargoRemoteControlError.targetNotFound("library item id")
            }
            let options = theaterOptions(expiresAfterDays: expiresAfterDays, maxFullViews: maxFullViews, maxUniqueViewers: maxUniqueViewers, allowDownload: allowDownload)
            guard let item = coordinator.state.libraryItems.first(where: { $0.id == libraryItemID }) else {
                throw CargoRemoteControlError.targetNotFound("library item \(libraryItemID)")
            }
            let share = try coordinator.createTheaterShare(forLibraryItem: item, season: season, episode: episode, title: title, options: options)
            createdTheaterLink = await theaterLink(for: share)
        case .updateTheaterShare(let idOrToken, let expiresAfterDays, let maxFullViews, let maxUniqueViewers, let allowDownload):
            _ = try coordinator.updateTheaterShare(
                idOrToken: idOrToken,
                expiresAfterDays: expiresAfterDays,
                maxFullViews: maxFullViews,
                maxUniqueViewers: maxUniqueViewers,
                allowDownload: allowDownload
            )
            if coordinator.theaterExposureStatus?.funnelActive != true {
                await coordinator.refreshTheaterExposureStatus()
            }
        case .revokeTheaterShare(let idOrToken):
            try coordinator.revokeTheaterShare(idOrToken: idOrToken)
        case .deleteTheaterShare(let idOrToken):
            try coordinator.deleteTheaterShare(idOrToken: idOrToken)
        case .matchTheaterShare(let idOrToken, let title, let year):
            _ = try await coordinator.matchTheaterShareOnTMDB(idOrToken: idOrToken, title: title, year: year)
        case .refreshTheaterExposure:
            await coordinator.refreshTheaterExposureStatus()
        }
        var response = snapshot(clientID: clientID)
        response.createdTheaterLink = createdTheaterLink
        response.commandResult = started.isEmpty ? nil : started
        return response
    }
}

extension CargoRemoteController {
    fileprivate func theaterOptions(expiresAfterDays: Int?, maxFullViews: Int?, maxUniqueViewers: Int?, allowDownload: Bool?) -> TheaterCreateOptions {
        let defaults = coordinator.state.settings.defaultTheaterOptions
        return TheaterCreateOptions(
            expiresAfterDays: expiresAfterDays ?? defaults.expiresAfterDays,
            maxFullViews: maxFullViews ?? defaults.maxFullViews,
            maxUniqueViewers: maxUniqueViewers ?? defaults.maxUniqueViewers,
            allowDownload: allowDownload ?? defaults.allowDownload
        )
    }

    fileprivate func theaterLink(for share: TheaterShare) async -> CargoRemoteTheaterLink? {
        if coordinator.theaterExposureStatus?.funnelActive != true {
            await coordinator.refreshTheaterExposureStatus()
        }
        guard let url = URL(string: coordinator.theaterURLString(for: share)) else { return nil }
        return CargoRemoteTheaterLink(title: share.title, url: url)
    }
}

/// A Theater share of a local file path. Only `cargoctl` on this Mac may ask for it,
/// through the local CLI route. The path must sit inside the library folder.
struct CargoLocalTheaterShareRequest: Codable, Equatable, Sendable {
    var filePath: String
    var title: String?
    var expiresAfterDays: Int?
    var maxFullViews: Int?
    var maxUniqueViewers: Int?
    var allowDownload: Bool?

    init(filePath: String, title: String? = nil, expiresAfterDays: Int? = nil, maxFullViews: Int? = nil,
         maxUniqueViewers: Int? = nil, allowDownload: Bool? = nil) {
        self.filePath = filePath
        self.title = title
        self.expiresAfterDays = expiresAfterDays
        self.maxFullViews = maxFullViews
        self.maxUniqueViewers = maxUniqueViewers
        self.allowDownload = allowDownload
    }
}

/// The YouTube key and tool check. Only `cargoctl` on this Mac reaches it, through the local CLI route.
@MainActor
protocol CargoLocalYouTubeSetup: AnyObject {
    func youtubeSetup(_ request: CargoLocalYouTubeRequest) async throws -> CargoYouTubeStatus
}

extension CargoRemoteController: CargoLocalYouTubeSetup {
    func youtubeSetup(_ request: CargoLocalYouTubeRequest) async throws -> CargoYouTubeStatus {
        switch request.action {
        case .status:
            break
        case .setKey:
            try coordinator.saveYouTubeKey(request.key ?? "")
        case .clearKey:
            try coordinator.removeYouTubeKey()
        }
        return await coordinator.youtubeStatus()
    }
}

/// YouTube search for paired clients. The resident holds the key and the quota.
@MainActor
protocol CargoYouTubeSearching: AnyObject {
    func youtubeSearch(query: String) async throws -> CargoYouTubeSearchState
}

/// The YouTube video page and channel page for paired clients.
@MainActor
protocol CargoYouTubePaging: AnyObject {
    func youtubeVideo(videoID: String) async throws -> CargoYouTubeVideoDetail
    func youtubeChannel(channel: String, pageToken: String?) async throws -> CargoYouTubeChannelPage
}

extension CargoRemoteController: CargoYouTubePaging {
    func youtubeVideo(videoID: String) async throws -> CargoYouTubeVideoDetail {
        try await coordinator.youtubeVideoDetail(videoID: videoID)
    }

    func youtubeChannel(channel: String, pageToken: String?) async throws -> CargoYouTubeChannelPage {
        try await coordinator.youtubeChannelPage(channel: channel, pageToken: pageToken)
    }
}

/// Title trivia for paired clients. The resident reads IMDb in a hidden web view (`CargoIMDbTriviaService`).
@MainActor
protocol CargoTitleTriviaProviding: AnyObject {
    func titleTrivia(imdbID: String, refresh: Bool) async -> CargoTitleTrivia
}

extension CargoRemoteController: CargoTitleTriviaProviding {
    func titleTrivia(imdbID: String, refresh: Bool) async -> CargoTitleTrivia {
        await CargoIMDbTriviaService.shared.trivia(imdbID: imdbID, refresh: refresh)
    }
}

/// Movie connections for paired clients. The resident reads IMDb in a hidden web view (`CargoIMDbConnectionsService`).
@MainActor
protocol CargoTitleConnectionsProviding: AnyObject {
    func titleConnections(imdbID: String, refresh: Bool) async -> CargoTitleConnections
}

extension CargoRemoteController: CargoTitleConnectionsProviding {
    func titleConnections(imdbID: String, refresh: Bool) async -> CargoTitleConnections {
        await CargoIMDbConnectionsService.shared.connections(imdbID: imdbID, refresh: refresh)
    }
}

/// YouTube Discover for paired clients: the rows and the feedback. The resident holds the signals.
@MainActor
protocol CargoYouTubeDiscovering: AnyObject {
    func youtubeDiscover(_ request: CargoYouTubeDiscoverRequest) async -> CargoYouTubeDiscoverState
    func youtubeFeedback(_ request: CargoYouTubeFeedbackRequest) async throws -> CargoYouTubeDiscoverState
    func youtubeSeeds(_ request: CargoYouTubeSeedRequest) async throws -> CargoYouTubeSeedList
}

extension CargoRemoteController: CargoYouTubeDiscovering {
    func youtubeDiscover(_ request: CargoYouTubeDiscoverRequest) async -> CargoYouTubeDiscoverState {
        await coordinator.youtubeDiscoverState(row: request.row, refresh: request.refresh)
    }

    func youtubeFeedback(_ request: CargoYouTubeFeedbackRequest) async throws -> CargoYouTubeDiscoverState {
        try await coordinator.youtubeDiscoverFeedback(videoID: request.videoID, action: request.action)
        return await coordinator.youtubeDiscoverState(row: nil, refresh: false)
    }
}

extension CargoRemoteController {
    func youtubeSeeds(_ request: CargoYouTubeSeedRequest) async throws -> CargoYouTubeSeedList {
        try await coordinator.youtubeSeeds(request)
    }
}

extension CargoRemoteController: CargoYouTubeSearching {
    func youtubeSearch(query: String) async throws -> CargoYouTubeSearchState {
        try await coordinator.youtubeSearch(query: query)
    }
}

@MainActor
protocol CargoLocalTheaterSharing: AnyObject {
    func createLocalTheaterShare(_ request: CargoLocalTheaterShareRequest) async throws -> CargoRemoteSnapshot
}

extension CargoRemoteController: CargoLocalTheaterSharing {
    func createLocalTheaterShare(_ request: CargoLocalTheaterShareRequest) async throws -> CargoRemoteSnapshot {
        let options = theaterOptions(
            expiresAfterDays: request.expiresAfterDays,
            maxFullViews: request.maxFullViews,
            maxUniqueViewers: request.maxUniqueViewers,
            allowDownload: request.allowDownload
        )
        let share = try coordinator.createTheaterShare(
            scopedFileURL: URL(fileURLWithPath: request.filePath),
            title: request.title,
            options: options
        )
        var response = snapshot(clientID: nil)
        response.createdTheaterLink = await theaterLink(for: share)
        return response
    }
}

extension CargoRemoteController: CargoRemoteMarkersProviding {
    func markersReport(itemID: String, season: Int?, episode: Int?, fresh: Bool) async throws -> CargoMarkersReport {
        let target = try playbackTarget(itemID: itemID, season: season, episode: episode)
        defer { if target.didStartSecurityScope { target.scopeRoot.stopAccessingSecurityScopedResource() } }
        let duration = await TheaterMediaEngine.shared.probe(fileURL: target.fileURL).durationSeconds
        return await coordinator.markersReport(for: target, durationSeconds: duration, fresh: fresh)
    }
}

extension CargoRemoteController: CargoRemotePlaybackHookEmitting {
    func emitPlaybackHook(_ event: CargoExtensionHookEvent, libraryItemID: String, season: Int?, episode: Int?) {
        coordinator.emitPlaybackHook(event, libraryItemID: libraryItemID, season: season, episode: episode)
    }
}

extension CargoRemoteController: CargoRemotePlaybackProviding {
    func playbackTarget(itemID: String, season: Int?, episode: Int?) throws -> CargoRemotePlaybackTarget {
        guard let item = coordinator.state.libraryItems.first(where: { $0.id == itemID }) else {
            throw CargoPlaybackError.libraryItemNotFound
        }
        guard let root = coordinator.libraryRootURL(),
              FileManager.default.fileExists(atPath: root.path) else {
            throw CargoPlaybackError.libraryUnavailable
        }

        let startedScope = root.startAccessingSecurityScopedResource()
        var keepScope = false
        defer {
            if startedScope && !keepScope { root.stopAccessingSecurityScopedResource() }
        }

        let selectedEpisodeURL: URL?
        switch item.kind {
        case .movie, .video:
            guard season == nil, episode == nil else { throw CargoPlaybackError.libraryItemNotFound }
            selectedEpisodeURL = nil
        case .show:
            guard let season, let episode else { throw CargoPlaybackError.episodeRequired }
            selectedEpisodeURL = coordinator.episodeFileURL(for: item, season: season, episode: episode)
            guard selectedEpisodeURL != nil else { throw CargoPlaybackError.episodeNotFound }
        }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let fileURL = (selectedEpisodeURL ?? root.appendingPathComponent(item.relativePath))
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard fileURL.path.hasPrefix(resolvedRoot.path + "/"),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            throw CargoPlaybackError.fileUnavailable
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw CargoPlaybackError.fileUnavailable
        }

        keepScope = true
        return CargoRemotePlaybackTarget(
            libraryItemID: item.id,
            season: season,
            episode: episode,
            title: CargoEpisodeCode.title(item.displayTitle, season: season, episode: episode),
            fileURL: fileURL,
            scopeRoot: root,
            didStartSecurityScope: startedScope
        )
    }

    func persistPlaybackProgress(
        _ update: CargoRemotePlaybackProgressUpdate,
        for session: CargoPlaybackSessionRecord
    ) throws -> CargoRemotePlaybackProgressUpdateResult {
        guard update.playbackSessionID == session.id,
              let item = coordinator.state.libraryItems.first(where: { $0.id == session.libraryItemID }),
              (item.kind != .show && session.season == nil && session.episode == nil
                || item.kind == .show && session.season != nil && session.episode != nil) else {
            return CargoRemotePlaybackProgressUpdateResult(accepted: false, progress: nil)
        }
        guard update.positionSeconds.isFinite,
              update.positionSeconds >= 0,
              update.positionSeconds <= 86_400 else {
            throw CargoRemoteAPIError.badRequest("Playback position must be between zero and one day.")
        }

        let duration = session.probe.durationSeconds.flatMap { value in
            value.isFinite && value > 0 ? value : nil
        }
        let position = min(update.positionSeconds, duration ?? 86_400)
        var nextState = coordinator.state
        let progress: CargoRemotePlaybackProgress?
        // Mark watched once, when playback first passes the end mark.
        let endMark = CargoContinueWatching.endFraction
        let wasPastEnd = duration.map { total in
            (nextState.playbackProgress[session.progressID]?.positionSeconds ?? 0) >= total * endMark
        } ?? false
        let isPastEnd = update.completed || duration.map { position >= $0 * endMark } == true
        let completesNow = isPastEnd && !wasPastEnd
        if isPastEnd, !wasPastEnd, let title = item.personalTitle(metadata: nextState.metadata[item.id]) {
            let episode = session.season.flatMap { season in
                session.episode.map { CargoPersonalEpisode(season: season, episode: $0) }
            }
            if !nextState.personalCatalog.isWatched(title, episode: episode) {
                // A title Cargo cannot identify must not stop the progress save.
                try? CargoCoordinator.apply(
                    .setWatched(title: title, episode: episode, watched: true, requestID: UUID()),
                    source: .playback, to: &nextState
                )
            }
        }
        if update.completed || position == 0 {
            nextState.playbackProgress.removeValue(forKey: session.progressID)
            progress = nil
        } else {
            let saved = CargoRemotePlaybackProgress(
                libraryItemID: item.id,
                season: session.season,
                episode: session.episode,
                positionSeconds: position,
                durationSeconds: duration,
                updatedAt: Date()
            )
            nextState.playbackProgress[session.progressID] = saved
            progress = saved
        }
        nextState.lastUpdated = Date()
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save the playback position. Try again.")
        }
        // A moved position needs no new snapshot. A title that starts, ends, or becomes resumable does.
        let previous = coordinator.state.playbackProgress[session.progressID]
        if let previous, let progress, previous.isResumable == progress.isResumable, !completesNow {
            coordinator.applyPlaybackPosition(nextState)
        } else {
            coordinator.state = nextState
        }
        if completesNow {
            coordinator.emitPlaybackHook(
                .playbackCompleted, libraryItemID: item.id, season: session.season, episode: session.episode
            )
        }
        return CargoRemotePlaybackProgressUpdateResult(accepted: true, progress: progress)
    }
}
