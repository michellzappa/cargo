
import CargoRemoteKit
import Foundation

/// The Mac uses the wire enums. Their words come from the status registry (`CargoStatusRegistry.swift`).
typealias RemoteTransferStatus = CargoRemoteTransferStatus
typealias LocalSyncStatus = CargoRemoteLocalSyncStatus

enum RemoteFileType: String, Codable, Sendable {
    case folder
    case video
    case audio
    case image
    case pdf
    case archive
    case other
    case unknown

    var displayName: String {
        switch self {
        case .folder: "Folder"
        case .video: "Video"
        case .audio: "Audio"
        case .image: "Image"
        case .archive: "Archive"
        case .pdf: "PDF"
        case .other: "File"
        case .unknown: "Unknown"
        }
    }
}

struct RemoteTransfer: Codable, Identifiable, Sendable {
    let id: Int
    var name: String
    /// Optional poster resolved by the resident for client displays.
    var posterURL: String? = nil
    var status: RemoteTransferStatus
    var progress: Double
    var sizeBytes: Int64
    var updatedAt: Date
    var createdAt: Date? = nil
    /// The file or folder the transfer saved, as Put.io reports it.
    var fileID: Int? = nil
    /// False once that file or folder is gone from Put.io.
    var userFileExists: Bool? = nil
    var peersConnected: Int? = nil
    var downloadSpeed: Int64? = nil
    var errorMessage: String? = nil
    /// Set by the resident when the transfer looks stuck or failed.
    var problem: String? = nil
}

struct RemoteFile: Codable, Identifiable, Sendable {
    let id: Int
    var name: String
    var path: String? = nil
    /// Optional poster resolved by the resident for media rows.
    var posterURL: String? = nil
    var type: RemoteFileType
    var parentID: Int
    var sizeBytes: Int64
    var createdAt: Date
    /// Put.io's CRC32 of the content, lowercase hex. Nil for folders.
    var crc32: String? = nil

    var isFolder: Bool {
        type == .folder
    }

    var isArchive: Bool {
        type == .archive
    }

    var isMediaFile: Bool {
        type == .video
    }

    var displayPath: String {
        path ?? name
    }
}

struct IMDbWatchlistItem: Codable, Identifiable, Sendable, Equatable {
    let id: String
    var title: String
    var year: Int?
    var titleType: String?
    var addedAt: Date? = nil

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case year
        case titleType
        case addedAt
    }

    init(
        id: String,
        title: String,
        year: Int? = nil,
        titleType: String? = nil,
        addedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.year = year
        self.titleType = titleType
        self.addedAt = addedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        titleType = try container.decodeIfPresent(String.self, forKey: .titleType)
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt)
    }
}

struct CargoWatchlistAcquisition: Codable, Sendable {
    let imdbID: String
    let releaseTitle: String
    let requestedAt: Date
    var transferID: Int?
    var hasSeenTransfer = false
    var fileIDs: Set<Int> = []
}

/// A client-owned watchlist. Unlike the resident IMDb watchlist, this list is
/// display-only: it never drives the resident's automatic download cycle.
struct CargoClientWatchlist: Codable, Sendable, Equatable {
    var url: String
    var items: [IMDbWatchlistItem]
    var lastUpdated: Date?
    var status: String

    init(
        url: String = "",
        items: [IMDbWatchlistItem] = [],
        lastUpdated: Date? = nil,
        status: String = "Not synced yet"
    ) {
        self.url = url
        self.items = items
        self.lastUpdated = lastUpdated
        self.status = status
    }
}

struct LocalSyncJob: Codable, Identifiable, Sendable {
    let id: UUID
    var remoteFileID: Int
    var name: String
    var status: LocalSyncStatus
    var progress: Double
    var destination: String?
    var errorMessage: String?
    /// Optional poster resolved by the resident for media rows.
    var posterURL: String? = nil
    var updatedAt: Date
    /// Download attempts so far; interrupted downloads re-queue themselves
    /// (resuming from the `.part` file) until this hits the cap.
    var attempts: Int = 0

    private enum CodingKeys: String, CodingKey {
        case id, remoteFileID, name, status, progress, destination, errorMessage, posterURL, updatedAt, attempts
    }

    init(id: UUID, remoteFileID: Int, name: String, status: LocalSyncStatus, progress: Double,
         destination: String?, errorMessage: String?, posterURL: String? = nil, updatedAt: Date, attempts: Int = 0) {
        self.id = id
        self.remoteFileID = remoteFileID
        self.name = name
        self.status = status
        self.progress = progress
        self.destination = destination
        self.errorMessage = errorMessage
        self.posterURL = posterURL
        self.updatedAt = updatedAt
        self.attempts = attempts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        remoteFileID = try c.decode(Int.self, forKey: .remoteFileID)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decode(LocalSyncStatus.self, forKey: .status)
        progress = try c.decode(Double.self, forKey: .progress)
        destination = try c.decodeIfPresent(String.self, forKey: .destination)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        posterURL = try c.decodeIfPresent(String.self, forKey: .posterURL)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
    }
}

