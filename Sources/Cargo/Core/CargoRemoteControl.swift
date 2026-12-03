import struct CargoRemoteKit.CargoPersonID
import CargoRemoteKit
import Foundation

/// A deliberately small, Codable view of Cargo's local state.
///
/// This is the contract a future HTTP/WebSocket transport will expose. It is
/// intentionally not a Codable wrapper around CargoState: CargoState contains
/// security-scoped bookmarks, local paths, and settings that must stay on the
/// resident Mac.
struct CargoRemoteConnection: Codable, Equatable, Sendable {
    let connected: Bool
    let status: String
}

/// The identity a Cargo installation presents when it connects to another
/// Cargo installation. Credentials stay out of this model; authentication is
/// handled by the resident API bearer token.
struct CargoRemotePresenceRegistration: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let platform: String
    /// The person this device belongs to. Nil on a shared device (Apple TV, Mac).
    var owner: CargoPersonID?
}

struct CargoRemotePresenceHeartbeat: Codable, Equatable, Sendable {
    let id: UUID
}

struct CargoRemotePeer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let platform: String
    let connectedAt: Date
    let lastSeenAt: Date
    var owner: CargoPersonID?
}

struct CargoRemotePresence: Codable, Equatable, Sendable {
    let residentName: String
    let revision: UInt64
    let generatedAt: Date
    let clients: [CargoRemotePeer]
    /// Screens the resident remembers, so a client can list the offline ones.
    let knownScreens: [CargoRemoteKnownScreen]

    init(
        residentName: String,
        revision: UInt64,
        generatedAt: Date,
        clients: [CargoRemotePeer],
        knownScreens: [CargoRemoteKnownScreen] = []
    ) {
        self.residentName = residentName
        self.revision = revision
        self.generatedAt = generatedAt
        self.clients = clients
        self.knownScreens = knownScreens
    }

    private enum CodingKeys: String, CodingKey {
        case residentName, revision, generatedAt, clients, knownScreens
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        residentName = try c.decode(String.self, forKey: .residentName)
        revision = try c.decode(UInt64.self, forKey: .revision)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        clients = try c.decode([CargoRemotePeer].self, forKey: .clients)
        knownScreens = try c.decodeIfPresent([CargoRemoteKnownScreen].self, forKey: .knownScreens) ?? []
    }
}

/// Deliberately unauthenticated, low-information response used only to find
/// Cargo peers before the user has entered the resident bearer token.
struct CargoRemoteDiscovery: Codable, Equatable, Sendable {
    let service: String
    let apiVersion: String
    let instanceID: UUID
    let name: String
    let port: Int
}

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
            lastSeenAt: now,
            owner: registration.owner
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
            lastSeenAt: now,
            owner: entry.peer.owner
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

struct CargoRemoteTransfer: Codable, Equatable, Sendable {
    let id: Int
    let name: String
    let displayName: String?
    let posterURL: String?
    let status: RemoteTransferStatus
    let statusLabel: String
    let progress: Double
    let sizeBytes: Int64
    let updatedAt: Date
    /// Why the transfer looks stuck or failed. Nil when it is fine.
    let problem: String?

    init(_ transfer: RemoteTransfer, displayName: String? = nil, posterURL: String? = nil) {
        id = transfer.id
        name = transfer.name
        self.displayName = displayName
        self.posterURL = posterURL
        status = transfer.status
        statusLabel = transfer.status.displayName
        progress = transfer.progress
        sizeBytes = transfer.sizeBytes
        updatedAt = transfer.updatedAt
        problem = transfer.problem
    }
}

struct CargoRemoteFile: Codable, Equatable, Sendable {
    let id: Int
    let name: String
    let posterURL: String?
    /// Put.io's remote path, never a local filesystem path.
    let remotePath: String
    let type: RemoteFileType
    let typeLabel: String
    let parentID: Int
    let sizeBytes: Int64
    let createdAt: Date

    init(_ file: RemoteFile, posterURL: String? = nil) {
        id = file.id
        name = file.name
        self.posterURL = posterURL
        remotePath = file.displayPath
        type = file.type
        typeLabel = file.type.displayName
        parentID = file.parentID
        sizeBytes = file.sizeBytes
        createdAt = file.createdAt
    }
}

struct CargoRemoteSyncJob: Codable, Equatable, Sendable {
    let id: UUID
    let remoteFileID: Int
    let name: String
    let displayName: String?
    let posterURL: String?
    let status: LocalSyncStatus
    let statusLabel: String
    let progress: Double
    let hasError: Bool
    let errorMessage: String?
    let updatedAt: Date

    init(_ job: LocalSyncJob, displayName: String? = nil, posterURL: String? = nil) {
        id = job.id
        remoteFileID = job.remoteFileID
        name = job.name
        self.displayName = displayName
        self.posterURL = posterURL
        status = job.status
        statusLabel = job.status.displayName
        progress = job.progress
        hasError = job.errorMessage != nil
        errorMessage = job.errorMessage
        updatedAt = job.updatedAt
    }
}

struct CargoRemoteDiskUsage: Codable, Equatable, Sendable {
    let availableBytes: Int64
    let usedBytes: Int64
    let totalBytes: Int64

    init(_ disk: PutIODiskUsage) {
        availableBytes = disk.availableBytes
        usedBytes = disk.usedBytes
        totalBytes = disk.totalBytes
    }
}

struct CargoRemoteTitleMetadata: Codable, Equatable, Sendable {
    let tmdbID: Int
    let imdbID: String?
    let mediaType: String
    let posterURL: String?
    let overview: String?
    let rating: Double?
    let externalURL: String
    let episodeCounts: [Int: Int]

    init(_ metadata: TMDBMetadata) {
        tmdbID = metadata.tmdbID
        imdbID = metadata.imdbID
        mediaType = metadata.mediaType.rawValue
        posterURL = metadata.posterURL?.absoluteString
        overview = metadata.overview
        rating = metadata.voteAverage
        externalURL = metadata.pageURL.absoluteString
        episodeCounts = metadata.episodeCounts
    }
}

struct CargoRemoteLibraryItem: Codable, Equatable, Sendable {
    let id: String
    let kind: LibraryItem.Kind
    let title: String
    let year: Int?
    /// Relative to the configured library root; never an absolute path.
    let relativePath: String
    let sizeBytes: Int64
    let addedAt: Date
    let seasonCount: Int
    let episodeCount: Int
    let episodes: [Int: [Int]]
    let metadata: CargoRemoteTitleMetadata?
    /// Nil means the built-in Movies or TV Shows folder.
    let shelfID: String?