enum CargoHistoryKind: String, Codable, Sendable {
    case info
    case success
    case warning
    case failure
}

struct CargoHistoryEntry: Codable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let kind: CargoHistoryKind
    let title: String
    let detail: String
}

enum CargoRemoteNetworkScope: String, Codable, CaseIterable, Equatable, Sendable {
    case localhost
    case localNetwork
    /// No remote client gets an answer. The resident still listens on loopback for `cargoctl` and
    /// this Mac's own player, and answers only the local CLI token there.
    case off

    var displayName: String {
        switch self {
        case .localhost:
            "This Mac only"
        case .localNetwork:
            "Local network"
        case .off:
            "Off"
        }
    }

    var detail: String {
        switch self {
        case .localhost:
            "Loopback only"
        case .localNetwork:
            "All local IPv4 interfaces"
        case .off:
            "No remote device. This Mac only"
        }
    }

    /// False when paired devices, the shared token and the public routes get no answer.
    var acceptsRemoteClients: Bool { self != .off }

    var bindHost: String {
        switch self {
        case .localhost, .off:
            "127.0.0.1"
        case .localNetwork:
            "0.0.0.0"
        }
    }
}

enum CargoStartPage: String, Codable, CaseIterable, Equatable, Sendable {
    case discover
    case watchlist
    case library
    case subscriptions
    case transfers
    case inbox
    case files
    case theater
    case history

    /// An unknown stored value (the removed "chill" page, or a newer app's page) opens Discover.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .discover
    }

    var displayName: String {
        switch self {
        case .discover: "Discover"
        case .watchlist: "Watchlist"
        case .library: "Library"
        case .subscriptions: "Following"
        case .transfers: "Transfers"
        case .inbox: "Inbox"
        case .files: "Files"
        case .theater: "Theater"
        case .history: "History"
        }
    }
}

struct CargoSettings: Codable, Equatable, Sendable {
    var libraryRootBookmark: Data?
    var libraryRootPath: String?
    var stagingDirectoryName: String
    var moviesDirectoryName: String
    var tvShowsDirectoryName: String
    /// Special-interest library folders beside Movies and TV Shows.
    var shelves: [CargoShelf]
    /// True once the one-time migration that adds the YouTube shelf has run. A person who deletes the
    /// shelf keeps it deleted.
    var youtubeShelfMigrated: Bool = true
    var automaticSyncEnabled: Bool
    var automaticOrganizationEnabled: Bool
    var notificationsEnabled: Bool
    var launchAtLoginEnabled: Bool
    var automaticRemoteCleanupEnabled: Bool
    var automaticInboxCleanupEnabled: Bool
    /// Ask Put.io to unpack archives it finds (rar'd releases) so the video inside shows up.
    var automaticExtractEnabled: Bool
    /// `transfers/clean` after each cycle: finished transfers stop piling up on Put.io.
    var automaticTransferCleanEnabled: Bool
    /// Subtitles after organizing: Put.io's own first, then OpenSubtitles (EasySubsKit).
    var automaticSubtitlesEnabled: Bool
    var subtitleLanguage: String
    /// Skip sponsor segments (SponsorBlock) in YouTube playback. On by default (#308).
    var youtubeSkipSponsors: Bool = true
    /// Optional extra YouTube trending category IDs (`27` Education, `25` News and Politics).
    var youtubeTrendingCategories: [String] = []
    var openSubtitlesUsername: String
    var openSubtitlesAPIKey: String
    var imdbWatchlistURL: String
    /// How often the background cycle polls Put.io and the watchlist.
    var refreshIntervalMinutes: Int
    /// Scope of the resident HTTP API. Loopback is the safe default.
    var remoteNetworkScope: CargoRemoteNetworkScope
    /// Whether this installation should also connect to a resident Cargo.
    var remoteClientEnabled: Bool
    /// URL of the resident Cargo API; its token lives in Keychain.
    var remoteServerURL: String
    /// The first dashboard page shown when the main window opens.
    var startPage: CargoStartPage
    /// Global quality profile for automatic episode downloads.
    var qualityProfile: QualityProfile
    /// Hardware-matched quality profile for release scoring and quiet upgrades (cargo#103).
    var hardwareQualityProfile: CargoHardwareQualityProfile = .appleTV4K
    /// Whether the isolated Theater streaming server runs on this Mac.
    var theaterEnabled: Bool
    /// Dedicated port for Theater screening links (isolated from the Control API).
    var theaterPort: Int
    /// Listen on all interfaces instead of loopback (leave off when using Tailscale Funnel or a local reverse proxy).
    var theaterBindAllInterfaces: Bool
    /// Use Tailscale Funnel HTTPS links when no custom public base URL is set.
    var theaterUseTailscaleFunnel: Bool
    /// Optional custom public base URL (for example https://watch.example.com) that overrides Funnel.
    var theaterPublicBaseURL: String
    /// Default link expiry in days (0 means no time expiry).
    var theaterDefaultExpiryDays: Int
    /// Default maximum full views per link (0 means unlimited).
    var theaterDefaultMaxViews: Int
    /// Default unique viewer cap per link to stop link leaks (0 means unlimited).
    var theaterDefaultMaxUniqueViewers: Int
    /// Whether new Theater links allow downloading the file by default.
    var theaterDefaultAllowDownload: Bool
    /// Moves watched titles to the Trash after a wait. Off by default.
    var libraryCleanup: CargoCleanupSettings
    /// True once the one-time migration that turned off automatic watched clean-up has run.
    var libraryCleanupOffMigrated: Bool = true