    init(_ item: LibraryItem, metadata: TMDBMetadata? = nil) {
        id = item.id
        kind = item.kind
        title = item.title
        year = item.year
        relativePath = item.relativePath
        sizeBytes = item.sizeBytes
        addedAt = item.addedAt
        seasonCount = item.seasonCount
        episodeCount = item.episodeCount
        episodes = item.episodes
        self.metadata = metadata.map(CargoRemoteTitleMetadata.init)
        shelfID = item.shelfID
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, year, relativePath, sizeBytes, addedAt, seasonCount, episodeCount, episodes, metadata, shelfID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(LibraryItem.Kind.self, forKey: .kind)
        title = try values.decode(String.self, forKey: .title)
        year = try values.decodeIfPresent(Int.self, forKey: .year)
        relativePath = try values.decode(String.self, forKey: .relativePath)
        sizeBytes = try values.decode(Int64.self, forKey: .sizeBytes)
        addedAt = try values.decode(Date.self, forKey: .addedAt)
        seasonCount = try values.decodeIfPresent(Int.self, forKey: .seasonCount) ?? 0
        episodeCount = try values.decodeIfPresent(Int.self, forKey: .episodeCount) ?? 0
        episodes = try values.decodeIfPresent([Int: [Int]].self, forKey: .episodes) ?? [:]
        metadata = try values.decodeIfPresent(CargoRemoteTitleMetadata.self, forKey: .metadata)
        shelfID = try values.decodeIfPresent(String.self, forKey: .shelfID)
    }
}

struct CargoRemoteWatchlistItem: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let year: Int?
    let titleType: String?
    let addedAt: Date?
    let metadata: CargoRemoteTitleMetadata?
    let progress: CargoWatchlistProgress?

    init(_ item: IMDbWatchlistItem, metadata: TMDBMetadata? = nil, progress: CargoWatchlistProgress? = nil) {
        id = item.id
        title = item.title
        year = item.year
        titleType = item.titleType
        addedAt = item.addedAt
        self.metadata = metadata.map(CargoRemoteTitleMetadata.init)
        self.progress = progress
    }
}

struct CargoRemoteHistoryEntry: Codable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let kind: CargoHistoryKind
    let title: String
    let detail: String

    init(_ entry: CargoHistoryEntry) {
        id = entry.id
        date = entry.date
        kind = entry.kind
        title = entry.title
        detail = entry.detail
    }
}

struct CargoRemoteReleaseInfo: Codable, Equatable, Sendable {
    let title: String
    let year: Int?
    let season: Int?
    let episode: Int?
    let episodeEnd: Int?
    let resolution: String
    let quality: String
    let source: String
    let codec: String
    let hdr: String
    let audio: String
    let group: String
    let container: String
    let language: String
    let region: String
    let size: String
    let bitDepth: String
    let edition: String
    let complete: Bool

    init(_ info: ChillReleaseInfo) {
        title = info.title
        year = info.year
        season = info.season
        episode = info.episode
        episodeEnd = info.episodeEnd
        resolution = info.resolution
        quality = info.quality
        source = info.source
        codec = info.codec
        hdr = info.hdr
        audio = info.audio
        group = info.group
        container = info.container
        language = info.language
        region = info.region
        size = info.size
        bitDepth = info.bitDepth
        edition = info.edition
        complete = info.complete
    }
}

struct CargoRemoteSearchResult: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let indexer: String
    let link: String
    let imdbID: String?
    let peers: Int64
    let seeders: Int64
    let size: Int64
    let source: String
    let uploadedAt: String
    let releaseInfo: CargoRemoteReleaseInfo?

    init(_ result: ChillSearchResult) {
        id = result.id
        title = result.title
        indexer = result.indexer
        link = CargoRemoteLinkSanitizer.sanitize(result.link)
        imdbID = result.imdbID
        peers = result.peers
        seeders = result.seeders
        size = result.size
        source = result.source
        uploadedAt = result.uploadedAt
        releaseInfo = result.releaseInfo.map(CargoRemoteReleaseInfo.init)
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

struct CargoRemoteSubscription: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: SubscriptionKind
    let quality: QualityProfile?
    let backfill: SubscriptionBackfillPolicy
    let paused: Bool
    let createdAt: Date
    let lastCheckedAt: Date?
    let lastError: String?

    init(_ subscription: Subscription) {
        id = subscription.id
        switch subscription.kind {
        case .series(let imdbID, let tmdbID, let title, let year):
            kind = .series(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
        case .feed(let url, let title, let keywords, let unwantedKeywords):
            kind = .feed(
                url: CargoRemoteLinkSanitizer.sanitizeFeedURL(url),
                title: title,
                keywords: keywords,
                unwantedKeywords: unwantedKeywords
            )
        }
        quality = subscription.quality
        backfill = subscription.backfill
        paused = subscription.paused
        createdAt = subscription.createdAt
        lastCheckedAt = subscription.lastCheckedAt
        lastError = subscription.lastError
    }
}

struct CargoRemoteEpisodeLedgerEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let imdbID: String
    let season: Int
    let episode: Int
    let state: EpisodeLedgerState
    let stateLabel: String
    let subscriptionID: UUID?
    let releaseTitle: String?
    let putIOTransferID: Int?
    let airedAt: Date?
    let updatedAt: Date
    let attempts: Int
    let nextAttemptAt: Date?

    init(_ entry: EpisodeLedgerEntry) {
        id = entry.id
        imdbID = entry.imdbID
        season = entry.season
        episode = entry.episode
        state = entry.state
        stateLabel = entry.state.displayName
        subscriptionID = entry.subscriptionID
        releaseTitle = entry.releaseTitle
        putIOTransferID = entry.putIOTransferID
        airedAt = entry.airedAt
        updatedAt = entry.updatedAt
        attempts = entry.attempts
        nextAttemptAt = entry.nextAttemptAt
    }
}

struct CargoRemoteTheaterShare: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let token: String
    let shareURL: String
    let title: String
    let subtitle: String?
    let posterURL: String?
    let status: TheaterShareStatus
    let statusLabel: String
    let createdAt: Date
    let expiresAt: Date?
    let maxFullViews: Int?
    let fullViews: Int
    let allowDownload: Bool
    let downloads: Int
    let maxUniqueViewers: Int?
    let uniqueViewerCount: Int
    let blockedViewerAttempts: Int
    let lastAccessedAt: Date?

    init(_ share: TheaterShare, shareURL: String, fileExists: Bool = true) {
        let currentStatus = share.status(fileExists: fileExists)
        id = share.id
        token = share.token
        self.shareURL = shareURL
        title = share.title
        subtitle = share.subtitle
        posterURL = share.posterURL
        status = currentStatus
        statusLabel = currentStatus.displayName
        createdAt = share.createdAt
        expiresAt = share.expiresAt
        maxFullViews = share.maxFullViews
        fullViews = share.fullViews
        allowDownload = share.allowDownload
        downloads = share.downloads
        maxUniqueViewers = share.maxUniqueViewers
        uniqueViewerCount = share.uniqueViewerHashes.count
        blockedViewerAttempts = share.blockedViewerAttempts
        lastAccessedAt = share.lastAccessedAt
    }
}

struct CargoRemoteSearchState: Codable, Equatable, Sendable {
    let query: String
    let status: String
    let results: [CargoRemoteSearchResult]
}