    static let refreshIntervalChoices = [1, 5, 10, 30]

    init(
        libraryRootBookmark: Data? = nil,
        libraryRootPath: String? = nil,
        stagingDirectoryName: String = "_Inbox",
        moviesDirectoryName: String = "Movies",
        tvShowsDirectoryName: String = "TV Shows",
        shelves: [CargoShelf] = CargoShelf.defaults,
        automaticSyncEnabled: Bool = true,
        automaticOrganizationEnabled: Bool = true,
        notificationsEnabled: Bool = true,
        launchAtLoginEnabled: Bool = true,
        automaticRemoteCleanupEnabled: Bool = true,
        automaticInboxCleanupEnabled: Bool = true,
        automaticExtractEnabled: Bool = true,
        automaticTransferCleanEnabled: Bool = false,
        automaticSubtitlesEnabled: Bool = true,
        subtitleLanguage: String = "en",
        openSubtitlesUsername: String = "",
        openSubtitlesAPIKey: String = "",
        imdbWatchlistURL: String = "",
        refreshIntervalMinutes: Int = 1,
        remoteNetworkScope: CargoRemoteNetworkScope = .localhost,
        remoteClientEnabled: Bool = false,
        remoteServerURL: String = "",
        startPage: CargoStartPage = .transfers,
        qualityProfile: QualityProfile = .default,
        theaterEnabled: Bool = true,
        theaterPort: Int = TheaterHTTPServer.Configuration.defaultPort,
        theaterBindAllInterfaces: Bool = false,
        theaterUseTailscaleFunnel: Bool = true,
        theaterPublicBaseURL: String = "",
        theaterDefaultExpiryDays: Int = 30,
        theaterDefaultMaxViews: Int = 10,
        theaterDefaultMaxUniqueViewers: Int = 5,
        theaterDefaultAllowDownload: Bool = true,
        libraryCleanup: CargoCleanupSettings = CargoCleanupSettings()
    ) {
        self.libraryCleanup = libraryCleanup
        self.libraryRootBookmark = libraryRootBookmark
        self.libraryRootPath = libraryRootPath
        self.stagingDirectoryName = stagingDirectoryName
        self.moviesDirectoryName = moviesDirectoryName
        self.tvShowsDirectoryName = tvShowsDirectoryName
        self.shelves = shelves
        self.automaticSyncEnabled = automaticSyncEnabled
        self.automaticOrganizationEnabled = automaticOrganizationEnabled
        self.notificationsEnabled = notificationsEnabled
        self.launchAtLoginEnabled = launchAtLoginEnabled
        self.automaticRemoteCleanupEnabled = automaticRemoteCleanupEnabled
        self.automaticInboxCleanupEnabled = automaticInboxCleanupEnabled
        self.automaticExtractEnabled = automaticExtractEnabled
        self.automaticTransferCleanEnabled = automaticTransferCleanEnabled
        self.automaticSubtitlesEnabled = automaticSubtitlesEnabled
        self.subtitleLanguage = subtitleLanguage
        self.openSubtitlesUsername = openSubtitlesUsername
        self.openSubtitlesAPIKey = openSubtitlesAPIKey
        self.imdbWatchlistURL = imdbWatchlistURL
        self.refreshIntervalMinutes = refreshIntervalMinutes
        self.remoteNetworkScope = remoteNetworkScope
        self.remoteClientEnabled = remoteClientEnabled
        self.remoteServerURL = remoteServerURL
        self.startPage = startPage
        self.qualityProfile = qualityProfile
        self.theaterEnabled = theaterEnabled
        self.theaterPort = theaterPort
        self.theaterBindAllInterfaces = theaterBindAllInterfaces
        self.theaterUseTailscaleFunnel = theaterUseTailscaleFunnel
        self.theaterPublicBaseURL = theaterPublicBaseURL
        self.theaterDefaultExpiryDays = theaterDefaultExpiryDays
        self.theaterDefaultMaxViews = theaterDefaultMaxViews
        self.theaterDefaultMaxUniqueViewers = theaterDefaultMaxUniqueViewers
        self.theaterDefaultAllowDownload = theaterDefaultAllowDownload
    }