struct CargoRemoteSnapshot: Codable, Equatable, Sendable {
    let generatedAt: Date
    let lastUpdated: Date
    let putIO: CargoRemoteConnection
    let chill: CargoRemoteConnection
    let appleTV: CargoRemoteConnection?
    let disk: CargoRemoteDiskUsage?
    let remoteFolderID: Int
    let remoteFolderName: String
    let canGoBackRemoteFolder: Bool
    let transfers: [CargoRemoteTransfer]
    let files: [CargoRemoteFile]
    let mediaFiles: [CargoRemoteFile]
    let syncJobs: [CargoRemoteSyncJob]
    let library: [CargoRemoteLibraryItem]
    /// The shelves beside Movies and TV Shows.
    let shelves: [CargoShelf]
    let watchlist: [CargoRemoteWatchlistItem]
    let imdbLiteBookmarks: [CargoIMDbLiteBookmark]
    let personalCatalog: CargoPersonalCatalog
    var libraryAvailable: Bool?
    /// Free space, size per shelf and the forecast. It holds no path.
    var libraryDisk: CargoLibraryDiskSummary?
    let pendingLibraryTrash: [CargoLibraryTrashRequest]
    var libraryTrashPlan: CargoLibraryTrashPlan?
    let history: [CargoRemoteHistoryEntry]
    let chillSearch: CargoRemoteSearchState
    let watchlistStatus: String
    /// The URL belonging to the requesting client, or the resident URL when
    /// this snapshot is produced locally.
    let watchlistURL: String?
    let subscriptions: [CargoRemoteSubscription]
    let subscriptionSchedule: [CargoRemoteKit.CargoRemoteSubscriptionSchedule]
    let episodeLedger: [CargoRemoteEpisodeLedgerEntry]
    let theaterShares: [CargoRemoteTheaterShare]
    let playbackProgress: [CargoRemotePlaybackProgress]
    /// Live player state per screen. The API router fills it from the player registry.
    var players: [CargoRemotePlayerState] = []
    let qualityProfile: QualityProfile?
    var theaterSharingEnabled: Bool?
    var createdTheaterLink: CargoRemoteTheaterLink?
    /// Title states by TMDB key and IMDb ID. Older clients ignore the field.
    var titleStates: [String: CargoTitleState] = [:]

    init(
        generatedAt: Date,
        lastUpdated: Date,
        putIO: CargoRemoteConnection,
        chill: CargoRemoteConnection,
        appleTV: CargoRemoteConnection?,
        disk: CargoRemoteDiskUsage?,
        remoteFolderID: Int,
        remoteFolderName: String,
        canGoBackRemoteFolder: Bool,
        transfers: [CargoRemoteTransfer],
        files: [CargoRemoteFile],
        mediaFiles: [CargoRemoteFile],
        syncJobs: [CargoRemoteSyncJob],
        library: [CargoRemoteLibraryItem],
        shelves: [CargoShelf] = [],
        watchlist: [CargoRemoteWatchlistItem],
        imdbLiteBookmarks: [CargoIMDbLiteBookmark] = [],
        personalCatalog: CargoPersonalCatalog = .init(),
        pendingLibraryTrash: [CargoLibraryTrashRequest] = [],
        libraryAvailable: Bool? = nil,
        history: [CargoRemoteHistoryEntry],
        chillSearch: CargoRemoteSearchState,
        watchlistStatus: String,
        watchlistURL: String?,
        subscriptions: [CargoRemoteSubscription] = [],
        subscriptionSchedule: [CargoRemoteKit.CargoRemoteSubscriptionSchedule] = [],
        episodeLedger: [CargoRemoteEpisodeLedgerEntry] = [],
        theaterShares: [CargoRemoteTheaterShare] = [],
        playbackProgress: [CargoRemotePlaybackProgress] = [],
        qualityProfile: QualityProfile? = nil,
        theaterSharingEnabled: Bool? = nil
    ) {
        self.generatedAt = generatedAt
        self.lastUpdated = lastUpdated
        self.putIO = putIO
        self.chill = chill
        self.appleTV = appleTV
        self.disk = disk
        self.remoteFolderID = remoteFolderID
        self.remoteFolderName = remoteFolderName
        self.canGoBackRemoteFolder = canGoBackRemoteFolder
        self.transfers = transfers
        self.files = files
        self.mediaFiles = mediaFiles
        self.syncJobs = syncJobs
        self.library = library
        self.shelves = shelves
        self.watchlist = watchlist
        self.imdbLiteBookmarks = imdbLiteBookmarks
        self.personalCatalog = personalCatalog
        self.pendingLibraryTrash = pendingLibraryTrash
        self.libraryAvailable = libraryAvailable
        self.history = history
        self.chillSearch = chillSearch
        self.watchlistStatus = watchlistStatus
        self.watchlistURL = watchlistURL
        self.subscriptions = subscriptions
        self.subscriptionSchedule = subscriptionSchedule
        self.episodeLedger = episodeLedger
        self.theaterShares = theaterShares
        self.playbackProgress = playbackProgress
        self.qualityProfile = qualityProfile
        self.theaterSharingEnabled = theaterSharingEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case personalCatalog, libraryAvailable, libraryDisk, pendingLibraryTrash, libraryTrashPlan
        case generatedAt, lastUpdated, putIO, chill, appleTV, disk
        case remoteFolderID, remoteFolderName, canGoBackRemoteFolder
        case transfers, files, mediaFiles, syncJobs, library, shelves, watchlist, history
        case chillSearch, watchlistStatus, watchlistURL
        case imdbLiteBookmarks
        case subscriptions, subscriptionSchedule, episodeLedger, theaterShares, playbackProgress, players, qualityProfile
        case theaterSharingEnabled, createdTheaterLink, titleStates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        lastUpdated = try c.decode(Date.self, forKey: .lastUpdated)
        putIO = try c.decode(CargoRemoteConnection.self, forKey: .putIO)
        chill = try c.decode(CargoRemoteConnection.self, forKey: .chill)
        appleTV = try c.decodeIfPresent(CargoRemoteConnection.self, forKey: .appleTV)
        disk = try c.decodeIfPresent(CargoRemoteDiskUsage.self, forKey: .disk)
        remoteFolderID = try c.decode(Int.self, forKey: .remoteFolderID)
        remoteFolderName = try c.decode(String.self, forKey: .remoteFolderName)
        canGoBackRemoteFolder = try c.decode(Bool.self, forKey: .canGoBackRemoteFolder)
        transfers = try c.decode([CargoRemoteTransfer].self, forKey: .transfers)
        files = try c.decode([CargoRemoteFile].self, forKey: .files)
        mediaFiles = try c.decode([CargoRemoteFile].self, forKey: .mediaFiles)
        syncJobs = try c.decode([CargoRemoteSyncJob].self, forKey: .syncJobs)
        library = try c.decode([CargoRemoteLibraryItem].self, forKey: .library)
        shelves = try c.decodeIfPresent([CargoShelf].self, forKey: .shelves) ?? []
        watchlist = try c.decode([CargoRemoteWatchlistItem].self, forKey: .watchlist)
        imdbLiteBookmarks = try c.decodeIfPresent([CargoIMDbLiteBookmark].self, forKey: .imdbLiteBookmarks) ?? []
        personalCatalog = try c.decodeIfPresent(CargoPersonalCatalog.self, forKey: .personalCatalog) ?? .init()
        libraryAvailable = try c.decodeIfPresent(Bool.self, forKey: .libraryAvailable)
        libraryDisk = try c.decodeIfPresent(CargoLibraryDiskSummary.self, forKey: .libraryDisk)
        pendingLibraryTrash = try c.decodeIfPresent([CargoLibraryTrashRequest].self, forKey: .pendingLibraryTrash) ?? []
        libraryTrashPlan = try c.decodeIfPresent(CargoLibraryTrashPlan.self, forKey: .libraryTrashPlan)
        history = try c.decode([CargoRemoteHistoryEntry].self, forKey: .history)
        chillSearch = try c.decode(CargoRemoteSearchState.self, forKey: .chillSearch)
        watchlistStatus = try c.decode(String.self, forKey: .watchlistStatus)
        watchlistURL = try c.decodeIfPresent(String.self, forKey: .watchlistURL)
        subscriptions = try c.decodeIfPresent([CargoRemoteSubscription].self, forKey: .subscriptions) ?? []
        subscriptionSchedule = try c.decodeIfPresent([CargoRemoteKit.CargoRemoteSubscriptionSchedule].self, forKey: .subscriptionSchedule) ?? []
        episodeLedger = try c.decodeIfPresent([CargoRemoteEpisodeLedgerEntry].self, forKey: .episodeLedger) ?? []
        theaterShares = try c.decodeIfPresent([CargoRemoteTheaterShare].self, forKey: .theaterShares) ?? []
        playbackProgress = try c.decodeIfPresent([CargoRemotePlaybackProgress].self, forKey: .playbackProgress) ?? []
        players = try c.decodeIfPresent([CargoRemotePlayerState].self, forKey: .players) ?? []
        qualityProfile = try c.decodeIfPresent(QualityProfile.self, forKey: .qualityProfile)
        theaterSharingEnabled = try c.decodeIfPresent(Bool.self, forKey: .theaterSharingEnabled)
        createdTheaterLink = try c.decodeIfPresent(CargoRemoteTheaterLink.self, forKey: .createdTheaterLink)
        titleStates = try c.decodeIfPresent([String: CargoTitleState].self, forKey: .titleStates) ?? [:]
    }
}