    private enum CodingKeys: String, CodingKey {
        case libraryRootBookmark
        case libraryRootPath
        case stagingDirectoryName
        case moviesDirectoryName
        case tvShowsDirectoryName
        case shelves
        case youtubeShelfMigrated
        case automaticSyncEnabled
        case automaticOrganizationEnabled
        case notificationsEnabled
        case launchAtLoginEnabled
        case automaticRemoteCleanupEnabled
        case automaticInboxCleanupEnabled
        case automaticExtractEnabled
        case automaticTransferCleanEnabled
        case automaticSubtitlesEnabled
        case subtitleLanguage
        case youtubeSkipSponsors
        case youtubeTrendingCategories
        case openSubtitlesUsername
        case openSubtitlesAPIKey
        case imdbWatchlistURL
        case refreshIntervalMinutes
        case remoteNetworkScope
        case remoteClientEnabled
        case remoteServerURL
        case startPage
        case qualityProfile
        case hardwareQualityProfile
        case theaterEnabled
        case theaterPort
        case theaterBindAllInterfaces
        case theaterUseTailscaleFunnel
        case theaterPublicBaseURL
        case theaterDefaultExpiryDays
        case theaterDefaultMaxViews
        case theaterDefaultMaxUniqueViewers
        case theaterDefaultAllowDownload
        case libraryCleanup
        case libraryCleanupOffMigrated
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        libraryRootBookmark = try container.decodeIfPresent(Data.self, forKey: .libraryRootBookmark)
        libraryRootPath = try container.decodeIfPresent(String.self, forKey: .libraryRootPath)
        stagingDirectoryName = try container.decodeIfPresent(String.self, forKey: .stagingDirectoryName) ?? "_Inbox"
        moviesDirectoryName = try container.decodeIfPresent(String.self, forKey: .moviesDirectoryName) ?? "Movies"
        tvShowsDirectoryName = try container.decodeIfPresent(String.self, forKey: .tvShowsDirectoryName) ?? "TV Shows"
        if let stored = try container.decodeIfPresent([CargoShelf].self, forKey: .shelves) {
            shelves = CargoShelf.addingYouTubeShelf(
                to: stored,
                reservedFolders: [stagingDirectoryName, moviesDirectoryName, tvShowsDirectoryName],
                alreadyDone: try container.decodeIfPresent(Bool.self, forKey: .youtubeShelfMigrated) ?? false
            ).shelves
        } else {
            shelves = CargoShelf.defaults
        }
        youtubeShelfMigrated = true
        automaticSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticSyncEnabled) ?? true
        automaticOrganizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticOrganizationEnabled) ?? true
        notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        launchAtLoginEnabled = try container.decodeIfPresent(Bool.self, forKey: .launchAtLoginEnabled) ?? true
        automaticRemoteCleanupEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticRemoteCleanupEnabled) ?? true
        automaticInboxCleanupEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticInboxCleanupEnabled) ?? true
        automaticExtractEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticExtractEnabled) ?? true
        automaticTransferCleanEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticTransferCleanEnabled) ?? false
        automaticSubtitlesEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticSubtitlesEnabled) ?? true
        subtitleLanguage = try container.decodeIfPresent(String.self, forKey: .subtitleLanguage) ?? "en"
        youtubeSkipSponsors = try container.decodeIfPresent(Bool.self, forKey: .youtubeSkipSponsors) ?? true
        youtubeTrendingCategories = try container.decodeIfPresent([String].self, forKey: .youtubeTrendingCategories) ?? []
        openSubtitlesUsername = try container.decodeIfPresent(String.self, forKey: .openSubtitlesUsername) ?? ""
        openSubtitlesAPIKey = try container.decodeIfPresent(String.self, forKey: .openSubtitlesAPIKey) ?? ""
        imdbWatchlistURL = try container.decodeIfPresent(String.self, forKey: .imdbWatchlistURL)
            ?? ""
        refreshIntervalMinutes = try container.decodeIfPresent(Int.self, forKey: .refreshIntervalMinutes) ?? 1
        remoteNetworkScope = try container.decodeIfPresent(CargoRemoteNetworkScope.self, forKey: .remoteNetworkScope)
            ?? .localhost
        remoteClientEnabled = try container.decodeIfPresent(Bool.self, forKey: .remoteClientEnabled) ?? false
        remoteServerURL = try container.decodeIfPresent(String.self, forKey: .remoteServerURL) ?? ""
        startPage = try container.decodeIfPresent(CargoStartPage.self, forKey: .startPage) ?? .transfers
        qualityProfile = try container.decodeIfPresent(QualityProfile.self, forKey: .qualityProfile) ?? .default
        hardwareQualityProfile = try container.decodeIfPresent(CargoHardwareQualityProfile.self, forKey: .hardwareQualityProfile) ?? .appleTV4K
        theaterEnabled = try container.decodeIfPresent(Bool.self, forKey: .theaterEnabled) ?? true
        theaterPort = try container.decodeIfPresent(Int.self, forKey: .theaterPort) ?? TheaterHTTPServer.Configuration.defaultPort
        theaterBindAllInterfaces = try container.decodeIfPresent(Bool.self, forKey: .theaterBindAllInterfaces) ?? false
        theaterUseTailscaleFunnel = try container.decodeIfPresent(Bool.self, forKey: .theaterUseTailscaleFunnel) ?? true
        theaterPublicBaseURL = try container.decodeIfPresent(String.self, forKey: .theaterPublicBaseURL) ?? ""
        theaterDefaultExpiryDays = try container.decodeIfPresent(Int.self, forKey: .theaterDefaultExpiryDays) ?? 30
        theaterDefaultMaxViews = try container.decodeIfPresent(Int.self, forKey: .theaterDefaultMaxViews) ?? 10
        theaterDefaultMaxUniqueViewers = try container.decodeIfPresent(Int.self, forKey: .theaterDefaultMaxUniqueViewers) ?? 5
        theaterDefaultAllowDownload = try container.decodeIfPresent(Bool.self, forKey: .theaterDefaultAllowDownload) ?? true
        let storedCleanup = try container.decodeIfPresent(CargoCleanupSettings.self, forKey: .libraryCleanup) ?? CargoCleanupSettings()
        let cleanupOffDone = try container.decodeIfPresent(Bool.self, forKey: .libraryCleanupOffMigrated) ?? false
        if cleanupOffDone {
            libraryCleanup = storedCleanup
        } else {
            libraryCleanup = CargoCleanupSettings(enabled: false, waitDays: storedCleanup.waitDays, cleanupActiveSince: nil)
        }
        libraryCleanupOffMigrated = true
    }

    var defaultTheaterOptions: TheaterCreateOptions {
        TheaterCreateOptions(
            expiresAfterDays: theaterDefaultExpiryDays > 0 ? theaterDefaultExpiryDays : nil,
            maxFullViews: theaterDefaultMaxViews > 0 ? theaterDefaultMaxViews : nil,
            maxUniqueViewers: theaterDefaultMaxUniqueViewers > 0 ? theaterDefaultMaxUniqueViewers : nil,
            allowDownload: theaterDefaultAllowDownload
        )
    }

    static let `default` = CargoSettings()

    var hasLibraryRoot: Bool {
        libraryRootBookmark != nil || libraryRootPath != nil
    }
}