extension CargoRemoteSnapshot {
    /// The title states the snapshot serves. The Mac keeps its own wire copies of the list types, so the
    /// lists cross into the shared Kit types as JSON. Both sides share one wire format.
    func makeTitleStates() -> [String: CargoTitleState] {
        func bridged<Source: Encodable, Target: Decodable>(_ value: Source, as _: Target.Type) -> Target? {
            (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(Target.self, from: $0) }
        }
        return CargoTitleStateIndex(
            personalCatalog: personalCatalog, saved: imdbLiteBookmarks,
            importedWatchlist: bridged(watchlist, as: [CargoRemoteKit.CargoRemoteWatchlistItem].self) ?? [],
            library: bridged(library, as: [CargoRemoteKit.CargoRemoteLibraryItem].self) ?? [],
            subscriptions: bridged(subscriptions, as: [CargoRemoteKit.CargoRemoteSubscription].self) ?? [],
            playbackProgress: playbackProgress,
            syncJobs: bridged(syncJobs, as: [CargoRemoteKit.CargoRemoteSyncJob].self) ?? [],
            transfers: bridged(transfers, as: [CargoRemoteKit.CargoRemoteTransfer].self) ?? []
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
                status: $0.status,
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
                type: $0.type,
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
                type: $0.type,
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
                status: $0.status,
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
                kind: $0.kind,
                title: $0.title,
                year: $0.year,
                relativePath: $0.relativePath,
                sizeBytes: $0.sizeBytes,
                addedAt: $0.addedAt,
                episodes: $0.episodes,
                shelfID: $0.shelfID
            )
        }
        state.settings.shelves = shelves
        state.imdbWatchlistItems = watchlist.map {
            IMDbWatchlistItem(id: $0.id, title: $0.title, year: $0.year, titleType: $0.titleType, addedAt: $0.addedAt)
        }
        state.imdbLiteBookmarks = imdbLiteBookmarks
        state.personalCatalog = personalCatalog
        state.history = history.map {
            CargoHistoryEntry(id: $0.id, date: $0.date, kind: $0.kind, title: $0.title, detail: $0.detail)
        }
        state.subscriptions = subscriptions.map {
            Subscription(
                id: $0.id,
                kind: $0.kind,
                quality: $0.quality,
                backfill: $0.backfill,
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
                state: $0.state,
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

/// Commands are transport-neutral. An HTTP adapter can decode this enum
/// without knowing anything about AppKit, Keychain, or CargoCoordinator.
enum CargoRemoteCommand: Codable, Equatable, Sendable {
    case editPersonalCatalog(CargoPersonalCatalogChange)
    case prepareLibraryTrash(id: String)
    case confirmLibraryTrash(planID: UUID)
    case cancelLibraryTrash(id: UUID)
    case refresh
    case searchChill(query: String)
    case sendChillResult(id: String)
    /// A release the client found through its own per-client search; the
    /// resident never held it, so the link travels with the command.
    case sendChillRelease(url: String, title: String?)
    case sendWatchlistRelease(imdbID: String, url: String, title: String, requestID: UUID)
    case addTransfer(url: String)
    case cancelTransfer(id: Int)
    case retryTransfer(id: Int)
    case cleanFinishedTransfers
    case requestExtraction(remoteFileID: Int)
    case openRemoteFolder(remoteFolderID: Int)
    case goBackRemoteFolder
    case deleteRemoteFile(remoteFileID: Int)
    case enqueueLocalSync(remoteFileID: Int)
    case organizeLocalJob(id: UUID)
    /// Adds a shelf, or replaces the one with the same ID. An empty ID makes a new one.
    case saveShelf(CargoShelf)
    case removeShelf(id: String)
    /// Moves a library title to a shelf. A nil shelf means the built-in Movies or TV Shows folder.
    case moveToShelf(libraryItemID: String, shelfID: String?)
    case refreshWatchlist
    case refreshPersonalWatchlist(url: String?)
    case clearFailedJobs
    case clearHistory
    case addSeriesSubscription(imdbID: String?, tmdbID: Int?, title: String, year: Int?, backfill: SubscriptionBackfillPolicy?)
    case refreshSubscriptionSchedule(onlyIfMissing: Bool = false)
    case addFeedSubscription(url: String, title: String, keywords: [String], unwantedKeywords: [String], backfill: SubscriptionBackfillPolicy?)
    case removeSubscription(id: UUID)
    case setSubscriptionPaused(id: UUID, paused: Bool)
    case setEpisodeLedgerState(imdbID: String, season: Int, episode: Int, state: EpisodeLedgerState)
    case createTheaterShare(filePath: String?, libraryItemID: String?, season: Int?, episode: Int?, title: String?, expiresAfterDays: Int?, maxFullViews: Int?, maxUniqueViewers: Int?, allowDownload: Bool?)
    case updateTheaterShare(idOrToken: String, expiresAfterDays: Int?, maxFullViews: Int?, maxUniqueViewers: Int?, allowDownload: Bool?)
    case revokeTheaterShare(idOrToken: String)
    case deleteTheaterShare(idOrToken: String)
    case refreshTheaterExposure

    private enum CodingKeys: String, CodingKey {
        case change
        case type
        case query
        case id
        case url
        case title
        case remoteFileID
        case season
        case episode
        case imdbID
        case tmdbID
        case year
        case keywords
        case unwantedKeywords
        case backfill
        case paused
        case state
        case filePath
        case libraryItemID
        case expiresAfterDays
        case maxFullViews
        case maxUniqueViewers
        case allowDownload
        case idOrToken
        case requestID
        case onlyIfMissing
        case shelf
        case shelfID
    }

    private enum Kind: String, Codable {
        case editPersonalCatalog, prepareLibraryTrash, confirmLibraryTrash, cancelLibraryTrash
        case refresh
        case searchChill
        case sendChillResult
        case sendChillRelease
        case sendWatchlistRelease
        case addTransfer
        case cancelTransfer
        case retryTransfer
        case cleanFinishedTransfers
        case requestExtraction
        case openRemoteFolder
        case goBackRemoteFolder
        case deleteRemoteFile
        case enqueueLocalSync
        case organizeLocalJob
        case saveShelf
        case removeShelf
        case moveToShelf
        case refreshWatchlist
        case refreshPersonalWatchlist
        case clearFailedJobs
        case clearHistory
        case addSeriesSubscription
        case refreshSubscriptionSchedule
        case addFeedSubscription
        case removeSubscription
        case setSubscriptionPaused
        case setEpisodeLedgerState
        case createTheaterShare
        case updateTheaterShare
        case revokeTheaterShare
        case deleteTheaterShare
        case refreshTheaterExposure
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(Kind.self, forKey: .type) {
        case .editPersonalCatalog:
            self = .editPersonalCatalog(try values.decode(CargoPersonalCatalogChange.self, forKey: .change))
        case .prepareLibraryTrash:
            self = .prepareLibraryTrash(id: try values.decode(String.self, forKey: .libraryItemID))
        case .confirmLibraryTrash:
            self = .confirmLibraryTrash(planID: try values.decode(UUID.self, forKey: .requestID))
        case .cancelLibraryTrash:
            self = .cancelLibraryTrash(id: try values.decode(UUID.self, forKey: .requestID))
        case .refresh:
            self = .refresh
        case .searchChill:
            self = .searchChill(query: try values.decode(String.self, forKey: .query))
        case .sendChillResult:
            self = .sendChillResult(id: try values.decode(String.self, forKey: .id))
        case .sendChillRelease:
            self = .sendChillRelease(
                url: try values.decode(String.self, forKey: .url),
                title: try values.decodeIfPresent(String.self, forKey: .title)
            )
        case .sendWatchlistRelease:
            self = .sendWatchlistRelease(
                imdbID: try values.decode(String.self, forKey: .imdbID),
                url: try values.decode(String.self, forKey: .url),
                title: try values.decode(String.self, forKey: .title),
                requestID: try values.decode(UUID.self, forKey: .requestID)
            )
        case .addTransfer:
            self = .addTransfer(url: try values.decode(String.self, forKey: .url))
        case .cancelTransfer:
            self = .cancelTransfer(id: try values.decode(Int.self, forKey: .id))
        case .retryTransfer:
            self = .retryTransfer(id: try values.decode(Int.self, forKey: .id))
        case .cleanFinishedTransfers:
            self = .cleanFinishedTransfers
        case .requestExtraction:
            self = .requestExtraction(remoteFileID: try values.decode(Int.self, forKey: .remoteFileID))
        case .openRemoteFolder:
            self = .openRemoteFolder(remoteFolderID: try values.decode(Int.self, forKey: .remoteFileID))
        case .goBackRemoteFolder:
            self = .goBackRemoteFolder
        case .deleteRemoteFile:
            self = .deleteRemoteFile(remoteFileID: try values.decode(Int.self, forKey: .remoteFileID))
        case .enqueueLocalSync:
            self = .enqueueLocalSync(remoteFileID: try values.decode(Int.self, forKey: .remoteFileID))
        case .organizeLocalJob:
            self = .organizeLocalJob(id: try values.decode(UUID.self, forKey: .id))
        case .saveShelf:
            self = .saveShelf(try values.decode(CargoShelf.self, forKey: .shelf))
        case .removeShelf:
            self = .removeShelf(id: try values.decode(String.self, forKey: .shelfID))
        case .moveToShelf:
            self = .moveToShelf(
                libraryItemID: try values.decode(String.self, forKey: .libraryItemID),
                shelfID: try values.decodeIfPresent(String.self, forKey: .shelfID)
            )
        case .refreshWatchlist:
            self = .refreshWatchlist
        case .refreshPersonalWatchlist:
            self = .refreshPersonalWatchlist(url: try values.decodeIfPresent(String.self, forKey: .url))
        case .clearFailedJobs:
            self = .clearFailedJobs
        case .clearHistory:
            self = .clearHistory
        case .addSeriesSubscription:
            self = .addSeriesSubscription(
                imdbID: try values.decodeIfPresent(String.self, forKey: .imdbID),
                tmdbID: try values.decodeIfPresent(Int.self, forKey: .tmdbID),
                title: try values.decode(String.self, forKey: .title),
                year: try values.decodeIfPresent(Int.self, forKey: .year),
                backfill: try values.decodeIfPresent(SubscriptionBackfillPolicy.self, forKey: .backfill)
            )
        case .refreshSubscriptionSchedule:
            self = .refreshSubscriptionSchedule(onlyIfMissing: try values.decodeIfPresent(Bool.self, forKey: .onlyIfMissing) ?? false)
        case .addFeedSubscription:
            self = .addFeedSubscription(
                url: try values.decode(String.self, forKey: .url),
                title: try values.decode(String.self, forKey: .title),
                keywords: try values.decodeIfPresent([String].self, forKey: .keywords) ?? [],
                unwantedKeywords: try values.decodeIfPresent([String].self, forKey: .unwantedKeywords) ?? [],
                backfill: try values.decodeIfPresent(SubscriptionBackfillPolicy.self, forKey: .backfill)
            )
        case .removeSubscription:
            self = .removeSubscription(id: try values.decode(UUID.self, forKey: .id))
        case .setSubscriptionPaused:
            self = .setSubscriptionPaused(
                id: try values.decode(UUID.self, forKey: .id),
                paused: try values.decode(Bool.self, forKey: .paused)
            )
        case .setEpisodeLedgerState:
            self = .setEpisodeLedgerState(
                imdbID: try values.decode(String.self, forKey: .imdbID),
                season: try values.decode(Int.self, forKey: .season),
                episode: try values.decode(Int.self, forKey: .episode),
                state: try values.decode(EpisodeLedgerState.self, forKey: .state)
            )
        case .createTheaterShare:
            self = .createTheaterShare(
                filePath: try values.decodeIfPresent(String.self, forKey: .filePath),
                libraryItemID: try values.decodeIfPresent(String.self, forKey: .libraryItemID),
                season: try values.decodeIfPresent(Int.self, forKey: .season),
                episode: try values.decodeIfPresent(Int.self, forKey: .episode),
                title: try values.decodeIfPresent(String.self, forKey: .title),
                expiresAfterDays: try values.decodeIfPresent(Int.self, forKey: .expiresAfterDays),
                maxFullViews: try values.decodeIfPresent(Int.self, forKey: .maxFullViews),
                maxUniqueViewers: try values.decodeIfPresent(Int.self, forKey: .maxUniqueViewers),
                allowDownload: try values.decodeIfPresent(Bool.self, forKey: .allowDownload)
            )
        case .revokeTheaterShare:
            self = .revokeTheaterShare(idOrToken: try values.decode(String.self, forKey: .idOrToken))
        case .updateTheaterShare:
            self = .updateTheaterShare(
                idOrToken: try values.decode(String.self, forKey: .idOrToken),
                expiresAfterDays: try values.decodeIfPresent(Int.self, forKey: .expiresAfterDays),
                maxFullViews: try values.decodeIfPresent(Int.self, forKey: .maxFullViews),
                maxUniqueViewers: try values.decodeIfPresent(Int.self, forKey: .maxUniqueViewers),
                allowDownload: try values.decodeIfPresent(Bool.self, forKey: .allowDownload)
            )
        case .deleteTheaterShare:
            self = .deleteTheaterShare(idOrToken: try values.decode(String.self, forKey: .idOrToken))
        case .refreshTheaterExposure:
            self = .refreshTheaterExposure
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .editPersonalCatalog(let change):
            try values.encode(Kind.editPersonalCatalog, forKey: .type)
            try values.encode(change, forKey: .change)
        case .prepareLibraryTrash(let id):
            try values.encode(Kind.prepareLibraryTrash, forKey: .type)
            try values.encode(id, forKey: .libraryItemID)
        case .confirmLibraryTrash(let id):
            try values.encode(Kind.confirmLibraryTrash, forKey: .type)
            try values.encode(id, forKey: .requestID)
        case .cancelLibraryTrash(let id):
            try values.encode(Kind.cancelLibraryTrash, forKey: .type)
            try values.encode(id, forKey: .requestID)
        case .refresh:
            try values.encode(Kind.refresh, forKey: .type)
        case .searchChill(let query):
            try values.encode(Kind.searchChill, forKey: .type)
            try values.encode(query, forKey: .query)
        case .sendChillResult(let id):
            try values.encode(Kind.sendChillResult, forKey: .type)
            try values.encode(id, forKey: .id)
        case .sendChillRelease(let url, let title):
            try values.encode(Kind.sendChillRelease, forKey: .type)
            try values.encode(url, forKey: .url)
            try values.encodeIfPresent(title, forKey: .title)
        case .sendWatchlistRelease(let imdbID, let url, let title, let requestID):
            try values.encode(Kind.sendWatchlistRelease, forKey: .type)
            try values.encode(imdbID, forKey: .imdbID)
            try values.encode(url, forKey: .url)
            try values.encode(title, forKey: .title)
            try values.encode(requestID, forKey: .requestID)
        case .addTransfer(let url):
            try values.encode(Kind.addTransfer, forKey: .type)
            try values.encode(url, forKey: .url)
        case .cancelTransfer(let id):
            try values.encode(Kind.cancelTransfer, forKey: .type)
            try values.encode(id, forKey: .id)
        case .retryTransfer(let id):
            try values.encode(Kind.retryTransfer, forKey: .type)
            try values.encode(id, forKey: .id)
        case .cleanFinishedTransfers:
            try values.encode(Kind.cleanFinishedTransfers, forKey: .type)
        case .requestExtraction(let remoteFileID):
            try values.encode(Kind.requestExtraction, forKey: .type)
            try values.encode(remoteFileID, forKey: .remoteFileID)
        case .openRemoteFolder(let remoteFolderID):
            try values.encode(Kind.openRemoteFolder, forKey: .type)
            try values.encode(remoteFolderID, forKey: .remoteFileID)
        case .goBackRemoteFolder:
            try values.encode(Kind.goBackRemoteFolder, forKey: .type)
        case .deleteRemoteFile(let remoteFileID):
            try values.encode(Kind.deleteRemoteFile, forKey: .type)
            try values.encode(remoteFileID, forKey: .remoteFileID)
        case .enqueueLocalSync(let remoteFileID):
            try values.encode(Kind.enqueueLocalSync, forKey: .type)
            try values.encode(remoteFileID, forKey: .remoteFileID)
        case .organizeLocalJob(let id):
            try values.encode(Kind.organizeLocalJob, forKey: .type)
            try values.encode(id, forKey: .id)
        case .saveShelf(let shelf):
            try values.encode(Kind.saveShelf, forKey: .type)
            try values.encode(shelf, forKey: .shelf)
        case .removeShelf(let id):
            try values.encode(Kind.removeShelf, forKey: .type)
            try values.encode(id, forKey: .shelfID)
        case .moveToShelf(let libraryItemID, let shelfID):
            try values.encode(Kind.moveToShelf, forKey: .type)
            try values.encode(libraryItemID, forKey: .libraryItemID)
            try values.encodeIfPresent(shelfID, forKey: .shelfID)
        case .refreshWatchlist:
            try values.encode(Kind.refreshWatchlist, forKey: .type)
        case .refreshPersonalWatchlist(let url):
            try values.encode(Kind.refreshPersonalWatchlist, forKey: .type)
            try values.encodeIfPresent(url, forKey: .url)
        case .clearFailedJobs:
            try values.encode(Kind.clearFailedJobs, forKey: .type)
        case .clearHistory:
            try values.encode(Kind.clearHistory, forKey: .type)
        case .addSeriesSubscription(let imdbID, let tmdbID, let title, let year, let backfill):
            try values.encode(Kind.addSeriesSubscription, forKey: .type)
            try values.encodeIfPresent(imdbID, forKey: .imdbID)
            try values.encodeIfPresent(tmdbID, forKey: .tmdbID)
            try values.encode(title, forKey: .title)
            try values.encodeIfPresent(year, forKey: .year)
            try values.encodeIfPresent(backfill, forKey: .backfill)
        case .refreshSubscriptionSchedule(let onlyIfMissing):
            try values.encode(Kind.refreshSubscriptionSchedule, forKey: .type)
            if onlyIfMissing { try values.encode(true, forKey: .onlyIfMissing) }
        case .addFeedSubscription(let url, let title, let keywords, let unwantedKeywords, let backfill):
            try values.encode(Kind.addFeedSubscription, forKey: .type)
            try values.encode(url, forKey: .url)
            try values.encode(title, forKey: .title)
            try values.encode(keywords, forKey: .keywords)
            try values.encode(unwantedKeywords, forKey: .unwantedKeywords)
            try values.encodeIfPresent(backfill, forKey: .backfill)
        case .removeSubscription(let id):
            try values.encode(Kind.removeSubscription, forKey: .type)
            try values.encode(id, forKey: .id)
        case .setSubscriptionPaused(let id, let paused):
            try values.encode(Kind.setSubscriptionPaused, forKey: .type)
            try values.encode(id, forKey: .id)
            try values.encode(paused, forKey: .paused)
        case .setEpisodeLedgerState(let imdbID, let season, let episode, let state):
            try values.encode(Kind.setEpisodeLedgerState, forKey: .type)
            try values.encode(imdbID, forKey: .imdbID)
            try values.encode(season, forKey: .season)
            try values.encode(episode, forKey: .episode)
            try values.encode(state, forKey: .state)
        case .createTheaterShare(let filePath, let libraryItemID, let season, let episode, let title, let expiresAfterDays, let maxFullViews, let maxUniqueViewers, let allowDownload):
            try values.encode(Kind.createTheaterShare, forKey: .type)
            try values.encodeIfPresent(filePath, forKey: .filePath)
            try values.encodeIfPresent(libraryItemID, forKey: .libraryItemID)
            try values.encodeIfPresent(season, forKey: .season)
            try values.encodeIfPresent(episode, forKey: .episode)
            try values.encodeIfPresent(title, forKey: .title)
            try values.encodeIfPresent(expiresAfterDays, forKey: .expiresAfterDays)
            try values.encodeIfPresent(maxFullViews, forKey: .maxFullViews)
            try values.encodeIfPresent(maxUniqueViewers, forKey: .maxUniqueViewers)
            try values.encodeIfPresent(allowDownload, forKey: .allowDownload)
        case .revokeTheaterShare(let idOrToken):
            try values.encode(Kind.revokeTheaterShare, forKey: .type)
            try values.encode(idOrToken, forKey: .idOrToken)
        case .updateTheaterShare(let idOrToken, let expiresAfterDays, let maxFullViews, let maxUniqueViewers, let allowDownload):
            try values.encode(Kind.updateTheaterShare, forKey: .type)
            try values.encode(idOrToken, forKey: .idOrToken)
            try values.encodeIfPresent(expiresAfterDays, forKey: .expiresAfterDays)
            try values.encodeIfPresent(maxFullViews, forKey: .maxFullViews)
            try values.encodeIfPresent(maxUniqueViewers, forKey: .maxUniqueViewers)
            try values.encodeIfPresent(allowDownload, forKey: .allowDownload)
        case .deleteTheaterShare(let idOrToken):
            try values.encode(Kind.deleteTheaterShare, forKey: .type)
            try values.encode(idOrToken, forKey: .idOrToken)
        case .refreshTheaterExposure:
            try values.encode(Kind.refreshTheaterExposure, forKey: .type)
        }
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
    func listImportExtract(url: String, clientID: UUID?) async throws -> CargoListImportReview
    func listImportConfirm(_ request: CargoListImportConfirmRequest, clientID: UUID?) throws -> CargoListImportResult
    func execute(_ command: CargoRemoteCommand, clientID: UUID?) async throws -> CargoRemoteSnapshot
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
        let libraryIDs = Set(state.libraryItems.map(\.id))
        var snapshot = CargoRemoteSnapshot(
            generatedAt: Date(),
            lastUpdated: state.lastUpdated,
            putIO: CargoRemoteConnection(connected: coordinator.isConnected, status: coordinator.putIOStatus),
            chill: CargoRemoteConnection(connected: coordinator.isChillConnected, status: coordinator.chillStatus),
            appleTV: CargoRemoteConnection(connected: coordinator.appleTVPlayback.isConnected, status: coordinator.appleTVPlayback.statusText),
            disk: coordinator.diskUsage.map(CargoRemoteDiskUsage.init),
            remoteFolderID: coordinator.remoteFolderID,
            remoteFolderName: coordinator.remoteFolderName,
            canGoBackRemoteFolder: coordinator.canGoBackRemoteFolder,
            transfers: state.transfers.map { transfer in
                let presentation = mediaPresentation(for: transfer.name, state: state)
                return CargoRemoteTransfer(
                    transfer,
                    displayName: presentation.displayName,
                    posterURL: presentation.posterURL
                )
            },
            files: state.remoteFiles.map { file in
                CargoRemoteFile(file, posterURL: mediaPresentation(for: file.name, state: state).posterURL)
            },
            mediaFiles: state.remoteMediaFiles.map { file in
                CargoRemoteFile(file, posterURL: mediaPresentation(for: file.name, state: state).posterURL)
            },
            syncJobs: state.localJobs.map { job in
                let presentation = mediaPresentation(for: job.name, state: state)
                return CargoRemoteSyncJob(
                    job,
                    displayName: presentation.displayName,
                    posterURL: presentation.posterURL
                )
            },
            library: state.libraryItems.map { CargoRemoteLibraryItem($0, metadata: state.metadata[$0.id]) },
            shelves: state.settings.shelves,
            watchlist: watchlistItems.map { item in
                CargoRemoteWatchlistItem(item, metadata: state.metadata[item.id], progress: coordinator.watchlistProgress(for: item))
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
            playbackProgress: state.playbackProgress.values
                .filter { libraryIDs.contains($0.libraryItemID) }
                .sorted { $0.id < $1.id },
            qualityProfile: state.settings.qualityProfile,
            theaterSharingEnabled: state.settings.theaterEnabled
        )
        snapshot.libraryDisk = coordinator.libraryDiskSummary
        snapshot.titleStates = snapshot.makeTitleStates()
        return snapshot
    }

    private func mediaPresentation(for name: String, state: CargoState) -> (displayName: String, posterURL: String?) {
        (
            LibraryOrganizer.displayTitle(for: name),
            LibraryOrganizer.posterURL(for: name, library: state.libraryItems, metadata: state.metadata)?.absoluteString
        )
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
        let details: TMDBClient.IMDbLiteDetails
        do {
            details = try await imdbLiteProvider().imdbLiteTitle(for: key)
        } catch TMDBClient.ClientError.notFound {
            throw CargoRemoteAPIError.titleNotFound
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
        }
        var ratings: OMDBRatings?
        if let imdbID = details.imdbID, coordinator.hasOMDBKey {
            ratings = try? await coordinator.fetchDiscoverRatings(imdbID: imdbID, timeout: 4)
        }
        let baseTitle = details.remoteTitle(ratings: ratings)
        guard let recommendations = baseTitle.recommendations, !recommendations.isEmpty else {
            return baseTitle
        }
        let enrichedRecommendations = imdbLiteLibraryStatus(recommendations, clientID: nil)
        return details.remoteTitle(ratings: ratings, recommendations: enrichedRecommendations)
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        let rawSeason: CargoIMDbLiteSeason
        do {
            rawSeason = try await imdbLiteProvider().imdbLiteSeason(tmdbID: tmdbID, season: season)
        } catch TMDBClient.ClientError.notFound {
            throw CargoRemoteAPIError.titleNotFound
        } catch {
            throw CargoRemoteAPIError.metadataUnavailable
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
                isAired: episode.isAired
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
        if request.isSaved {
            guard let source = request.title, source.id == titleKey,
                  let title = Self.bookmarkTitle(source) else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or series that matches the bookmark key.")
            }
            if exists { return snapshot(clientID: clientID) }
            nextState.imdbLiteBookmarks.insert(CargoIMDbLiteBookmark(title: title, savedAt: Date()), at: 0)
            // Saving the title again ends its trash hiding.
            nextState.personalCatalog.clearTrashed(title.personalTitle)
            // Watchlist and watched exclude each other. History stays.
            let target = title.personalTitle
            for index in nextState.personalCatalog.entries.indices {
                let entry = nextState.personalCatalog.entries[index]
                if entry.episode == nil, entry.title.matches(target), entry.isWatched == true {
                    nextState.personalCatalog.entries[index].isWatched = false
                    nextState.personalCatalog.entries[index].updatedAt = Date()
                }
                // Watchlist and Not Interested exclude each other.
                if entry.episode == nil, entry.title.matches(target), entry.isNotInterested == true {
                    nextState.personalCatalog.entries[index].isNotInterested = nil
                    nextState.personalCatalog.entries[index].notInterestedAt = nil
                    nextState.personalCatalog.entries[index].updatedAt = Date()
                }
            }
            nextState.personalCatalog.entries.removeAll { !$0.holdsRecord }
        } else {
            guard exists else { return snapshot(clientID: clientID) }
            nextState.imdbLiteBookmarks.removeAll { $0.id == titleKey }
        }
        nextState.lastUpdated = Date()
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save the bookmark. Try again.")
        }
        coordinator.state = nextState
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
            return CargoIMDbLiteSearchHit(
                tmdbID: hit.tmdbID, imdbID: imdbID, mediaType: hit.mediaType, title: hit.title, year: hit.year,
                overview: hit.overview, posterURL: hit.posterURL, tmdbRating: hit.tmdbRating,
                libraryItemID: libraryID,
                isWatchlisted: watchlistID != nil || imdbID.map(watchlistIDs.contains) == true
            )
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
            try await coordinator.sendChillResult(result)
        case .sendChillRelease(let url, let title):
            try await coordinator.sendChillRelease(url: url, title: title)
        case .sendWatchlistRelease(let imdbID, let url, let title, let requestID):
            guard let item = coordinator.watchlistItems(for: clientID).first(where: { $0.id == imdbID }) else {
                throw CargoRemoteControlError.targetNotFound("watchlist title \(imdbID)")
            }
            try await coordinator.sendWatchlistRelease(for: item, url: url, title: title, requestID: requestID)
        case .addTransfer(let url):
            try await coordinator.addTransfer(url: url)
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
        case .saveShelf(let shelf):
            try coordinator.saveShelf(shelf)
        case .removeShelf(let id):
            try coordinator.removeShelf(id: id)
        case .moveToShelf(let libraryItemID, let shelfID):
            try coordinator.moveLocalLibraryItem(itemID: libraryItemID, shelfID: shelfID)
            await coordinator.scanLibrary()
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
                backfill: backfill ?? .newOnly
            )
        case .refreshSubscriptionSchedule(let onlyIfMissing):
            try await coordinator.refreshSubscriptionSchedules(onlyIfMissing: onlyIfMissing)
        case .addFeedSubscription(let url, let title, let keywords, let unwantedKeywords, let backfill):
            try coordinator.addFeedSubscription(
                url: url,
                title: title,
                keywords: keywords,
                unwantedKeywords: unwantedKeywords,
                backfill: backfill ?? .newOnly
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
        case .setEpisodeLedgerState(let imdbID, let season, let episode, let state):
            try coordinator.setEpisodeLedgerState(
                imdbID: imdbID,
                season: season,
                episode: episode,
                state: state
            )
        case .createTheaterShare(let filePath, let libraryItemID, let season, let episode, let title, let expiresAfterDays, let maxFullViews, let maxUniqueViewers, let allowDownload):
            let defaults = coordinator.state.settings.defaultTheaterOptions
            let options = TheaterCreateOptions(
                expiresAfterDays: expiresAfterDays ?? defaults.expiresAfterDays,
                maxFullViews: maxFullViews ?? defaults.maxFullViews,
                maxUniqueViewers: maxUniqueViewers ?? defaults.maxUniqueViewers,
                allowDownload: allowDownload ?? defaults.allowDownload
            )
            let share: TheaterShare
            if let libraryItemID, !libraryItemID.isEmpty {
                guard let item = coordinator.state.libraryItems.first(where: { $0.id == libraryItemID }) else {
                    throw CargoRemoteControlError.targetNotFound("library item \(libraryItemID)")
                }
                share = try coordinator.createTheaterShare(forLibraryItem: item, season: season, episode: episode, title: title, options: options)
            } else if let filePath, !filePath.isEmpty {
                share = try coordinator.createTheaterShare(
                    fileURL: URL(fileURLWithPath: filePath),
                    title: title,
                    options: options
                )
            } else {
                throw CargoRemoteControlError.targetNotFound("file path or library item id")
            }
            if coordinator.theaterExposureStatus?.funnelActive != true {
                await coordinator.refreshTheaterExposureStatus()
            }
            if let url = URL(string: coordinator.theaterURLString(for: share)) {
                createdTheaterLink = CargoRemoteTheaterLink(title: share.title, url: url)
            }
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
        case .refreshTheaterExposure:
            await coordinator.refreshTheaterExposureStatus()
        }
        var response = snapshot(clientID: clientID)
        response.createdTheaterLink = createdTheaterLink
        return response
    }
}

extension CargoRemoteController: CargoRemotePlaybackProviding {
    func playbackTarget(itemID: String, season: Int?, episode: Int?, audience: CargoAudienceID) throws -> CargoRemotePlaybackTarget {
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
        case .movie:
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
            title: season.flatMap { season in
                episode.map { episode in
                    "\(item.displayTitle) · \(String(format: "S%02dE%02d", season, episode))"
                }
            } ?? item.displayTitle,
            fileURL: fileURL,
            scopeRoot: root,
            didStartSecurityScope: startedScope,
            audience: audience
        )
    }

    func persistPlaybackProgress(
        _ update: CargoRemotePlaybackProgressUpdate,
        for session: CargoPlaybackSessionRecord
    ) throws -> CargoRemotePlaybackProgressUpdateResult {
        guard update.playbackSessionID == session.id,
              let item = coordinator.state.libraryItems.first(where: { $0.id == session.libraryItemID }),
              (item.kind == .movie && session.season == nil && session.episode == nil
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
        let endMark = 0.9
        let wasPastEnd = duration.map { total in
            (nextState.playbackProgress[session.progressID]?.positionSeconds ?? 0) >= total * endMark
        } ?? false
        let isPastEnd = update.completed || duration.map { position >= $0 * endMark } == true
        if isPastEnd, !wasPastEnd, let meta = nextState.metadata[item.id],
           let mediaType = CargoIMDbLiteMediaType(rawValue: meta.mediaType.rawValue) {
            let title = CargoPersonalTitle(
                mediaType: mediaType, tmdbID: meta.tmdbID, imdbID: meta.imdbID, title: item.title, year: item.year,
                posterURL: meta.posterURL?.absoluteString
            )
            let episode = session.season.flatMap { season in
                session.episode.map { CargoPersonalEpisode(season: season, episode: $0) }
            }
            if !nextState.personalCatalog.hasWatched(title, episode: episode, by: session.audience) {
                // A title Cargo cannot identify must not stop the progress save.
                // Only the audience of the session watched it.
                try? CargoCoordinator.apply(
                    .setWatched(title: title, episode: episode, watched: true, requestID: UUID(), audience: session.audience),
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
                updatedAt: Date(),
                audience: session.audience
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
        coordinator.state = nextState
        return CargoRemotePlaybackProgressUpdateResult(accepted: true, progress: progress)
    }
}