struct CargoState: Codable, Sendable {
    var transfers: [RemoteTransfer]
    var remoteFiles: [RemoteFile]
    var remoteMediaFiles: [RemoteFile]
    var remoteFolders: [RemoteFile]
    var localJobs: [LocalSyncJob]
    /// The YouTube download jobs, newest first. Finished and failed jobs stay as history. A job that was
    /// running when Cargo quit becomes failed at the next start.
    var youtubeJobs: [CargoDownloadJob] = []
    /// The followed YouTube channels (#248) and the ledger of videos each one already queued.
    var youtubeFollows: [CargoYouTubeFollow] = []
    var history: [CargoHistoryEntry]
    var seenRemoteMediaFileIDs: [Int]
    var remoteMediaBaselineEstablished: Bool
    var imdbWatchlistItems: [IMDbWatchlistItem]
    var imdbWatchlistLastUpdated: Date?
    /// Editable bookmarks owned by Cargo. Imported IMDb lists retain their own scope.
    var imdbLiteBookmarks: [CargoIMDbLiteBookmark]
    var personalCatalog: CargoPersonalCatalog
    /// The streaming services mz pays for, as plain JSON with stable TMDB provider IDs.
    var myServices: [CargoMyService] = []
    /// Saved Discover views pinned or recalled across surfaces.
    var savedDiscoverViews: [CargoSavedDiscoverView] = []
    /// User-added TMDB TV networks beyond the default list.
    var customTVNetworks: [CargoTVNetwork] = []
    /// Followed web list sources that re-import on a schedule (cargo#114).
    var followedListSources: [CargoFollowedListSource] = []
    /// Used bytes of the library volume, one sample per day, newest last. Capped at 180 days.
    var diskHistory: [CargoDiskSample] = []
    /// True while a disk warning is out. It stops a second notification until the warning clears.
    var diskWarningActive: Bool = false
    /// When the clean-up rule last ran. The rule runs once a day, and after a library scan that changed the library.
    var lastCleanupRunAt: Date?
    /// When the last Leaving Soon notice went out. At most one notice a day.
    var lastLeavingNoticeAt: Date?
    /// The library items the notices named, so a title is named once.
    var leavingNoticeIDs: [String] = []
    /// The file health probe of each library video file, by path relative to the library root (#104).
    /// An entry is valid while the file keeps its size and modification time.
    var fileHealth: [String: CargoFileHealthEntry] = [:]
    /// What TMDB says about each library title, by library item ID: original language and runtimes.
    var healthReferences: [String: CargoFileHealthReference] = [:]
    /// The digital release of each Watchlist movie, by typed TMDB key (#108). The daily check fills it.
    var watchlistReleases: [String: CargoMovieRelease] = [:]
    /// When the daily Watchlist release check last ran.
    var lastWatchlistReleaseCheckAt: Date?
    var libraryTrashQueue: [CargoQueuedLibraryTrash]
    /// Watchlists owned by connected clients, keyed by stable client UUID.
    /// These lists are display-only and never enter the resident automation.
    var clientWatchlists: [String: CargoClientWatchlist]
    var watchlistAcquisitions: [UUID: CargoWatchlistAcquisition] = [:]
    var deletedRemoteFileIDs: [Int]
    var deletedRemoteFolderIDs: [Int]
    /// Archives seen in Put.io (rar'd releases) and the ones we asked it to unpack.
    var remoteArchiveFiles: [RemoteFile]
    var requestedExtractionFileIDs: [Int]
    /// Last `events/list` id we processed; only newer events count.
    var lastPutIOEventID: Int?
    /// The SSD, as last scanned; and TMDB metadata keyed by library item id or IMDb id.
    var libraryItems: [LibraryItem]
    var metadata: [String: TMDBMetadata]
    /// Lookups TMDB had nothing for, and when; retried after a week, not every cycle.
    var metadataMisses: [String: Date]
    /// Fix Match picks, keyed by library item ID (#496). An item with a pick never runs the title search.
    var metadataOverrides: [String: CargoMetadataOverride] = [:]
    /// What the transfer and file checks already know, so each problem warns
    /// once: `transfer:ID` warned, `video:ID` transfer seen holding video,
    /// `leftover:ID` Put.io copy kept. Keys drop out when the ID is gone.
    var noticeKeys: [String]
    /// The newest season Cargo has seen for each followed series (TMDB ID as text), so a new season gets
    /// one notice (#408). In `CargoSeasonNotice`.
    var seasonNoticeSeen: [String: Int] = [:]
    /// Followed series and RSS/Atom feeds owned by Cargo.
    var subscriptions: [Subscription]
    /// Shared episode ledger across all subscription sources.
    var episodeLedger: [EpisodeLedgerEntry]
    /// Private expiring Theater screening links owned by this Mac.
    var theaterShares: [TheaterShare]
    /// Movie and episode positions keyed by their stable playback IDs.
    var playbackProgress: [String: CargoRemotePlaybackProgress]
    /// tvOS screens that registered with the resident, and the Apple TV that wakes each.
    var knownScreens: [CargoKnownScreen] = []
    /// Paired devices with the SHA-256 of each device token, never the token.
    var pairedDevices = CargoPairedDevicesState()
    /// cargo.ext.v1 extensions on this resident. Their tokens live in the Keychain, never here.
    var registeredExtensions: [CargoRegisteredExtension] = []
    var settings: CargoSettings
    var lastUpdated: Date

    init(
        transfers: [RemoteTransfer],
        remoteFiles: [RemoteFile] = [],
        remoteMediaFiles: [RemoteFile] = [],
        remoteFolders: [RemoteFile] = [],
        localJobs: [LocalSyncJob],
        history: [CargoHistoryEntry] = [],
        seenRemoteMediaFileIDs: [Int] = [],
        remoteMediaBaselineEstablished: Bool = false,
        imdbWatchlistItems: [IMDbWatchlistItem] = [],
        imdbWatchlistLastUpdated: Date? = nil,
        imdbLiteBookmarks: [CargoIMDbLiteBookmark] = [],
        personalCatalog: CargoPersonalCatalog = .init(),
        libraryTrashQueue: [CargoQueuedLibraryTrash] = [],
        clientWatchlists: [String: CargoClientWatchlist] = [:],
        deletedRemoteFileIDs: [Int] = [],
        deletedRemoteFolderIDs: [Int] = [],
        remoteArchiveFiles: [RemoteFile] = [],
        requestedExtractionFileIDs: [Int] = [],
        lastPutIOEventID: Int? = nil,
        libraryItems: [LibraryItem] = [],
        metadata: [String: TMDBMetadata] = [:],
        metadataMisses: [String: Date] = [:],
        noticeKeys: [String] = [],
        subscriptions: [Subscription] = [],
        episodeLedger: [EpisodeLedgerEntry] = [],
        theaterShares: [TheaterShare] = [],
        playbackProgress: [String: CargoRemotePlaybackProgress] = [:],
        knownScreens: [CargoKnownScreen] = [],
        settings: CargoSettings = .default,
        lastUpdated: Date
    ) {
        self.transfers = transfers
        self.remoteFiles = remoteFiles
        self.remoteMediaFiles = remoteMediaFiles
        self.remoteFolders = remoteFolders
        self.localJobs = localJobs
        self.history = history
        self.seenRemoteMediaFileIDs = seenRemoteMediaFileIDs
        self.remoteMediaBaselineEstablished = remoteMediaBaselineEstablished
        self.imdbWatchlistItems = imdbWatchlistItems
        self.imdbWatchlistLastUpdated = imdbWatchlistLastUpdated
        self.imdbLiteBookmarks = imdbLiteBookmarks
        self.personalCatalog = personalCatalog
        self.libraryTrashQueue = libraryTrashQueue
        self.clientWatchlists = clientWatchlists
        self.deletedRemoteFileIDs = deletedRemoteFileIDs
        self.deletedRemoteFolderIDs = deletedRemoteFolderIDs
        self.remoteArchiveFiles = remoteArchiveFiles
        self.requestedExtractionFileIDs = requestedExtractionFileIDs
        self.lastPutIOEventID = lastPutIOEventID
        self.libraryItems = libraryItems
        self.metadata = metadata
        self.metadataMisses = metadataMisses
        self.noticeKeys = noticeKeys
        self.subscriptions = subscriptions
        self.episodeLedger = episodeLedger
        self.theaterShares = theaterShares
        self.playbackProgress = playbackProgress
        self.knownScreens = knownScreens
        self.settings = settings
        self.lastUpdated = lastUpdated
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        transfers = try container.decode([RemoteTransfer].self, forKey: .transfers)
        remoteFiles = try container.decodeIfPresent([RemoteFile].self, forKey: .remoteFiles) ?? []
        remoteMediaFiles = try container.decodeIfPresent([RemoteFile].self, forKey: .remoteMediaFiles) ?? []
        remoteFolders = try container.decodeIfPresent([RemoteFile].self, forKey: .remoteFolders) ?? []
        localJobs = try container.decode([LocalSyncJob].self, forKey: .localJobs)
        youtubeJobs = try container.decodeIfPresent([CargoDownloadJob].self, forKey: .youtubeJobs) ?? []
        youtubeFollows = try container.decodeIfPresent([CargoYouTubeFollow].self, forKey: .youtubeFollows) ?? []
        history = try container.decodeIfPresent([CargoHistoryEntry].self, forKey: .history) ?? []
        seenRemoteMediaFileIDs = try container.decodeIfPresent([Int].self, forKey: .seenRemoteMediaFileIDs) ?? []
        let currentBaseline = try container.decodeIfPresent(Bool.self, forKey: .remoteMediaBaselineEstablished)
        let legacyBaseline = try legacyContainer.decodeIfPresent(Bool.self, forKey: .backgroundBaselineEstablished)
        remoteMediaBaselineEstablished = currentBaseline ?? legacyBaseline ?? false
        imdbWatchlistItems = try container.decodeIfPresent([IMDbWatchlistItem].self, forKey: .imdbWatchlistItems) ?? []
        imdbWatchlistLastUpdated = try container.decodeIfPresent(Date.self, forKey: .imdbWatchlistLastUpdated)
        imdbLiteBookmarks = try container.decodeIfPresent([CargoIMDbLiteBookmark].self, forKey: .imdbLiteBookmarks) ?? []
        personalCatalog = try container.decodeIfPresent(CargoPersonalCatalog.self, forKey: .personalCatalog) ?? .init()
        myServices = try container.decodeIfPresent([CargoMyService].self, forKey: .myServices) ?? []
        savedDiscoverViews = try container.decodeIfPresent([CargoSavedDiscoverView].self, forKey: .savedDiscoverViews) ?? []
        customTVNetworks = try container.decodeIfPresent([CargoTVNetwork].self, forKey: .customTVNetworks) ?? []
        followedListSources = try container.decodeIfPresent([CargoFollowedListSource].self, forKey: .followedListSources) ?? []
        diskHistory = try container.decodeIfPresent([CargoDiskSample].self, forKey: .diskHistory) ?? []
        diskWarningActive = try container.decodeIfPresent(Bool.self, forKey: .diskWarningActive) ?? false
        lastCleanupRunAt = try container.decodeIfPresent(Date.self, forKey: .lastCleanupRunAt)
        lastLeavingNoticeAt = try container.decodeIfPresent(Date.self, forKey: .lastLeavingNoticeAt)
        leavingNoticeIDs = try container.decodeIfPresent([String].self, forKey: .leavingNoticeIDs) ?? []
        fileHealth = try container.decodeIfPresent([String: CargoFileHealthEntry].self, forKey: .fileHealth) ?? [:]
        healthReferences = try container.decodeIfPresent([String: CargoFileHealthReference].self, forKey: .healthReferences) ?? [:]
        watchlistReleases = try container.decodeIfPresent([String: CargoMovieRelease].self, forKey: .watchlistReleases) ?? [:]
        lastWatchlistReleaseCheckAt = try container.decodeIfPresent(Date.self, forKey: .lastWatchlistReleaseCheckAt)
        libraryTrashQueue = try container.decodeIfPresent([CargoQueuedLibraryTrash].self, forKey: .libraryTrashQueue) ?? []
        clientWatchlists = try container.decodeIfPresent([String: CargoClientWatchlist].self, forKey: .clientWatchlists) ?? [:]
        watchlistAcquisitions = try container.decodeIfPresent([UUID: CargoWatchlistAcquisition].self, forKey: .watchlistAcquisitions) ?? [:]
        deletedRemoteFileIDs = try container.decodeIfPresent([Int].self, forKey: .deletedRemoteFileIDs) ?? []
        deletedRemoteFolderIDs = try container.decodeIfPresent([Int].self, forKey: .deletedRemoteFolderIDs) ?? []
        remoteArchiveFiles = try container.decodeIfPresent([RemoteFile].self, forKey: .remoteArchiveFiles) ?? []
        requestedExtractionFileIDs = try container.decodeIfPresent([Int].self, forKey: .requestedExtractionFileIDs) ?? []
        lastPutIOEventID = try container.decodeIfPresent(Int.self, forKey: .lastPutIOEventID)
        libraryItems = try container.decodeIfPresent([LibraryItem].self, forKey: .libraryItems) ?? []
        metadata = try container.decodeIfPresent([String: TMDBMetadata].self, forKey: .metadata) ?? [:]
        metadataMisses = try container.decodeIfPresent([String: Date].self, forKey: .metadataMisses) ?? [:]
        metadataOverrides = try container.decodeIfPresent(
            [String: CargoMetadataOverride].self, forKey: .metadataOverrides
        ) ?? [:]
        noticeKeys = try container.decodeIfPresent([String].self, forKey: .noticeKeys) ?? []
        seasonNoticeSeen = try container.decodeIfPresent([String: Int].self, forKey: .seasonNoticeSeen) ?? [:]
        subscriptions = try container.decodeIfPresent([Subscription].self, forKey: .subscriptions) ?? []
        episodeLedger = try container.decodeIfPresent([EpisodeLedgerEntry].self, forKey: .episodeLedger) ?? []
        theaterShares = try container.decodeIfPresent([TheaterShare].self, forKey: .theaterShares) ?? []
        playbackProgress = Self.singleViewerProgress(
            try container.decodeIfPresent([String: CargoRemotePlaybackProgress].self, forKey: .playbackProgress) ?? [:]
        )
        knownScreens = try container.decodeIfPresent([CargoKnownScreen].self, forKey: .knownScreens) ?? []
        pairedDevices = try container.decodeIfPresent(CargoPairedDevicesState.self, forKey: .pairedDevices) ?? .init()
        registeredExtensions = try container.decodeIfPresent([CargoRegisteredExtension].self, forKey: .registeredExtensions) ?? []
        settings = try container.decodeIfPresent(CargoSettings.self, forKey: .settings) ?? .default
        lastUpdated = try container.decode(Date.self, forKey: .lastUpdated)
    }

    /// Builds from 2026-12-03 saved a position for each audience under `<id>@<audience>`. Cargo now has one
    /// viewer. For each title or episode it keeps the most recent position of all its keys under the plain key,
    /// so a show watched together keeps its resume point.
    static func singleViewerProgress(_ stored: [String: CargoRemotePlaybackProgress]) -> [String: CargoRemotePlaybackProgress] {
        var result: [String: CargoRemotePlaybackProgress] = [:]
        for (key, progress) in stored {
            var plain = key
            if let range = key.range(of: #"@(me|partner)(\+(me|partner))*$"#, options: .regularExpression) {
                plain.removeSubrange(range)
            }
            if let current = result[plain], current.updatedAt >= progress.updatedAt { continue }
            result[plain] = progress
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case transfers
        case remoteFiles
        case remoteMediaFiles
        case remoteFolders
        case localJobs
        case youtubeJobs
        case youtubeFollows
        case history
        case seenRemoteMediaFileIDs
        case remoteMediaBaselineEstablished
        case imdbWatchlistItems
        case imdbWatchlistLastUpdated
        case imdbLiteBookmarks
        case personalCatalog
        case myServices
        case savedDiscoverViews
        case customTVNetworks
        case followedListSources
        case diskHistory
        case diskWarningActive
        case lastCleanupRunAt
        case lastLeavingNoticeAt
        case leavingNoticeIDs
        case fileHealth
        case healthReferences
        case watchlistReleases
        case lastWatchlistReleaseCheckAt
        case libraryTrashQueue
        case clientWatchlists
        case watchlistAcquisitions
        case deletedRemoteFileIDs
        case deletedRemoteFolderIDs
        case remoteArchiveFiles
        case requestedExtractionFileIDs
        case lastPutIOEventID
        case libraryItems
        case metadata
        case metadataMisses
        case metadataOverrides
        case noticeKeys
        case seasonNoticeSeen
        case subscriptions
        case episodeLedger
        case theaterShares
        case playbackProgress
        case knownScreens
        case pairedDevices
        case registeredExtensions
        case settings
        case lastUpdated
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case backgroundBaselineEstablished
    }

    static let empty = CargoState(
        transfers: [],
        remoteFiles: [],
        localJobs: [],
        lastUpdated: Date()
    )
}
