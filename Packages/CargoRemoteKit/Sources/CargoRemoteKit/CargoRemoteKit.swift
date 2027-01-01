import Foundation

// MARK: - Wire enums

public enum CargoRemoteTransferStatus: String, Codable, Sendable {
    case waiting
    case downloading
    case seeding
    case completed
    case failed
    case cancelled
    case unknown
}

public enum CargoRemoteLocalSyncStatus: String, Codable, Sendable {
    case queued
    case downloading
    case importing
    case completed
    case needsReview
    case failed
}

public enum CargoRemoteFileType: String, Codable, Sendable {
    case folder
    case video
    case audio
    case image
    case pdf
    case archive
    case other
    case unknown

    public var displayName: String {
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

public enum CargoRemoteMediaTitle {
    private static let mediaExtensions: Set<String> = [
        "avi", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "ts", "webm", "wmv",
        "ass", "srt", "ssa", "sub", "vtt", "rar", "zip", "torrent"
    ]

    public static func removingIndexerPrefix(from name: String) -> String {
        name.replacingOccurrences(of: #"(?i)^www\.[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}\s+-\s+"#,
                                  with: "", options: .regularExpression)
    }

    /// Put.io transfer labels use release names and do not always have a file extension.
    public static func releaseStem(_ value: String) -> String {
        let name = removingIndexerPrefix(from: URL(fileURLWithPath: value).lastPathComponent)
        let file = URL(fileURLWithPath: name)
        return mediaExtensions.contains(file.pathExtension.lowercased()) ? file.deletingPathExtension().lastPathComponent : name
    }

    /// Best-effort display title for a release filename. The resident also
    /// sends this value when it can resolve it; this fallback keeps older
    /// residents pleasant to use while they are being upgraded.
    public static func clean(_ value: String) -> String {
        var name = releaseStem(value)
        name = name.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: "(?i)[ ._-](2160p|1080p|720p|480p|4k|8k|bluray|blu-ray|bdrip|brrip|webrip|web[- ]dl|webdl|h\\.?264|h\\.?265|x264|x265|hevc|avc|aac|eac3|ac3|dts|hdr|remux|proper|repack|yts|eztv|ethel|timesuck)(?:$|[ ._\\[-]).*", with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return name.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}

public enum CargoRemoteLibraryKind: String, Codable, Sendable {
    case movie
    case show
    /// One downloaded YouTube video. It never has a TMDB or IMDb match.
    case video
}

public enum CargoRemoteHistoryKind: String, Codable, Sendable {
    case info
    case success
    case warning
    case failure
}

// MARK: - Presence and discovery

public struct CargoRemoteConnection: Codable, Equatable, Sendable {
    public let connected: Bool
    public let status: String

    public init(connected: Bool, status: String) {
        self.connected = connected
        self.status = status
    }
}

public struct CargoRemotePresenceRegistration: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let platform: String

    public init(id: UUID, name: String, platform: String) {
        self.id = id
        self.name = name
        self.platform = platform
    }
}

public struct CargoRemotePresenceHeartbeat: Codable, Equatable, Sendable {
    public let id: UUID

    public init(id: UUID) {
        self.id = id
    }
}

public struct CargoRemotePeer: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let platform: String
    public let connectedAt: Date
    public let lastSeenAt: Date

    public init(id: UUID, name: String, platform: String, connectedAt: Date, lastSeenAt: Date) {
        self.id = id
        self.name = name
        self.platform = platform
        self.connectedAt = connectedAt
        self.lastSeenAt = lastSeenAt
    }
}

/// A tvOS screen the resident remembers, online or not.
public struct CargoRemoteKnownScreen: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let lastSeenAt: Date

    public init(id: UUID, name: String, lastSeenAt: Date) {
        self.id = id
        self.name = name
        self.lastSeenAt = lastSeenAt
    }
}

public struct CargoRemotePresence: Codable, Equatable, Sendable {
    public let residentName: String
    public let revision: UInt64
    public let generatedAt: Date
    public let clients: [CargoRemotePeer]
    /// Screens the resident remembers, so a client can list the offline ones.
    /// Older residents omit it.
    public let knownScreens: [CargoRemoteKnownScreen]

    public init(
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        residentName = try c.decode(String.self, forKey: .residentName)
        revision = try c.decode(UInt64.self, forKey: .revision)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        clients = try c.decode([CargoRemotePeer].self, forKey: .clients)
        knownScreens = try c.decodeIfPresent([CargoRemoteKnownScreen].self, forKey: .knownScreens) ?? []
    }
}

public struct CargoRemoteDiscovery: Codable, Equatable, Sendable {
    public let service: String
    public let apiVersion: String
    public let instanceID: UUID
    public let name: String
    public let port: Int

    public init(service: String, apiVersion: String, instanceID: UUID, name: String, port: Int) {
        self.service = service
        self.apiVersion = apiVersion
        self.instanceID = instanceID
        self.name = name
        self.port = port
    }
}

// MARK: - Snapshot

public struct CargoRemoteTransfer: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let displayName: String?
    public let posterURL: String?
    public let status: CargoRemoteTransferStatus
    public let statusLabel: String
    public let progress: Double
    public let sizeBytes: Int64
    public let updatedAt: Date
    /// The reason a transfer failed or stalled, when Put.io reports one.
    public let problem: String?

    public init(id: Int, name: String, displayName: String? = nil, posterURL: String? = nil, status: CargoRemoteTransferStatus, statusLabel: String, progress: Double, sizeBytes: Int64, updatedAt: Date, problem: String? = nil) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.posterURL = posterURL
        self.status = status
        self.statusLabel = statusLabel
        self.progress = progress
        self.sizeBytes = sizeBytes
        self.updatedAt = updatedAt
        self.problem = problem
    }
}

public struct CargoRemoteFile: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let posterURL: String?
    public let remotePath: String
    public let type: CargoRemoteFileType
    public let typeLabel: String
    public let parentID: Int
    public let sizeBytes: Int64
    public let createdAt: Date

    public init(id: Int, name: String, posterURL: String? = nil, remotePath: String, type: CargoRemoteFileType, typeLabel: String, parentID: Int, sizeBytes: Int64, createdAt: Date) {
        self.id = id
        self.name = name
        self.posterURL = posterURL
        self.remotePath = remotePath
        self.type = type
        self.typeLabel = typeLabel
        self.parentID = parentID
        self.sizeBytes = sizeBytes
        self.createdAt = createdAt
    }
}

public struct CargoRemoteSyncJob: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let remoteFileID: Int
    public let name: String
    public let displayName: String?
    public let posterURL: String?
    public let status: CargoRemoteLocalSyncStatus
    public let statusLabel: String
    public let progress: Double
    public let hasError: Bool
    public let errorMessage: String?
    public let updatedAt: Date

    public init(id: UUID, remoteFileID: Int, name: String, displayName: String? = nil, posterURL: String? = nil, status: CargoRemoteLocalSyncStatus, statusLabel: String, progress: Double, hasError: Bool, errorMessage: String? = nil, updatedAt: Date) {
        self.id = id
        self.remoteFileID = remoteFileID
        self.name = name
        self.displayName = displayName
        self.posterURL = posterURL
        self.status = status
        self.statusLabel = statusLabel
        self.progress = progress
        self.hasError = hasError
        self.errorMessage = errorMessage
        self.updatedAt = updatedAt
    }
}

public struct CargoRemoteDiskUsage: Codable, Equatable, Sendable {
    public let availableBytes: Int64
    public let usedBytes: Int64
    public let totalBytes: Int64

    public var fraction: Double {
        totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0
    }

    public init(availableBytes: Int64, usedBytes: Int64, totalBytes: Int64) {
        self.availableBytes = availableBytes
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
    }
}

public struct CargoRemoteTitleMetadata: Codable, Equatable, Sendable {
    public let tmdbID: Int
    public let imdbID: String?
    public let mediaType: String
    /// Movie release year or series first-air year from TMDB.
    public let year: Int?
    public let posterURL: String?
    public let overview: String?
    public let rating: Double?
    public let externalURL: String
    public let episodeCounts: [Int: Int]
    /// TMDB's series status, such as "Returning Series" or "Ended". Nil for movies and older residents.
    public let showStatus: String?
    /// ISO 639-1 original language code from TMDB, such as "en" or "ja". Nil on older snapshots.
    public let originalLanguage: String?
    /// Cached IMDb vote histogram, Bechdel result and major awards, when the resident has them.
    public let enrichment: CargoTitleEnrichment?

    public init(
        tmdbID: Int,
        imdbID: String? = nil,
        mediaType: String,
        year: Int? = nil,
        posterURL: String?,
        overview: String?,
        rating: Double?,
        externalURL: String,
        episodeCounts: [Int: Int],
        showStatus: String? = nil,
        originalLanguage: String? = nil,
        enrichment: CargoTitleEnrichment? = nil
    ) {
        self.showStatus = showStatus
        self.originalLanguage = originalLanguage
        self.enrichment = enrichment
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.mediaType = mediaType
        self.year = year
        self.posterURL = posterURL
        self.overview = overview
        self.rating = rating
        self.externalURL = externalURL
        self.episodeCounts = episodeCounts
    }
}

public struct CargoIMDbLiteCastMember: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let role: String?
    public let profileURL: String?

    public init(id: Int, name: String, role: String?, profileURL: String?) {
        self.id = id
        self.name = name
        self.role = role
        self.profileURL = profileURL
    }
}

/// Describes one streaming, rental, or purchase option for a title.
public struct CargoIMDbLiteWatchProvider: Codable, Equatable, Identifiable, Sendable {
    public let providerID: Int
    public let name: String
    public let logoURL: String?
    /// Category of the offer: "stream", "rent", or "buy".
    public let category: String

    // Combine category and provider ID so one provider in multiple categories stays unique.
    public var id: String { "\(category)-\(providerID)" }

    public init(
        providerID: Int,
        name: String,
        logoURL: String? = nil,
        category: String
    ) {
        self.providerID = providerID
        self.name = name
        self.logoURL = logoURL
        self.category = category
    }
}

/// Summarizes one season of a TV series.
public struct CargoIMDbLiteSeasonSummary: Codable, Equatable, Identifiable, Sendable {
    public let seasonNumber: Int
    public let name: String
    public let episodeCount: Int
    public let airDate: String?
    public let posterURL: String?
    public let overview: String?

    public var id: Int { seasonNumber }

    /// The four-digit premiere year extracted from `airDate` (e.g. `"2024"`), when valid.
    public var airYear: String? {
        guard let trimmed = airDate?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.count >= 4 else { return nil }
        let prefix = String(trimmed.prefix(4))
        return prefix.allSatisfy(\.isNumber) ? prefix : nil
    }

    /// Maps season numbers to their premiere year string.
    public static func seasonYears(from summaries: [CargoIMDbLiteSeasonSummary]?) -> [Int: String] {
        guard let summaries else { return [:] }
        var map: [Int: String] = [:]
        for summary in summaries {
            if let year = summary.airYear {
                map[summary.seasonNumber] = year
            }
        }
        return map
    }

    public init(
        seasonNumber: Int,
        name: String,
        episodeCount: Int,
        airDate: String? = nil,
        posterURL: String? = nil,
        overview: String? = nil
    ) {
        self.seasonNumber = seasonNumber
        self.name = name
        self.episodeCount = episodeCount
        self.airDate = airDate
        self.posterURL = posterURL
        self.overview = overview
    }
}

/// Identifies a single episode for upcoming or recent air dates.
public struct CargoIMDbLiteEpisodeStub: Codable, Equatable, Sendable {
    public let seasonNumber: Int
    public let episodeNumber: Int
    public let name: String?
    public let airDate: String?

    public init(
        seasonNumber: Int,
        episodeNumber: Int,
        name: String? = nil,
        airDate: String? = nil
    ) {
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.name = name
        self.airDate = airDate
    }
}

/// Requests all episodes for a single season of a TV series.
public struct CargoIMDbLiteSeasonRequest: Codable, Equatable, Sendable {
    public let tmdbID: Int
    public let season: Int

    public init(tmdbID: Int, season: Int) {
        self.tmdbID = tmdbID
        self.season = season
    }
}

/// Describes a single episode within a TV season, annotated with live Cargo library and ledger state.
public struct CargoIMDbLiteEpisode: Codable, Equatable, Identifiable, Sendable {
    public let seasonNumber: Int
    public let episodeNumber: Int
    public let title: String
    public let overview: String?
    public let airDate: String?
    public let runtimeMinutes: Int?
    public let stillURL: String?
    public let tmdbRating: Double?
    public let libraryItemID: String?
    public let ledgerState: String?
    public let isAired: Bool

    public var id: String { "S\(seasonNumber)E\(episodeNumber)" }

    /// Keep library episodes visible while metadata loads or when TMDB omits them.
    public static func seasonEpisodes(
        season: Int,
        metadata: [Self],
        libraryNumbers: [Int]
    ) -> [Self] {
        let missingNumbers = Set(libraryNumbers).subtracting(metadata.map(\.episodeNumber))
        let libraryOnly = missingNumbers.map { number in
            Self(seasonNumber: season, episodeNumber: number, title: "Episode \(number)", isAired: true)
        }
        return (metadata + libraryOnly).sorted { $0.episodeNumber < $1.episodeNumber }
    }

    public init(
        seasonNumber: Int,
        episodeNumber: Int,
        title: String,
        overview: String? = nil,
        airDate: String? = nil,
        runtimeMinutes: Int? = nil,
        stillURL: String? = nil,
        tmdbRating: Double? = nil,
        libraryItemID: String? = nil,
        ledgerState: String? = nil,
        isAired: Bool
    ) {
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.overview = overview
        self.airDate = airDate
        self.runtimeMinutes = runtimeMinutes
        self.stillURL = stillURL
        self.tmdbRating = tmdbRating
        self.libraryItemID = libraryItemID
        self.ledgerState = ledgerState
        self.isAired = isAired
    }
}

/// Full episode listing and metadata for one TV season.
public struct CargoIMDbLiteSeason: Codable, Equatable, Sendable {
    public let tmdbID: Int
    public let seasonNumber: Int
    public let name: String
    public let overview: String?
    public let airDate: String?
    public let posterURL: String?
    public let episodes: [CargoIMDbLiteEpisode]

    public init(
        tmdbID: Int,
        seasonNumber: Int,
        name: String,
        overview: String? = nil,
        airDate: String? = nil,
        posterURL: String? = nil,
        episodes: [CargoIMDbLiteEpisode]
    ) {
        self.tmdbID = tmdbID
        self.seasonNumber = seasonNumber
        self.name = name
        self.overview = overview
        self.airDate = airDate
        self.posterURL = posterURL
        self.episodes = episodes
    }
}

public struct CargoIMDbLiteTitle: Codable, Equatable, Sendable {
    public let tmdbID: Int
    public let imdbID: String?
    public let mediaType: String
    public let title: String
    public let year: Int?
    public let overview: String?
    public let posterURL: String?
    public let runtimeMinutes: Int?
    public let seasons: Int?
    public let tmdbRating: Double?
    public var imdbRating: Double?
    public let cast: [CargoIMDbLiteCastMember]
    public let directorOrCreator: [String]
    public let triviaURL: URL?
    public let connectionsURL: URL?
    public let productionCompanies: [CargoIMDbLiteCompany]?
    public let genres: [String]?
    public let genreOptions: [CargoIMDbLiteGenre]?
    public let directorOrCreatorCredits: [CargoIMDbLiteCastMember]?
    public let tagline: String?
    public let backdropURL: String?
    public let status: String?
    public let releaseDate: String?
    public let originalTitle: String?
    public let originalLanguage: String?
    public let originCountries: [String]?
    public let certification: String?
    public let voteCount: Int?
    public var rottenTomatoes: Int?
    public var metacritic: Int?
    public var awards: String?
    public let networks: [String]?
    public let crew: [CargoIMDbLiteCastMember]?
    public let trailerURL: URL?
    public let watchProviders: [CargoIMDbLiteWatchProvider]?
    public var recommendations: [CargoIMDbLiteSearchHit]?
    public let seasonSummaries: [CargoIMDbLiteSeasonSummary]?
    public let nextEpisodeToAir: CargoIMDbLiteEpisodeStub?
    public let lastEpisodeToAir: CargoIMDbLiteEpisodeStub?
    /// The TMDB clear logo (`CargoTitleLogo.pick`). Nil when TMDB has none in English or with no language.
    public let logoURL: String?
    /// The IMDb vote histogram and the Wikidata test results. Nil from an older resident.
    public var enrichment: CargoTitleEnrichment?

    public init(
        tmdbID: Int,
        imdbID: String?,
        mediaType: String,
        title: String,
        year: Int?,
        overview: String?,
        posterURL: String?,
        runtimeMinutes: Int?,
        seasons: Int?,
        tmdbRating: Double?,
        imdbRating: Double?,
        cast: [CargoIMDbLiteCastMember],
        directorOrCreator: [String],
        triviaURL: URL?,
        connectionsURL: URL?,
        productionCompanies: [CargoIMDbLiteCompany]? = nil,
        genres: [String]? = nil,
        genreOptions: [CargoIMDbLiteGenre]? = nil,
        directorOrCreatorCredits: [CargoIMDbLiteCastMember]? = nil,
        tagline: String? = nil,
        backdropURL: String? = nil,
        status: String? = nil,
        releaseDate: String? = nil,
        originalTitle: String? = nil,
        originalLanguage: String? = nil,
        originCountries: [String]? = nil,
        certification: String? = nil,
        voteCount: Int? = nil,
        rottenTomatoes: Int? = nil,
        metacritic: Int? = nil,
        awards: String? = nil,
        networks: [String]? = nil,
        crew: [CargoIMDbLiteCastMember]? = nil,
        trailerURL: URL? = nil,
        watchProviders: [CargoIMDbLiteWatchProvider]? = nil,
        recommendations: [CargoIMDbLiteSearchHit]? = nil,
        seasonSummaries: [CargoIMDbLiteSeasonSummary]? = nil,
        nextEpisodeToAir: CargoIMDbLiteEpisodeStub? = nil,
        lastEpisodeToAir: CargoIMDbLiteEpisodeStub? = nil,
        logoURL: String? = nil,
        enrichment: CargoTitleEnrichment? = nil
    ) {
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.mediaType = mediaType
        self.title = title
        self.year = year
        self.overview = overview
        self.posterURL = posterURL
        self.runtimeMinutes = runtimeMinutes
        self.seasons = seasons
        self.tmdbRating = tmdbRating
        self.imdbRating = imdbRating
        self.cast = cast
        self.directorOrCreator = directorOrCreator
        self.triviaURL = triviaURL
        self.connectionsURL = connectionsURL
        self.productionCompanies = productionCompanies
        self.genres = genres
        self.genreOptions = genreOptions
        self.directorOrCreatorCredits = directorOrCreatorCredits
        self.tagline = tagline
        self.backdropURL = backdropURL
        self.status = status
        self.releaseDate = releaseDate
        self.originalTitle = originalTitle
        self.originalLanguage = originalLanguage
        self.originCountries = originCountries
        self.certification = certification
        self.voteCount = voteCount
        self.rottenTomatoes = rottenTomatoes
        self.metacritic = metacritic
        self.awards = awards
        self.networks = networks
        self.crew = crew
        self.trailerURL = trailerURL
        self.watchProviders = watchProviders
        self.recommendations = recommendations
        self.seasonSummaries = seasonSummaries
        self.nextEpisodeToAir = nextEpisodeToAir
        self.lastEpisodeToAir = lastEpisodeToAir
        self.logoURL = logoURL
        self.enrichment = enrichment
    }
}

public enum CargoIMDbLiteMediaType: String, Codable, CaseIterable, Sendable, Identifiable {
    case all
    case movie
    case tv

    public var id: Self { self }

    public var title: String {
        switch self {
        case .all: "All"
        case .movie: "Movies"
        case .tv: "TV"
        }
    }
}

public struct CargoIMDbLiteGenre: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let mediaTypes: [CargoIMDbLiteMediaType]

    public init(id: Int, name: String, mediaTypes: [CargoIMDbLiteMediaType]) {
        self.id = id
        self.name = name
        self.mediaTypes = mediaTypes
    }
}

public struct CargoIMDbLiteRecentRequest: Codable, Hashable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let page: Int
    /// Bring watched titles back. Not Interested titles stay hidden. Optional, and off when absent.
    public let showWatched: Bool?

    public init(mediaType: CargoIMDbLiteMediaType = .movie, page: Int = 1, showWatched: Bool? = nil) {
        self.mediaType = mediaType
        self.page = page
        self.showWatched = showWatched
    }

    /// The request without the visibility flag, for the provider cache.
    public var providerRequest: Self { Self(mediaType: mediaType, page: page) }

    public var isValid: Bool { mediaType != .all && (1...500).contains(page) }
}

public struct CargoIMDbLiteSearchRequest: Codable, Hashable, Sendable {
    public let query: String
    public let mediaType: CargoIMDbLiteMediaType
    public let companyID: Int?
    public let genreID: Int?
    public let page: Int
    /// Genre and company lists only: bring watched titles back. A text search always shows everything.
    public let showWatched: Bool?

    public init(
        query: String, mediaType: CargoIMDbLiteMediaType = .all,
        companyID: Int? = nil, genreID: Int? = nil, page: Int = 1, showWatched: Bool? = nil
    ) {
        self.query = query
        self.mediaType = mediaType
        self.companyID = companyID
        self.genreID = genreID
        self.page = page
        self.showWatched = showWatched
    }

    /// A genre or company list is a Discover list. A text search is a Search and hides nothing.
    public var isBrowse: Bool { query.isEmpty }

    /// The request without the visibility flag, for the provider cache.
    public var providerRequest: Self {
        Self(query: query, mediaType: mediaType, companyID: companyID, genreID: genreID, page: page)
    }

    public func validated() -> Self? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...500).contains(page), query.count <= 300 else { return nil }
        let ids = [companyID, genreID].compactMap { $0 }
        guard ids.allSatisfy({ $0 > 0 }), ids.count + (query.isEmpty ? 0 : 1) == 1 else { return nil }
        return Self(query: query, mediaType: mediaType, companyID: companyID, genreID: genreID, page: page, showWatched: showWatched)
    }
}

public struct CargoIMDbLiteSearchHit: Codable, Equatable, Identifiable, Sendable {
    public let tmdbID: Int
    public let imdbID: String?
    public let mediaType: CargoIMDbLiteMediaType
    public let title: String
    public let year: Int?
    public let overview: String?
    public let posterURL: String?
    public let tmdbRating: Double?
    public let libraryItemID: String?
    public let isWatchlisted: Bool
    /// Set on a row of Returning from your library: the season that is newer than the Library holds.
    /// Nil on every other row, and omitted from the wire then.
    public let returningSeason: Int?
    /// Optional episode fields for documentary anthology extension catalogs. Nil elsewhere.
    public let episodeTitle: String?
    public let season: Int?
    public let episode: Int?
    public let stillURL: String?
    public let runtimeMinutes: Int?
    public let airDate: String?
    /// The place of the title on a film list, such as "#12" or "Spine 12". Nil outside a film list.
    public var rankLabel: String?

    public var id: String { "tmdb:\(mediaType.rawValue):\(tmdbID)" }

    /// Distinct list row identity for anthology episode rows that share one parent show tmdbID.
    public var rowKey: String {
        guard season != nil || episode != nil || episodeTitle != nil else { return id }
        return "\(id):s\(season ?? 0)e\(episode ?? 0):\(episodeTitle ?? "")"
    }

    /// Formatted anthology episode label, such as `S46E2 · Einstein's Quantum Riddle`.
    public var episodeLabel: String? {
        var parts: [String] = []
        if let season, let episode {
            parts.append("S\(season)E\(episode)")
        } else if let episode {
            parts.append("Ep \(episode)")
        }
        if let episodeTitle, !episodeTitle.isEmpty {
            parts.append(episodeTitle)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The caption of a Returning from your library row, such as "New season 3". Nil on every other row.
    public var newSeasonLabel: String? { returningSeason.map { "New season \($0)" } }

    public init(
        tmdbID: Int,
        imdbID: String?,
        mediaType: CargoIMDbLiteMediaType,
        title: String,
        year: Int?,
        overview: String?,
        posterURL: String?,
        tmdbRating: Double?,
        libraryItemID: String?,
        isWatchlisted: Bool,
        returningSeason: Int? = nil,
        episodeTitle: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        stillURL: String? = nil,
        runtimeMinutes: Int? = nil,
        airDate: String? = nil
    ) {
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.mediaType = mediaType
        self.title = title
        self.year = year
        self.overview = overview
        self.posterURL = posterURL
        self.tmdbRating = tmdbRating
        self.libraryItemID = libraryItemID
        self.isWatchlisted = isWatchlisted
        self.returningSeason = returningSeason
        self.episodeTitle = episodeTitle
        self.season = season
        self.episode = episode
        self.stillURL = stillURL
        self.runtimeMinutes = runtimeMinutes
        self.airDate = airDate
    }
}

public struct CargoIMDbLiteSearchPage: Codable, Equatable, Sendable {
    public let results: [CargoIMDbLiteSearchHit]
    public let nextPage: Int?

    /// Set when the provider failed and Cargo returned a previously fetched page.
    public let cachedAt: Date?

    public init(results: [CargoIMDbLiteSearchHit], nextPage: Int?, cachedAt: Date? = nil) {
        self.results = results
        self.nextPage = nextPage
        self.cachedAt = cachedAt
    }
}

public struct CargoIMDbLiteBookmark: Codable, Equatable, Identifiable, Sendable {
    public let title: CargoIMDbLiteSearchHit
    public let savedAt: Date
    /// Set when the title came from an imported list. Older residents omit it.
    public let provenance: CargoListProvenance?

    public var id: String { title.id }

    public init(title: CargoIMDbLiteSearchHit, savedAt: Date, provenance: CargoListProvenance? = nil) {
        self.title = title
        self.savedAt = savedAt
        self.provenance = provenance
    }
}

public struct CargoIMDbLiteBookmarkRequest: Codable, Equatable, Sendable {
    public let key: String
    public let title: CargoIMDbLiteSearchHit?
    public let isSaved: Bool

    public init(key: String, title: CargoIMDbLiteSearchHit?, isSaved: Bool) {
        self.key = key
        self.title = title
        self.isSaved = isSaved
    }
}

public struct CargoIMDbLitePersonCredit: Codable, Equatable, Identifiable, Sendable {
    public let title: CargoIMDbLiteSearchHit
    public let actingRoles: [String]
    public let crewJobs: [String]
    public let isActing: Bool
    public let isCrew: Bool

    public var id: String { title.id }

    public init(title: CargoIMDbLiteSearchHit, actingRoles: [String], crewJobs: [String], isActing: Bool, isCrew: Bool) {
        self.title = title
        self.actingRoles = actingRoles
        self.crewJobs = crewJobs
        self.isActing = isActing
        self.isCrew = isCrew
    }
}

public struct CargoIMDbLitePerson: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let profileURL: String?
    public let biography: String?
    public let credits: [CargoIMDbLitePersonCredit]

    public init(id: Int, name: String, profileURL: String?, biography: String?, credits: [CargoIMDbLitePersonCredit]) {
        self.id = id
        self.name = name
        self.profileURL = profileURL
        self.biography = biography
        self.credits = credits
    }
}

public struct CargoIMDbLitePersonSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let profileURL: String?
    public let knownForDepartment: String?

    public init(id: Int, name: String, profileURL: String?, knownForDepartment: String?) {
        self.id = id
        self.name = name
        self.profileURL = profileURL
        self.knownForDepartment = knownForDepartment
    }
}

public struct CargoIMDbLitePeoplePage: Codable, Equatable, Sendable {
    public let results: [CargoIMDbLitePersonSummary]
    public let nextPage: Int?

    public init(results: [CargoIMDbLitePersonSummary], nextPage: Int?) {
        self.results = results
        self.nextPage = nextPage
    }
}

public struct CargoIMDbLiteCompany: Codable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let logoURL: String?
    public let originCountry: String?

    public init(id: Int, name: String, logoURL: String?, originCountry: String?) {
        self.id = id
        self.name = name
        self.logoURL = logoURL
        self.originCountry = originCountry
    }
}

public enum CargoIMDbLiteKey {
    public static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("tt") {
            let digits = key.dropFirst(2)
            return (1...30).contains(digits.count) && digits.utf8.allSatisfy { (48...57).contains($0) } ? key : nil
        }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0] == "tmdb",
              parts[1] == "movie" || parts[1] == "tv",
              !parts[2].isEmpty,
              parts[2].utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int(parts[2]), id > 0 else { return nil }
        return key
    }
}

public struct CargoRemoteLibraryItem: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: CargoRemoteLibraryKind
    public let title: String
    public let year: Int?
    public let relativePath: String
    public let sizeBytes: Int64
    public let addedAt: Date
    public let seasonCount: Int
    public let episodeCount: Int
    public let episodes: [Int: [Int]]
    public let metadata: CargoRemoteTitleMetadata?
    /// The shelf this title sits on. Nil means the built-in Movies or TV Shows folder.
    public let shelfID: String?
    /// A `video` item carries these four. Other items leave them nil. Older residents send none.
    public let videoID: String?
    public let channel: String?
    public let durationSeconds: Int?
    /// The YouTube thumbnail link. The resident serves no local artwork route, so this is the public link.
    public let thumbnailURL: String?
    /// ISO date of the upload (`2009-10-25`) and the YouTube channel ID, from the sidecar of a downloaded
    /// video. Nil for a local video, an older download and an older resident.
    public let uploadDate: String?
    public let channelID: String?
    /// True when the person picked the match with Fix Match. Nil for an automatic match and older residents.
    public let manualMatch: Bool?

    public init(id: String, kind: CargoRemoteLibraryKind, title: String, year: Int?, relativePath: String, sizeBytes: Int64, addedAt: Date, seasonCount: Int, episodeCount: Int, episodes: [Int: [Int]], metadata: CargoRemoteTitleMetadata? = nil, shelfID: String? = nil, videoID: String? = nil, channel: String? = nil, durationSeconds: Int? = nil, thumbnailURL: String? = nil, uploadDate: String? = nil, channelID: String? = nil, manualMatch: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.year = year
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.addedAt = addedAt
        self.seasonCount = seasonCount
        self.episodeCount = episodeCount
        self.episodes = episodes
        self.metadata = metadata
        self.shelfID = shelfID
        self.videoID = videoID
        self.channel = channel
        self.durationSeconds = durationSeconds
        self.thumbnailURL = thumbnailURL
        self.uploadDate = uploadDate
        self.channelID = channelID
        self.manualMatch = manualMatch == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, year, relativePath, sizeBytes, addedAt, seasonCount, episodeCount, episodes, metadata, shelfID
        case videoID, channel, durationSeconds, thumbnailURL, uploadDate, channelID, manualMatch
    }

    /// Older residents omit the season and episode counts, the episode map and the shelf. They decode as empty.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(CargoRemoteLibraryKind.self, forKey: .kind)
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
        videoID = try values.decodeIfPresent(String.self, forKey: .videoID)
        channel = try values.decodeIfPresent(String.self, forKey: .channel)
        durationSeconds = try values.decodeIfPresent(Int.self, forKey: .durationSeconds)
        thumbnailURL = try values.decodeIfPresent(String.self, forKey: .thumbnailURL)
        uploadDate = try values.decodeIfPresent(String.self, forKey: .uploadDate)
        channelID = try values.decodeIfPresent(String.self, forKey: .channelID)
        manualMatch = try values.decodeIfPresent(Bool.self, forKey: .manualMatch) == true ? true : nil
    }
}

public struct CargoRemotePlaybackSessionRequest: Codable, Equatable, Sendable {
    /// Stable resident-side Library ID. Clients never send a local file path.
    public let libraryItemID: String
    /// Set with `episode` to play one TV episode from a show Library item.
    public let season: Int?
    public let episode: Int?
    /// What the player decodes (cargo#433). Nil from older clients and the
    /// resident's own calls: the resident then copies only H.264.
    public let capabilities: CargoPlaybackCapabilities?
    /// The audio track to stream, as `CargoRemoteAudioTrack.id`. Nil: the first.
    public let audioTrack: Int?

    public init(
        libraryItemID: String,
        season: Int? = nil,
        episode: Int? = nil,
        capabilities: CargoPlaybackCapabilities? = nil,
        audioTrack: Int? = nil
    ) {
        self.libraryItemID = libraryItemID
        self.season = season
        self.episode = episode
        self.capabilities = capabilities
        self.audioTrack = audioTrack
    }
}

public struct CargoRemotePlaybackSessionRevocation: Codable, Equatable, Sendable {
    /// The short-lived capability returned when Cargo created the session.
    public let id: String

    public init(id: String) {
        self.id = id
    }
}

/// A player failure a screen sends to the resident, so the resident log
/// keeps every playback error. The resident adds the file and the stream
/// mode from the playback session.
public struct CargoPlaybackErrorReport: Codable, Equatable, Sendable {
    public let playbackSessionID: String
    public let libraryItemID: String?
    public let title: String
    public let season: Int?
    public let episode: Int?
    public let platform: String
    public let positionSeconds: Double?
    /// The text the screen shows.
    public let message: String
    public let errorDomain: String?
    public let errorCode: Int?
    /// The underlying errors, outermost first, as "domain code: text".
    public let underlying: [String]
    /// The last lines of the player's error log (AVPlayerItemErrorLog).
    public let errorLog: [String]

    public init(
        playbackSessionID: String,
        libraryItemID: String?,
        title: String,
        season: Int?,
        episode: Int?,
        platform: String,
        positionSeconds: Double?,
        message: String,
        errorDomain: String?,
        errorCode: Int?,
        underlying: [String] = [],
        errorLog: [String] = []
    ) {
        self.playbackSessionID = playbackSessionID
        self.libraryItemID = libraryItemID
        self.title = title
        self.season = season
        self.episode = episode
        self.platform = platform
        self.positionSeconds = positionSeconds
        self.message = message
        self.errorDomain = errorDomain
        self.errorCode = errorCode
        self.underlying = underlying
        self.errorLog = errorLog
    }
}

/// A movie or TV episode's last saved playback position on the resident.
public struct CargoRemotePlaybackProgress: Codable, Equatable, Identifiable, Sendable {
    public let libraryItemID: String
    public let season: Int?
    public let episode: Int?
    public let positionSeconds: Double
    public let durationSeconds: Double?
    public let updatedAt: Date

    /// Movie progress keeps the original Library ID. Episode progress has a
    /// stable per-episode key so a show can retain progress for every episode.
    public var id: String {
        guard let season, let episode else { return libraryItemID }
        return Self.episodeID(libraryItemID: libraryItemID, season: season, episode: episode)
    }

    public static func episodeID(libraryItemID: String, season: Int, episode: Int) -> String {
        "\(libraryItemID):S\(String(format: "%02d", season))E\(String(format: "%02d", episode))"
    }

    public init(
        libraryItemID: String,
        season: Int? = nil,
        episode: Int? = nil,
        positionSeconds: Double,
        durationSeconds: Double?,
        updatedAt: Date
    ) {
        self.libraryItemID = libraryItemID
        self.season = season
        self.episode = episode
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
    }
}

/// A sequenced report from one active playback session. The session ID lets
/// the resident reject delayed writes from an older play of the same item.
public struct CargoRemotePlaybackProgressUpdate: Codable, Equatable, Sendable {
    public let playbackSessionID: String
    public let sequence: UInt64
    public let positionSeconds: Double
    public let completed: Bool

    public init(playbackSessionID: String, sequence: UInt64, positionSeconds: Double, completed: Bool = false) {
        self.playbackSessionID = playbackSessionID
        self.sequence = sequence
        self.positionSeconds = positionSeconds
        self.completed = completed
    }
}

/// Small acknowledgment so progress writes do not rebuild or return a full snapshot.
public struct CargoRemotePlaybackProgressUpdateResult: Codable, Equatable, Sendable {
    public let accepted: Bool
    public let progress: CargoRemotePlaybackProgress?

    public init(accepted: Bool, progress: CargoRemotePlaybackProgress?) {
        self.accepted = accepted
        self.progress = progress
    }
}

public enum CargoRemotePlaybackMode: String, Codable, Equatable, Sendable {
    case direct
    case hls
}

public enum CargoRemotePlaybackSubtitleSource: String, Codable, Equatable, Sendable {
    case embedded
    case sidecar
}

public struct CargoRemotePlaybackSubtitleTrack: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let language: String
    public let source: CargoRemotePlaybackSubtitleSource

    public init(id: String, label: String, language: String, source: CargoRemotePlaybackSubtitleSource) {
        self.id = id
        self.label = label
        self.language = language
        self.source = source
    }
}

/// A temporary playback grant. `id` is an opaque capability; it only grants
/// access to the selected movie or episode and expires automatically.
public struct CargoRemotePlaybackSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    /// Present when this session streams one episode from a TV show.
    public let season: Int?
    public let episode: Int?
    /// Absolute URL supplied by the paired client after it resolves the resident's relative path.
    public var playbackURL: String
    public let expiresAt: Date
    public let durationSeconds: Double?
    public let mode: CargoRemotePlaybackMode
    public let containerFormat: String
    public let videoCodec: String?
    public let audioCodec: String?
    public let subtitleTracks: [CargoRemotePlaybackSubtitleTrack]
    /// Sponsor segments the player skips (SponsorBlock). Absent when there are none or the switch is off.
    public let skipSegments: [CargoSkipSegment]?
    /// True for a live YouTube stream. Such a session has no length, no resume position and no watched
    /// mark. Nil (not sent) for every other session.
    public let isLive: Bool?
    /// The audio tracks of the file, when an HLS stream of it can carry another one. Nil
    /// when there is one track, or when the player gets the whole file.
    public let audioTracks: [CargoRemoteAudioTrack]?
    /// The track this session streams. Set with `audioTracks`.
    public let audioTrack: Int?

    public init(
        id: String,
        title: String,
        season: Int? = nil,
        episode: Int? = nil,
        playbackURL: String,
        expiresAt: Date,
        durationSeconds: Double?,
        mode: CargoRemotePlaybackMode,
        containerFormat: String,
        videoCodec: String?,
        audioCodec: String?,
        subtitleTracks: [CargoRemotePlaybackSubtitleTrack],
        skipSegments: [CargoSkipSegment]? = nil,
        isLive: Bool? = nil,
        audioTracks: [CargoRemoteAudioTrack]? = nil,
        audioTrack: Int? = nil
    ) {
        self.audioTracks = audioTracks
        self.audioTrack = audioTrack
        self.skipSegments = skipSegments?.isEmpty == false ? skipSegments : nil
        self.id = id
        self.title = title
        self.season = season
        self.episode = episode
        self.playbackURL = playbackURL
        self.expiresAt = expiresAt
        self.durationSeconds = durationSeconds
        self.mode = mode
        self.containerFormat = containerFormat
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.subtitleTracks = subtitleTracks
        self.isLive = isLive
    }

    /// True when the session is a live stream.
    public var isLiveStream: Bool { isLive == true }
}

public enum CargoWatchlistProgress: String, Codable, Sendable {
    case wanted, submissionUncertain, transferring, available, syncing, inInbox, inLibrary, libraryOffline, failed}

public struct CargoRemoteWatchlistItem: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let year: Int?
    public let titleType: String?
    public let addedAt: Date?
    public let metadata: CargoRemoteTitleMetadata?
    public let progress: CargoWatchlistProgress?

    public init(id: String, title: String, year: Int?, titleType: String?, addedAt: Date?, metadata: CargoRemoteTitleMetadata? = nil, progress: CargoWatchlistProgress? = nil) {
        self.id = id
        self.title = title
        self.year = year
        self.titleType = titleType
        self.addedAt = addedAt
        self.metadata = metadata
        self.progress = progress
    }
}

public struct CargoRemoteHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let date: Date
    public let kind: CargoRemoteHistoryKind
    public let title: String
    public let detail: String

    public init(id: UUID, date: Date, kind: CargoRemoteHistoryKind, title: String, detail: String) {
        self.id = id
        self.date = date
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

public struct CargoRemoteReleaseInfo: Codable, Equatable, Sendable {
    public let title: String
    public let year: Int?
    public let season: Int?
    public let episode: Int?
    public let episodeEnd: Int?
    public let resolution: String
    public let quality: String
    public let source: String
    public let codec: String
    public let hdr: String
    public let audio: String
    public let group: String
    public let container: String
    public let language: String
    public let region: String
    public let size: String
    public let bitDepth: String
    public let edition: String
    public let complete: Bool

    public init(
        title: String, year: Int?, season: Int?, episode: Int?, episodeEnd: Int?,
        resolution: String, quality: String, source: String, codec: String, hdr: String, audio: String,
        group: String, container: String, language: String, region: String, size: String,
        bitDepth: String, edition: String, complete: Bool
    ) {
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.episodeEnd = episodeEnd
        self.resolution = resolution
        self.quality = quality
        self.source = source
        self.codec = codec
        self.hdr = hdr
        self.audio = audio
        self.group = group
        self.container = container
        self.language = language
        self.region = region
        self.size = size
        self.bitDepth = bitDepth
        self.edition = edition
        self.complete = complete
    }
}

public struct CargoRemoteSearchResult: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let indexer: String
    public let link: String
    public let imdbID: String?
    public let peers: Int64
    public let seeders: Int64
    public let size: Int64
    public let source: String
    public let uploadedAt: String
    public let releaseInfo: CargoRemoteReleaseInfo?

    public init(
        id: String, title: String, indexer: String, link: String, imdbID: String?, peers: Int64, seeders: Int64,
        size: Int64, source: String, uploadedAt: String, releaseInfo: CargoRemoteReleaseInfo?
    ) {
        self.id = id
        self.title = title
        self.indexer = indexer
        self.link = link
        self.imdbID = imdbID
        self.peers = peers
        self.seeders = seeders
        self.size = size
        self.source = source
        self.uploadedAt = uploadedAt
        self.releaseInfo = releaseInfo
    }
}

public enum CargoRemoteScheduleStatus: String, Codable, Equatable, Sendable {
    case scheduled
    case waitingForRelease
    case queued
    case downloaded
    case inLibrary
    case skipped
    case dateUnknown
    case ended
    case unavailable}

/// Read-only resident projection of a followed series' current TMDB episode.
public struct CargoRemoteSubscriptionSchedule: Codable, Equatable, Identifiable, Sendable {
    public var isUpcoming: Bool { isUpcoming(now: Date()) }

    public let subscriptionID: UUID
    public let imdbID: String
    public let tmdbID: Int
    public let title: String
    public let year: Int?
    public let posterURL: String?
    public let showStatus: String?
    public let season: Int?
    public let episode: Int?
    public let episodeTitle: String?
    /// TMDB calendar date in YYYY-MM-DD form.
    public let airDate: String?
    public let status: CargoRemoteScheduleStatus
    public let paused: Bool
    public let scheduleUpdatedAt: Date?

    public var id: UUID { subscriptionID }

    public init(
        subscriptionID: UUID,
        imdbID: String,
        tmdbID: Int,
        title: String,
        year: Int?,
        posterURL: String?,
        showStatus: String?,
        season: Int?,
        episode: Int?,
        episodeTitle: String?,
        airDate: String?,
        status: CargoRemoteScheduleStatus,
        paused: Bool,
        scheduleUpdatedAt: Date?
    ) {
        self.subscriptionID = subscriptionID
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.title = title
        self.year = year
        self.posterURL = posterURL
        self.showStatus = showStatus
        self.season = season
        self.episode = episode
        self.episodeTitle = episodeTitle
        self.airDate = airDate
        self.status = status
        self.paused = paused
        self.scheduleUpdatedAt = scheduleUpdatedAt
    }
}

public struct CargoRemoteSearchState: Codable, Equatable, Sendable {
    public let query: String
    public let status: String
    public let results: [CargoRemoteSearchResult]

    public init(query: String, status: String, results: [CargoRemoteSearchResult]) {
        self.query = query
        self.status = status
        self.results = results
    }
}

public struct CargoRemoteQualityProfile: Codable, Equatable, Sendable {
    public static let defaultMaxSizeBytes: Int64 = 4_000_000_000
    public static let defaultTopSeedersPoolSize = 3

    public let preferredResolution: String
    public let maxSizeBytes: Int64
    public let preferredCodec: String?
    public let topSeedersPoolSize: Int

    public init(
        preferredResolution: String = "1080p",
        maxSizeBytes: Int64 = defaultMaxSizeBytes,
        preferredCodec: String? = nil,
        topSeedersPoolSize: Int = defaultTopSeedersPoolSize
    ) {
        self.preferredResolution = preferredResolution
        self.maxSizeBytes = maxSizeBytes
        self.preferredCodec = preferredCodec
        self.topSeedersPoolSize = topSeedersPoolSize
    }

    private enum CodingKeys: String, CodingKey {
        case preferredResolution, maxSizeBytes, preferredCodec, topSeedersPoolSize
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preferredResolution = try c.decodeIfPresent(String.self, forKey: .preferredResolution) ?? "1080p"
        maxSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .maxSizeBytes) ?? Self.defaultMaxSizeBytes
        preferredCodec = try c.decodeIfPresent(String.self, forKey: .preferredCodec)
        topSeedersPoolSize = try c.decodeIfPresent(Int.self, forKey: .topSeedersPoolSize) ?? Self.defaultTopSeedersPoolSize
    }
}

public enum CargoRemoteSubscriptionBackfillPolicy: String, Codable, CaseIterable, Equatable, Sendable {
    case newOnly
    case currentSeason
    case all
}

public enum CargoRemoteSubscriptionKind: Codable, Equatable, Sendable {
    case series(imdbID: String, tmdbID: Int, title: String, year: Int?)
    case feed(url: String, title: String, keywords: [String], unwantedKeywords: [String])

    private enum CodingKeys: String, CodingKey {
        case type, imdbID, tmdbID, title, year, url, keywords, unwantedKeywords
    }

    private enum Discriminator: String, Codable {
        case series, feed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Discriminator.self, forKey: .type) {
        case .series:
            self = .series(
                imdbID: try c.decode(String.self, forKey: .imdbID),
                tmdbID: try c.decode(Int.self, forKey: .tmdbID),
                title: try c.decode(String.self, forKey: .title),
                year: try c.decodeIfPresent(Int.self, forKey: .year)
            )
        case .feed:
            self = .feed(
                url: try c.decode(String.self, forKey: .url),
                title: try c.decode(String.self, forKey: .title),
                keywords: try c.decodeIfPresent([String].self, forKey: .keywords) ?? [],
                unwantedKeywords: try c.decodeIfPresent([String].self, forKey: .unwantedKeywords) ?? []
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .series(let imdbID, let tmdbID, let title, let year):
            try c.encode(Discriminator.series, forKey: .type)
            try c.encode(imdbID, forKey: .imdbID)
            try c.encode(tmdbID, forKey: .tmdbID)
            try c.encode(title, forKey: .title)
            try c.encodeIfPresent(year, forKey: .year)
        case .feed(let url, let title, let keywords, let unwantedKeywords):
            try c.encode(Discriminator.feed, forKey: .type)
            try c.encode(url, forKey: .url)
            try c.encode(title, forKey: .title)
            try c.encode(keywords, forKey: .keywords)
            try c.encode(unwantedKeywords, forKey: .unwantedKeywords)
        }
    }
}

public struct CargoRemoteSubscription: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: CargoRemoteSubscriptionKind
    public let quality: CargoRemoteQualityProfile?
    public let backfill: CargoRemoteSubscriptionBackfillPolicy
    public let paused: Bool
    public let createdAt: Date
    public let lastCheckedAt: Date?
    public let lastError: String?

    public init(
        id: UUID,
        kind: CargoRemoteSubscriptionKind,
        quality: CargoRemoteQualityProfile? = nil,
        backfill: CargoRemoteSubscriptionBackfillPolicy = .newOnly,
        paused: Bool = false,
        createdAt: Date,
        lastCheckedAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.quality = quality
        self.backfill = backfill
        self.paused = paused
        self.createdAt = createdAt
        self.lastCheckedAt = lastCheckedAt
        self.lastError = lastError
    }
}

public enum CargoRemoteEpisodeLedgerState: String, Codable, CaseIterable, Equatable, Sendable {
    case wanted
    case searching
    case sent
    case onPutIO
    case downloaded
    case skipped
    case noRelease
}

public struct CargoRemoteEpisodeLedgerEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let imdbID: String
    public let season: Int
    public let episode: Int
    public let state: CargoRemoteEpisodeLedgerState
    public let stateLabel: String
    public let subscriptionID: UUID?
    public let releaseTitle: String?
    public let putIOTransferID: Int?
    public let airedAt: Date?
    public let updatedAt: Date
    public let attempts: Int
    public let nextAttemptAt: Date?

    public init(
        id: String,
        imdbID: String,
        season: Int,
        episode: Int,
        state: CargoRemoteEpisodeLedgerState,
        stateLabel: String,
        subscriptionID: UUID? = nil,
        releaseTitle: String? = nil,
        putIOTransferID: Int? = nil,
        airedAt: Date? = nil,
        updatedAt: Date,
        attempts: Int = 0,
        nextAttemptAt: Date? = nil
    ) {
        self.id = id
        self.imdbID = imdbID
        self.season = season
        self.episode = episode
        self.state = state
        self.stateLabel = stateLabel
        self.subscriptionID = subscriptionID
        self.releaseTitle = releaseTitle
        self.putIOTransferID = putIOTransferID
        self.airedAt = airedAt
        self.updatedAt = updatedAt
        self.attempts = attempts
        self.nextAttemptAt = nextAttemptAt
    }
}

public struct CargoRemoteSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var lastUpdated: Date
    public let putIO: CargoRemoteConnection
    public let chill: CargoRemoteConnection
    /// Present on residents that know about Apple TV playback. Optional so a
    /// newer client can still connect to an older resident.
    public var appleTV: CargoRemoteConnection?
    /// The YouTube key and tool check: connected when the key is set and the tools are found.
    /// Never holds the key. Optional so a newer client can still connect to an older resident.
    public var youtube: CargoRemoteConnection?
    /// The jobs of the download sources (YouTube today), newest first. Nil on older residents.
    public var downloadJobs: [CargoDownloadJob]?
    /// The followed YouTube channels (#248). Nil on older residents.
    public var youtubeFollows: [CargoYouTubeFollow]?
    public var disk: CargoRemoteDiskUsage?
    public let remoteFolderID: Int
    public let remoteFolderName: String
    public let canGoBackRemoteFolder: Bool
    public let transfers: [CargoRemoteTransfer]
    public let files: [CargoRemoteFile]
    public let mediaFiles: [CargoRemoteFile]
    public let syncJobs: [CargoRemoteSyncJob]
    public let library: [CargoRemoteLibraryItem]
    /// The shelves beside Movies and TV Shows. Older residents decode as an empty list.
    public let shelves: [CargoShelf]
    public let watchlist: [CargoRemoteWatchlistItem]
    public let history: [CargoRemoteHistoryEntry]
    public let chillSearch: CargoRemoteSearchState
    public let watchlistStatus: String
    public let watchlistURL: String?
    /// Present on residents that support subscriptions and the episode ledger.
    /// Defaults to empty when decoding snapshots from older residents.
    public let subscriptions: [CargoRemoteSubscription]
    /// Cargo-owned IMDb Lite saves, independent of imported IMDb watchlists.
    /// Defaults to empty when decoding snapshots from residents without this feature.
    public let imdbLiteBookmarks: [CargoIMDbLiteBookmark]
    public let personalCatalog: CargoPersonalCatalog
    public var libraryAvailable: Bool?
    /// Free space, size per shelf and the forecast of the library volume. Nil on older residents.
    public var libraryDisk: CargoLibraryDiskSummary?
    /// The titles that are done, when each leaves the SSD, and the clean-up settings. Nil on older residents.
    public var libraryCleanup: CargoCleanupReport?
    /// The file health findings of the library: unreadable, cut short, wrong episode, dubbed only, no subtitles.
    /// Nil on older residents.
    public var fileHealth: CargoFileHealthReport?
    public let pendingLibraryTrash: [CargoLibraryTrashRequest]
    public var libraryTrashPlan: CargoLibraryTrashPlan?

    /// Optional on older residents; they decode as an empty schedule.
    public let subscriptionSchedule: [CargoRemoteSubscriptionSchedule]
    /// Every announced episode of the followed series that airs today or later, one entry per episode, in air
    /// date order. The Following calendar reads it. Nil on older residents.
    public var upcomingEpisodes: [CargoRemoteSubscriptionSchedule]?
    public let episodeLedger: [CargoRemoteEpisodeLedgerEntry]
    /// Active and past Theater share links from the resident.
    /// Defaults to empty when decoding snapshots from older residents.
    public let theaterShares: [CargoRemoteTheaterShare]
    /// Saved movie and episode positions. Older residents decode as an empty list.
    public var playbackProgress: [CargoRemotePlaybackProgress]
    /// Live player state of each connected screen. Older residents decode as an empty list.
    public var players: [CargoRemotePlayerState]
    public let qualityProfile: CargoRemoteQualityProfile?
    public var theaterSharingEnabled: Bool?
    /// The limits a new Theater link gets when the request names none. Older residents serve none.
    public var theaterDefaults: CargoRemoteTheaterDefaults?
    /// Who can open a new Theater link. Nil while the resident has not checked its exposure.
    public var theaterReach: CargoRemoteTheaterReach?
    public var createdTheaterLink: CargoRemoteTheaterLink?
    /// What the command of this reply started (a transfer or job ID), and whether the resident
    /// answered from its idempotency memory (#411). Nil on older residents and for a command that starts no work.
    public var commandResult: CargoRemoteCommandResult?
    /// The resident's title states by TMDB key and IMDb ID. Older residents serve none.
    /// Read it through `titleState(for:)`.
    public var titleStates: [String: CargoTitleState]
    /// The extensions registered on the resident (cargo.ext.v1), sanitized: never a URL or a token.
    /// Nil on older residents. Empty means no extension, so the apps show no extension UI.
    public var extensions: [CargoRemoteExtensionSummary]?
    /// The jobs the extensions report, active first, each tagged with its extension. Nil on older residents.
    public var externalJobs: [CargoRemoteExternalJob]?
    /// The video files in `_Inbox`, with paths inside the Inbox only. Nil on older residents.
    public var inboxItems: [CargoRemoteInboxItem]?
    /// Saved Discover views stored on the resident. Nil on older residents.
    public var savedDiscoverViews: [CargoSavedDiscoverView]?
    /// User-added TMDB TV networks stored on the resident. Nil on older residents.
    public var customTVNetworks: [CargoTVNetwork]?
    /// Followed web list sources that re-import on a schedule (cargo#114). Nil on older residents.
    public var followedListSources: [CargoFollowedListSource]?
    /// The film lists (Criterion, Letterboxd, IMDb). Nil on older residents and before the first fetch.
    public var filmLists: [CargoFilmListData]?
    /// Hardware-matched quality profile for release scoring and quiet upgrades (cargo#103). Nil on older residents.
    public var hardwareQualityProfile: CargoHardwareQualityProfile?
    /// Library movies whose file is below the quality profile, for the Better Version filter (cargo#103). Nil when none, and on older residents.
    public var qualityUpgradeIDs: [String]?

    public init(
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
        subscriptionSchedule: [CargoRemoteSubscriptionSchedule] = [],
        episodeLedger: [CargoRemoteEpisodeLedgerEntry] = [],
        theaterShares: [CargoRemoteTheaterShare] = [],
        playbackProgress: [CargoRemotePlaybackProgress] = [],
        qualityProfile: CargoRemoteQualityProfile? = nil,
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
        self.players = []
        self.qualityProfile = qualityProfile
        self.theaterSharingEnabled = theaterSharingEnabled
        self.titleStates = [:]
    }

    private enum CodingKeys: String, CodingKey {
        case titleStates, personalCatalog, libraryAvailable, libraryDisk, libraryCleanup, fileHealth, pendingLibraryTrash, libraryTrashPlan
        case generatedAt, lastUpdated, putIO, chill, appleTV, disk
        case remoteFolderID, remoteFolderName, canGoBackRemoteFolder
        case transfers, files, mediaFiles, syncJobs, library, shelves, watchlist, history
        case chillSearch, watchlistStatus, watchlistURL, youtube, downloadJobs, youtubeFollows
        case subscriptions, imdbLiteBookmarks, subscriptionSchedule, upcomingEpisodes, episodeLedger, theaterShares, playbackProgress, players, qualityProfile
        case theaterSharingEnabled, theaterDefaults, theaterReach, createdTheaterLink, commandResult
        case extensions, externalJobs, inboxItems, savedDiscoverViews, customTVNetworks, followedListSources, filmLists, hardwareQualityProfile, qualityUpgradeIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        lastUpdated = try c.decode(Date.self, forKey: .lastUpdated)
        putIO = try c.decode(CargoRemoteConnection.self, forKey: .putIO)
        chill = try c.decode(CargoRemoteConnection.self, forKey: .chill)
        appleTV = try c.decodeIfPresent(CargoRemoteConnection.self, forKey: .appleTV)
        youtube = try c.decodeIfPresent(CargoRemoteConnection.self, forKey: .youtube)
        downloadJobs = try c.decodeIfPresent([CargoDownloadJob].self, forKey: .downloadJobs)
        youtubeFollows = try c.decodeIfPresent([CargoYouTubeFollow].self, forKey: .youtubeFollows)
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
        history = try c.decode([CargoRemoteHistoryEntry].self, forKey: .history)
        chillSearch = try c.decode(CargoRemoteSearchState.self, forKey: .chillSearch)
        watchlistStatus = try c.decode(String.self, forKey: .watchlistStatus)
        watchlistURL = try c.decodeIfPresent(String.self, forKey: .watchlistURL)
        subscriptions = try c.decodeIfPresent([CargoRemoteSubscription].self, forKey: .subscriptions) ?? []
        imdbLiteBookmarks = try c.decodeIfPresent([CargoIMDbLiteBookmark].self, forKey: .imdbLiteBookmarks) ?? []
        personalCatalog = try c.decodeIfPresent(CargoPersonalCatalog.self, forKey: .personalCatalog) ?? .init()
        libraryAvailable = try c.decodeIfPresent(Bool.self, forKey: .libraryAvailable)
        libraryDisk = try c.decodeIfPresent(CargoLibraryDiskSummary.self, forKey: .libraryDisk)
        libraryCleanup = try c.decodeIfPresent(CargoCleanupReport.self, forKey: .libraryCleanup)
        fileHealth = try c.decodeIfPresent(CargoFileHealthReport.self, forKey: .fileHealth)
        pendingLibraryTrash = try c.decodeIfPresent([CargoLibraryTrashRequest].self, forKey: .pendingLibraryTrash) ?? []
        libraryTrashPlan = try c.decodeIfPresent(CargoLibraryTrashPlan.self, forKey: .libraryTrashPlan)
        subscriptionSchedule = try c.decodeIfPresent([CargoRemoteSubscriptionSchedule].self, forKey: .subscriptionSchedule) ?? []
        upcomingEpisodes = try c.decodeIfPresent([CargoRemoteSubscriptionSchedule].self, forKey: .upcomingEpisodes)
        episodeLedger = try c.decodeIfPresent([CargoRemoteEpisodeLedgerEntry].self, forKey: .episodeLedger) ?? []
        theaterShares = try c.decodeIfPresent([CargoRemoteTheaterShare].self, forKey: .theaterShares) ?? []
        playbackProgress = try c.decodeIfPresent([CargoRemotePlaybackProgress].self, forKey: .playbackProgress) ?? []
        players = try c.decodeIfPresent([CargoRemotePlayerState].self, forKey: .players) ?? []
        qualityProfile = try c.decodeIfPresent(CargoRemoteQualityProfile.self, forKey: .qualityProfile)
        theaterSharingEnabled = try c.decodeIfPresent(Bool.self, forKey: .theaterSharingEnabled)
        theaterDefaults = try c.decodeIfPresent(CargoRemoteTheaterDefaults.self, forKey: .theaterDefaults)
        theaterReach = try c.decodeIfPresent(CargoRemoteTheaterReach.self, forKey: .theaterReach)
        createdTheaterLink = try c.decodeIfPresent(CargoRemoteTheaterLink.self, forKey: .createdTheaterLink)
        commandResult = try c.decodeIfPresent(CargoRemoteCommandResult.self, forKey: .commandResult)
        titleStates = try c.decodeIfPresent([String: CargoTitleState].self, forKey: .titleStates) ?? [:]
        extensions = try c.decodeIfPresent([CargoRemoteExtensionSummary].self, forKey: .extensions)
        externalJobs = try c.decodeIfPresent([CargoRemoteExternalJob].self, forKey: .externalJobs)
        inboxItems = try c.decodeIfPresent([CargoRemoteInboxItem].self, forKey: .inboxItems)
        savedDiscoverViews = try c.decodeIfPresent([CargoSavedDiscoverView].self, forKey: .savedDiscoverViews)
        customTVNetworks = try c.decodeIfPresent([CargoTVNetwork].self, forKey: .customTVNetworks)
        followedListSources = try c.decodeIfPresent([CargoFollowedListSource].self, forKey: .followedListSources)
        filmLists = try c.decodeIfPresent([CargoFilmListData].self, forKey: .filmLists)
        hardwareQualityProfile = try c.decodeIfPresent(CargoHardwareQualityProfile.self, forKey: .hardwareQualityProfile)
        qualityUpgradeIDs = try c.decodeIfPresent([String].self, forKey: .qualityUpgradeIDs)
    }

    /// The state of one title. The resident's value when it serves one, else the same rules run here.
    public func titleState(for ref: CargoTitleRef) -> CargoTitleState {
        for key in ref.keys {
            if let state = titleStates[key] { return state }
        }
        return titleStates.isEmpty ? computedTitleState(for: ref) : CargoTitleState(ref: ref.title)
    }
}

public enum CargoRemoteTheaterShareStatus: String, Codable, Equatable, Sendable {
    case active
    case expired
    case viewLimitReached
    case revoked
    case fileMissing}

public struct CargoRemoteTheaterShare: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let token: String
    public let shareURL: String
    public let title: String
    public let subtitle: String?
    public let posterURL: String?
    public let status: CargoRemoteTheaterShareStatus
    public let statusLabel: String
    public let createdAt: Date
    public let expiresAt: Date?
    public let maxFullViews: Int?
    public let fullViews: Int
    public let allowDownload: Bool
    public let downloads: Int
    public let maxUniqueViewers: Int?
    public let uniqueViewerCount: Int
    public let blockedViewerAttempts: Int
    public let lastAccessedAt: Date?

    public init(
        id: UUID,
        token: String,
        shareURL: String,
        title: String,
        subtitle: String?,
        posterURL: String?,
        status: CargoRemoteTheaterShareStatus,
        statusLabel: String,
        createdAt: Date,
        expiresAt: Date?,
        maxFullViews: Int?,
        fullViews: Int,
        allowDownload: Bool,
        downloads: Int,
        maxUniqueViewers: Int?,
        uniqueViewerCount: Int,
        blockedViewerAttempts: Int,
        lastAccessedAt: Date?
    ) {
        self.id = id
        self.token = token
        self.shareURL = shareURL
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.status = status
        self.statusLabel = statusLabel
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.maxFullViews = maxFullViews
        self.fullViews = fullViews
        self.allowDownload = allowDownload
        self.downloads = downloads
        self.maxUniqueViewers = maxUniqueViewers
        self.uniqueViewerCount = uniqueViewerCount
        self.blockedViewerAttempts = blockedViewerAttempts
        self.lastAccessedAt = lastAccessedAt
    }
}

/// Who can open a new Theater link. `publicInternet`: anyone with the link. `privateNetwork`: only
/// devices on the resident's private network or Tailscale.
public enum CargoRemoteTheaterReach: String, Codable, Equatable, Sendable {
    case publicInternet = "public"
    case privateNetwork = "private"
}

/// The resident's default limits for a new link. A nil limit means unlimited.
public struct CargoRemoteTheaterDefaults: Codable, Equatable, Sendable {
    public let expiresAfterDays: Int?
    public let maxFullViews: Int?
    public let maxUniqueViewers: Int?
    public let allowDownload: Bool

    public init(expiresAfterDays: Int?, maxFullViews: Int?, maxUniqueViewers: Int?, allowDownload: Bool) {
        self.expiresAfterDays = expiresAfterDays
        self.maxFullViews = maxFullViews
        self.maxUniqueViewers = maxUniqueViewers
        self.allowDownload = allowDownload
    }
}

public struct CargoRemoteTheaterLink: Codable, Equatable, Sendable {
    public let title: String
    public let url: URL

    public init(title: String, url: URL) {
        self.title = title
        self.url = url
    }
}

public struct CargoRemoteEvent: Codable, Equatable, Sendable {
    public let revision: UInt64
    public let changed: Bool
    public let snapshot: CargoRemoteSnapshot?
    /// Names one run of the resident. Revisions start at 0 in each run. Nil on older residents.
    public var epoch: String?
    /// What changed when only players or playback positions changed. The event then has no snapshot.
    /// The resident sends it only to a client that sent the epoch. Nil on older residents.
    public var live: CargoRemoteLiveUpdate?

    public init(
        revision: UInt64, changed: Bool, snapshot: CargoRemoteSnapshot?, epoch: String? = nil,
        live: CargoRemoteLiveUpdate? = nil
    ) {
        self.revision = revision
        self.changed = changed
        self.snapshot = snapshot
        self.epoch = epoch
        self.live = live
    }
}

/// The fields of a snapshot that change while something plays.
public struct CargoRemoteLiveUpdate: Codable, Equatable, Sendable {
    public let players: [CargoRemotePlayerState]
    /// Every saved position. Nil when no position changed since the client's revision.
    public let playbackProgress: [CargoRemotePlaybackProgress]?
    public let lastUpdated: Date?

    public init(
        players: [CargoRemotePlayerState], playbackProgress: [CargoRemotePlaybackProgress]? = nil, lastUpdated: Date? = nil
    ) {
        self.players = players
        self.playbackProgress = playbackProgress
        self.lastUpdated = lastUpdated
    }
}

extension CargoRemoteSnapshot {
    /// This snapshot with the players and the positions of a small event.
    public func applying(_ live: CargoRemoteLiveUpdate) -> CargoRemoteSnapshot {
        var result = self
        result.players = live.players
        if let playbackProgress = live.playbackProgress { result.playbackProgress = playbackProgress }
        if let lastUpdated = live.lastUpdated { result.lastUpdated = lastUpdated }
        return result
    }
}

// MARK: - API envelope and commands

public struct CargoAPIError: Codable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct CargoAPIEnvelope<Payload: Codable & Sendable>: Codable, Sendable {
    public let ok: Bool
    public let requestID: String
    public let data: Payload?
    public let error: CargoAPIError?

    public init(ok: Bool, requestID: String, data: Payload?, error: CargoAPIError?) {
        self.ok = ok
        self.requestID = requestID
        self.data = data
        self.error = error
    }

    public static func success(_ payload: Payload, requestID: String) -> Self {
        Self(ok: true, requestID: requestID, data: payload, error: nil)
    }

    public static func failure(_ error: CargoAPIError, requestID: String) -> Self {
        Self(ok: false, requestID: requestID, data: nil, error: error)
    }
}

public struct CargoAPIHealth: Codable, Equatable, Sendable {
    public let status: String
    public let apiVersion: String
    public let generatedAt: Date
    public var appVersion: String?

    public init(status: String, apiVersion: String, generatedAt: Date, appVersion: String? = nil) {
        self.status = status
        self.apiVersion = apiVersion
        self.generatedAt = generatedAt
        self.appVersion = appVersion
    }
}

public struct CargoAPISearchRequest: Codable, Equatable, Sendable {
    public let query: String

    public init(query: String) {
        self.query = query
    }
}

public enum CargoRemoteCommand: Codable, Equatable, Sendable {
    case editPersonalCatalog(CargoPersonalCatalogChange)
    case prepareLibraryTrash(id: String)
    case confirmLibraryTrash(planID: UUID)
    case cancelLibraryTrash(id: UUID)
    /// Runs the clean-up rule now. It moves each due title to the Trash through the library trash queue.
    case runLibraryCleanup
    /// Fetches the missing subtitles of one library title (the library item ID).
    case fetchLibrarySubtitles(id: String)
    case refresh
    case searchChill(query: String)
    case sendChillResult(id: String)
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
    /// Skips one waiting Inbox job: the resident moves its file to the macOS Trash and removes the job.
    case skipInboxJob(id: UUID)
    /// Organizes or skips one file in the resident's `_Inbox` by its `CargoRemoteInboxItem.id` (a relative
    /// path). The resident accepts an ID only when its current Inbox listing holds it and the file resolves
    /// inside `_Inbox`. Skip moves the file to the macOS Trash.
    case organizeInboxItem(id: String)
    case skipInboxItem(id: String)
    /// Puts the Library movie that this Inbox file replaces in the macOS Trash, then organizes the file in its place.
    case replaceInboxItem(id: String)
    case refreshWatchlist
    case refreshPersonalWatchlist(url: String?)
    case clearFailedJobs
    case clearHistory
    /// Adds a shelf, or replaces the one with the same ID. An empty ID makes a new one.
    case saveShelf(CargoShelf)
    case removeShelf(id: String)
    /// Moves a library title to a shelf. A nil shelf means the built-in Movies or TV Shows folder.
    case moveToShelf(libraryItemID: String, shelfID: String?)
    /// Fix Match: the person picks the TMDB title of a Library title. The resident keeps the pick across rescans
    /// and relaunches, and never runs the title search for that item again. `mediaType` is `movie` or `tv` and
    /// must fit the item kind.
    case setLibraryMatch(libraryItemID: String, tmdbID: Int, mediaType: CargoIMDbLiteMediaType)
    /// Reset Match: forgets the pick. The next lookup searches by the file title again.
    case clearLibraryMatch(libraryItemID: String)
    /// Share a Library title (`libraryItemID`) or, on the resident only, a file path (`filePath`).
    case createTheaterShare(filePath: String?, libraryItemID: String?, season: Int?, episode: Int?, title: String?, expiresAfterDays: Int?, maxFullViews: Int?, maxUniqueViewers: Int?, allowDownload: Bool?)
    case updateTheaterShare(idOrToken: String, expiresAfterDays: Int?, maxFullViews: Int?, maxUniqueViewers: Int?, allowDownload: Bool?)
    case revokeTheaterShare(idOrToken: String)
    case deleteTheaterShare(idOrToken: String)
    /// Sets the poster, year, overview and rating of a Theater link from TMDB. `title` and `year` narrow the search; the link keeps its own title.
    case matchTheaterShare(idOrToken: String, title: String?, year: Int?)
    case refreshTheaterExposure
    case addSeriesSubscription(imdbID: String?, tmdbID: Int?, title: String, year: Int?, backfill: CargoRemoteSubscriptionBackfillPolicy?)
    case refreshSubscriptionSchedule(onlyIfMissing: Bool = false)
    case addFeedSubscription(url: String, title: String, keywords: [String], unwantedKeywords: [String], backfill: CargoRemoteSubscriptionBackfillPolicy?)
    case removeSubscription(id: UUID)
    case setSubscriptionPaused(id: UUID, paused: Bool)
    /// Check now: reads the schedule and the aired episodes of one followed series, or of every series with a nil
    /// ID, and sends the episodes that are due. A paused series is skipped.
    case checkSubscriptions(id: UUID?)
    /// Fetches every film list now, not only the ones that are a week old.
    case refreshFilmLists
    /// Get season: adds each aired episode of the season that Cargo does not know to the ledger as `wanted`, due
    /// now, and sends them through the same fetch as the automatic one (single episodes, never a season pack).
    case getSeason(subscriptionID: UUID, season: Int)
    /// Sets the quality profile of one followed series, or clears it with a nil profile so the series uses the
    /// global profile.
    case setSubscriptionQuality(id: UUID, profile: CargoRemoteQualityProfile?)
    case setEpisodeLedgerState(imdbID: String, season: Int, episode: Int, state: CargoRemoteEpisodeLedgerState)
    /// Downloads one YouTube video to the YouTube shelf. The resident runs one job at a time.
    case youtubeGet(videoID: String)
    /// Follows a YouTube channel (a channel ID or a @handle). The resident downloads its 5 newest uploads, then checks every 3 hours.
    case youtubeFollow(channel: String)
    /// Stops following a channel. Videos already downloaded stay.
    case youtubeUnfollow(channelID: String)

    private enum CodingKeys: String, CodingKey {
        case change
        case type, query, id, url, title, remoteFileID, season, episode, requestID
        case imdbID, tmdbID, year, keywords, unwantedKeywords, backfill, paused, state, onlyIfMissing
        case subscriptionID, profile
        case libraryItemID, idOrToken, expiresAfterDays, maxFullViews, maxUniqueViewers, allowDownload
        case filePath, shelf, shelfID, videoID, channel, channelID, mediaType
    }
    private enum Kind: String, Codable {
        case editPersonalCatalog, prepareLibraryTrash, confirmLibraryTrash, cancelLibraryTrash, runLibraryCleanup, fetchLibrarySubtitles
        case refresh, searchChill, sendChillResult, sendChillRelease, sendWatchlistRelease
        case addTransfer, cancelTransfer, retryTransfer, cleanFinishedTransfers, requestExtraction
        case openRemoteFolder, goBackRemoteFolder, deleteRemoteFile, enqueueLocalSync, organizeLocalJob, skipInboxJob, organizeInboxItem, skipInboxItem, replaceInboxItem, refreshWatchlist, refreshPersonalWatchlist, clearFailedJobs, clearHistory
        case addSeriesSubscription, refreshSubscriptionSchedule, addFeedSubscription, removeSubscription, setSubscriptionPaused, setEpisodeLedgerState
        case refreshFilmLists, checkSubscriptions, getSeason, setSubscriptionQuality
        case createTheaterShare, updateTheaterShare, revokeTheaterShare, deleteTheaterShare, matchTheaterShare, refreshTheaterExposure
        case saveShelf, removeShelf, moveToShelf, setLibraryMatch, clearLibraryMatch
        case youtubeGet, youtubeFollow, youtubeUnfollow
    }

    public init(from decoder: Decoder) throws {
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
        case .runLibraryCleanup: self = .runLibraryCleanup
        case .fetchLibrarySubtitles: self = .fetchLibrarySubtitles(id: try values.decode(String.self, forKey: .id))
        case .refresh: self = .refresh
        case .searchChill: self = .searchChill(query: try values.decode(String.self, forKey: .query))
        case .sendChillResult: self = .sendChillResult(id: try values.decode(String.self, forKey: .id))
        case .sendChillRelease: self = .sendChillRelease(url: try values.decode(String.self, forKey: .url), title: try values.decodeIfPresent(String.self, forKey: .title))
        case .sendWatchlistRelease:
            self = .sendWatchlistRelease(
                imdbID: try values.decode(String.self, forKey: .imdbID),
                url: try values.decode(String.self, forKey: .url),
                title: try values.decode(String.self, forKey: .title),
                requestID: try values.decode(UUID.self, forKey: .requestID)
            )
        case .addTransfer: self = .addTransfer(url: try values.decode(String.self, forKey: .url))
        case .cancelTransfer: self = .cancelTransfer(id: try values.decode(Int.self, forKey: .id))
        case .retryTransfer: self = .retryTransfer(id: try values.decode(Int.self, forKey: .id))
        case .cleanFinishedTransfers: self = .cleanFinishedTransfers
        case .requestExtraction: self = .requestExtraction(remoteFileID: try values.decode(Int.self, forKey: .remoteFileID))
        case .openRemoteFolder: self = .openRemoteFolder(remoteFolderID: try values.decode(Int.self, forKey: .remoteFileID))
        case .goBackRemoteFolder: self = .goBackRemoteFolder
        case .deleteRemoteFile: self = .deleteRemoteFile(remoteFileID: try values.decode(Int.self, forKey: .remoteFileID))
        case .enqueueLocalSync: self = .enqueueLocalSync(remoteFileID: try values.decode(Int.self, forKey: .remoteFileID))
        case .organizeLocalJob: self = .organizeLocalJob(id: try values.decode(UUID.self, forKey: .id))
        case .skipInboxJob: self = .skipInboxJob(id: try values.decode(UUID.self, forKey: .id))
        case .organizeInboxItem: self = .organizeInboxItem(id: try values.decode(String.self, forKey: .id))
        case .skipInboxItem: self = .skipInboxItem(id: try values.decode(String.self, forKey: .id))
        case .replaceInboxItem: self = .replaceInboxItem(id: try values.decode(String.self, forKey: .id))
        case .refreshWatchlist: self = .refreshWatchlist
        case .refreshPersonalWatchlist: self = .refreshPersonalWatchlist(url: try values.decodeIfPresent(String.self, forKey: .url))
        case .clearFailedJobs: self = .clearFailedJobs
        case .clearHistory: self = .clearHistory
        case .youtubeGet:
            self = .youtubeGet(videoID: try values.decode(String.self, forKey: .videoID))
        case .youtubeFollow:
            self = .youtubeFollow(channel: try values.decode(String.self, forKey: .channel))
        case .youtubeUnfollow:
            self = .youtubeUnfollow(channelID: try values.decode(String.self, forKey: .channelID))
        case .saveShelf:
            self = .saveShelf(try values.decode(CargoShelf.self, forKey: .shelf))
        case .removeShelf:
            self = .removeShelf(id: try values.decode(String.self, forKey: .shelfID))
        case .moveToShelf:
            self = .moveToShelf(
                libraryItemID: try values.decode(String.self, forKey: .libraryItemID),
                shelfID: try values.decodeIfPresent(String.self, forKey: .shelfID)
            )
        case .setLibraryMatch:
            self = .setLibraryMatch(
                libraryItemID: try values.decode(String.self, forKey: .libraryItemID),
                tmdbID: try values.decode(Int.self, forKey: .tmdbID),
                mediaType: try values.decode(CargoIMDbLiteMediaType.self, forKey: .mediaType)
            )
        case .clearLibraryMatch:
            self = .clearLibraryMatch(libraryItemID: try values.decode(String.self, forKey: .libraryItemID))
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
        case .updateTheaterShare:
            self = .updateTheaterShare(
                idOrToken: try values.decode(String.self, forKey: .idOrToken),
                expiresAfterDays: try values.decodeIfPresent(Int.self, forKey: .expiresAfterDays),
                maxFullViews: try values.decodeIfPresent(Int.self, forKey: .maxFullViews),
                maxUniqueViewers: try values.decodeIfPresent(Int.self, forKey: .maxUniqueViewers),
                allowDownload: try values.decodeIfPresent(Bool.self, forKey: .allowDownload)
            )
        case .revokeTheaterShare:
            self = .revokeTheaterShare(idOrToken: try values.decode(String.self, forKey: .idOrToken))
        case .deleteTheaterShare:
            self = .deleteTheaterShare(idOrToken: try values.decode(String.self, forKey: .idOrToken))
        case .matchTheaterShare:
            self = .matchTheaterShare(
                idOrToken: try values.decode(String.self, forKey: .idOrToken),
                title: try values.decodeIfPresent(String.self, forKey: .title),
                year: try values.decodeIfPresent(Int.self, forKey: .year)
            )
        case .refreshTheaterExposure:
            self = .refreshTheaterExposure
        case .addSeriesSubscription:
            self = .addSeriesSubscription(
                imdbID: try values.decodeIfPresent(String.self, forKey: .imdbID),
                tmdbID: try values.decodeIfPresent(Int.self, forKey: .tmdbID),
                title: try values.decode(String.self, forKey: .title),
                year: try values.decodeIfPresent(Int.self, forKey: .year),
                backfill: try values.decodeIfPresent(CargoRemoteSubscriptionBackfillPolicy.self, forKey: .backfill)
            )
        case .refreshSubscriptionSchedule:
            self = .refreshSubscriptionSchedule(onlyIfMissing: try values.decodeIfPresent(Bool.self, forKey: .onlyIfMissing) ?? false)
        case .addFeedSubscription:
            self = .addFeedSubscription(
                url: try values.decode(String.self, forKey: .url),
                title: try values.decode(String.self, forKey: .title),
                keywords: try values.decodeIfPresent([String].self, forKey: .keywords) ?? [],
                unwantedKeywords: try values.decodeIfPresent([String].self, forKey: .unwantedKeywords) ?? [],
                backfill: try values.decodeIfPresent(CargoRemoteSubscriptionBackfillPolicy.self, forKey: .backfill)
            )
        case .removeSubscription:
            self = .removeSubscription(id: try values.decode(UUID.self, forKey: .id))
        case .setSubscriptionPaused:
            self = .setSubscriptionPaused(
                id: try values.decode(UUID.self, forKey: .id),
                paused: try values.decode(Bool.self, forKey: .paused)
            )
        case .refreshFilmLists:
            self = .refreshFilmLists
        case .checkSubscriptions:
            self = .checkSubscriptions(id: try values.decodeIfPresent(UUID.self, forKey: .id))
        case .getSeason:
            self = .getSeason(
                subscriptionID: try values.decode(UUID.self, forKey: .subscriptionID),
                season: try values.decode(Int.self, forKey: .season)
            )
        case .setSubscriptionQuality:
            self = .setSubscriptionQuality(
                id: try values.decode(UUID.self, forKey: .id),
                profile: try values.decodeIfPresent(CargoRemoteQualityProfile.self, forKey: .profile)
            )
        case .setEpisodeLedgerState:
            self = .setEpisodeLedgerState(
                imdbID: try values.decode(String.self, forKey: .imdbID),
                season: try values.decode(Int.self, forKey: .season),
                episode: try values.decode(Int.self, forKey: .episode),
                state: try values.decode(CargoRemoteEpisodeLedgerState.self, forKey: .state)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        func type(_ kind: Kind) throws { try values.encode(kind, forKey: .type) }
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
        case .runLibraryCleanup: try type(.runLibraryCleanup)
        case .fetchLibrarySubtitles(let id): try type(.fetchLibrarySubtitles); try values.encode(id, forKey: .id)
        case .refresh: try type(.refresh)
        case .searchChill(let query): try type(.searchChill); try values.encode(query, forKey: .query)
        case .sendChillResult(let id): try type(.sendChillResult); try values.encode(id, forKey: .id)
        case .sendChillRelease(let url, let title): try type(.sendChillRelease); try values.encode(url, forKey: .url); try values.encodeIfPresent(title, forKey: .title)
        case .sendWatchlistRelease(let imdbID, let url, let title, let requestID):
            try type(.sendWatchlistRelease)
            try values.encode(imdbID, forKey: .imdbID)
            try values.encode(url, forKey: .url)
            try values.encode(title, forKey: .title)
            try values.encode(requestID, forKey: .requestID)
        case .addTransfer(let url): try type(.addTransfer); try values.encode(url, forKey: .url)
        case .cancelTransfer(let id): try type(.cancelTransfer); try values.encode(id, forKey: .id)
        case .retryTransfer(let id): try type(.retryTransfer); try values.encode(id, forKey: .id)
        case .cleanFinishedTransfers: try type(.cleanFinishedTransfers)
        case .requestExtraction(let id): try type(.requestExtraction); try values.encode(id, forKey: .remoteFileID)
        case .openRemoteFolder(let id): try type(.openRemoteFolder); try values.encode(id, forKey: .remoteFileID)
        case .goBackRemoteFolder: try type(.goBackRemoteFolder)
        case .deleteRemoteFile(let id): try type(.deleteRemoteFile); try values.encode(id, forKey: .remoteFileID)
        case .enqueueLocalSync(let id): try type(.enqueueLocalSync); try values.encode(id, forKey: .remoteFileID)
        case .organizeLocalJob(let id): try type(.organizeLocalJob); try values.encode(id, forKey: .id)
        case .skipInboxJob(let id): try type(.skipInboxJob); try values.encode(id, forKey: .id)
        case .organizeInboxItem(let id): try type(.organizeInboxItem); try values.encode(id, forKey: .id)
        case .skipInboxItem(let id): try type(.skipInboxItem); try values.encode(id, forKey: .id)
        case .replaceInboxItem(let id): try type(.replaceInboxItem); try values.encode(id, forKey: .id)
        case .refreshWatchlist: try type(.refreshWatchlist)
        case .refreshPersonalWatchlist(let url): try type(.refreshPersonalWatchlist); try values.encodeIfPresent(url, forKey: .url)
        case .clearFailedJobs: try type(.clearFailedJobs)
        case .clearHistory: try type(.clearHistory)
        case .youtubeGet(let videoID):
            try type(.youtubeGet)
            try values.encode(videoID, forKey: .videoID)
        case .youtubeFollow(let channel):
            try type(.youtubeFollow)
            try values.encode(channel, forKey: .channel)
        case .youtubeUnfollow(let channelID):
            try type(.youtubeUnfollow)
            try values.encode(channelID, forKey: .channelID)
        case .saveShelf(let shelf):
            try type(.saveShelf)
            try values.encode(shelf, forKey: .shelf)
        case .removeShelf(let id):
            try type(.removeShelf)
            try values.encode(id, forKey: .shelfID)
        case .moveToShelf(let libraryItemID, let shelfID):
            try type(.moveToShelf)
            try values.encode(libraryItemID, forKey: .libraryItemID)
            try values.encodeIfPresent(shelfID, forKey: .shelfID)
        case .setLibraryMatch(let libraryItemID, let tmdbID, let mediaType):
            try type(.setLibraryMatch)
            try values.encode(libraryItemID, forKey: .libraryItemID)
            try values.encode(tmdbID, forKey: .tmdbID)
            try values.encode(mediaType, forKey: .mediaType)
        case .clearLibraryMatch(let libraryItemID):
            try type(.clearLibraryMatch)
            try values.encode(libraryItemID, forKey: .libraryItemID)
        case .createTheaterShare(let filePath, let id, let season, let episode, let title, let days, let views, let viewers, let download):
            try type(.createTheaterShare)
            try values.encodeIfPresent(filePath, forKey: .filePath)
            try values.encodeIfPresent(id, forKey: .libraryItemID)
            try values.encodeIfPresent(season, forKey: .season)
            try values.encodeIfPresent(episode, forKey: .episode)
            try values.encodeIfPresent(title, forKey: .title)
            try values.encodeIfPresent(days, forKey: .expiresAfterDays)
            try values.encodeIfPresent(views, forKey: .maxFullViews)
            try values.encodeIfPresent(viewers, forKey: .maxUniqueViewers)
            try values.encodeIfPresent(download, forKey: .allowDownload)
        case .updateTheaterShare(let idOrToken, let days, let views, let viewers, let download):
            try type(.updateTheaterShare)
            try values.encode(idOrToken, forKey: .idOrToken)
            try values.encodeIfPresent(days, forKey: .expiresAfterDays)
            try values.encodeIfPresent(views, forKey: .maxFullViews)
            try values.encodeIfPresent(viewers, forKey: .maxUniqueViewers)
            try values.encodeIfPresent(download, forKey: .allowDownload)
        case .revokeTheaterShare(let idOrToken):
            try type(.revokeTheaterShare)
            try values.encode(idOrToken, forKey: .idOrToken)
        case .deleteTheaterShare(let idOrToken):
            try type(.deleteTheaterShare)
            try values.encode(idOrToken, forKey: .idOrToken)
        case .matchTheaterShare(let idOrToken, let title, let year):
            try type(.matchTheaterShare)
            try values.encode(idOrToken, forKey: .idOrToken)
            try values.encodeIfPresent(title, forKey: .title)
            try values.encodeIfPresent(year, forKey: .year)
        case .refreshTheaterExposure:
            try type(.refreshTheaterExposure)
        case .addSeriesSubscription(let imdbID, let tmdbID, let title, let year, let backfill):
            try type(.addSeriesSubscription)
            try values.encodeIfPresent(imdbID, forKey: .imdbID)
            try values.encodeIfPresent(tmdbID, forKey: .tmdbID)
            try values.encode(title, forKey: .title)
            try values.encodeIfPresent(year, forKey: .year)
            try values.encodeIfPresent(backfill, forKey: .backfill)
        case .refreshSubscriptionSchedule(let onlyIfMissing):
            try type(.refreshSubscriptionSchedule)
            if onlyIfMissing { try values.encode(true, forKey: .onlyIfMissing) }
        case .addFeedSubscription(let url, let title, let keywords, let unwantedKeywords, let backfill):
            try type(.addFeedSubscription)
            try values.encode(url, forKey: .url)
            try values.encode(title, forKey: .title)
            try values.encode(keywords, forKey: .keywords)
            try values.encode(unwantedKeywords, forKey: .unwantedKeywords)
            try values.encodeIfPresent(backfill, forKey: .backfill)
        case .removeSubscription(let id):
            try type(.removeSubscription)
            try values.encode(id, forKey: .id)
        case .setSubscriptionPaused(let id, let paused):
            try type(.setSubscriptionPaused)
            try values.encode(id, forKey: .id)
            try values.encode(paused, forKey: .paused)
        case .refreshFilmLists:
            try type(.refreshFilmLists)
        case .checkSubscriptions(let id):
            try type(.checkSubscriptions)
            try values.encodeIfPresent(id, forKey: .id)
        case .getSeason(let subscriptionID, let season):
            try type(.getSeason)
            try values.encode(subscriptionID, forKey: .subscriptionID)
            try values.encode(season, forKey: .season)
        case .setSubscriptionQuality(let id, let profile):
            try type(.setSubscriptionQuality)
            try values.encode(id, forKey: .id)
            try values.encodeIfPresent(profile, forKey: .profile)
        case .setEpisodeLedgerState(let imdbID, let season, let episode, let state):
            try type(.setEpisodeLedgerState)
            try values.encode(imdbID, forKey: .imdbID)
            try values.encode(season, forKey: .season)
            try values.encode(episode, forKey: .episode)
            try values.encode(state, forKey: .state)
        }
    }
}

// MARK: - Pairing

public struct CargoPairingLink: Equatable, Sendable {
    public let serverURL: String
    public let token: String

    public init(serverURL: String, token: String) {
        self.serverURL = serverURL
        self.token = token
    }

    public init?(parsing string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(parsing: url)
    }

    public init?(parsing url: URL) {
        guard url.scheme?.lowercased() == "cargo", url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let serverURL = items.first(where: { $0.name == "url" })?.value, !serverURL.isEmpty,
              let token = items.first(where: { $0.name == "token" })?.value, !token.isEmpty else { return nil }
        self.serverURL = serverURL
        self.token = token
    }

    public var urlString: String {
        var components = URLComponents()
        components.scheme = "cargo"
        components.host = "pair"
        components.queryItems = [URLQueryItem(name: "url", value: serverURL), URLQueryItem(name: "token", value: token)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? "cargo://pair"
    }
}

/// The question a client asks before an opened pairing link connects (cargo#381).
/// A link from a message or a web page must never change the paired resident
/// without a tap. The question names the host the link points to, and the
/// current resident when the device is already paired.
public struct CargoPairingLinkConfirmation: Equatable, Sendable, Identifiable {
    public let link: CargoPairingLink
    /// The host of the link, with its port when it has one.
    public let host: String
    /// The paired resident: its name and host. Nil when the device is not paired.
    public let currentResident: String?
    /// True when the link points to the host the device is paired with now.
    public let isSameHost: Bool
    public let title: String
    public let message: String

    public var id: String { link.urlString }

    /// Nil when the link has no http or https address with a host.
    /// - Parameters:
    ///   - device: The word for this device in the message, for example "iPhone".
    ///   - currentAddress: The saved resident address. Nil or empty when not paired.
    ///   - currentName: The saved resident name, if the device knows it.
    public init?(link: CargoPairingLink, device: String, currentAddress: String?, currentName: String?) {
        guard let host = Self.hostLabel(link.serverURL) else { return nil }
        self.link = link
        self.host = host
        let currentHost = currentAddress.flatMap(Self.hostLabel)
        let name = currentName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let currentHost {
            currentResident = name.isEmpty ? currentHost : "\(name) (\(currentHost))"
        } else {
            currentResident = nil
        }
        isSameHost = currentHost?.lowercased() == host.lowercased()
        switch currentResident {
        case nil:
            title = "Pair with \(host)?"
            message = "This \(device) will connect to the Cargo resident at \(host). Only pair with a Mac you own."
        case let current? where isSameHost:
            title = "Pair with \(host) again?"
            message = "This \(device) is paired with \(current). The link replaces the saved token."
        case let current?:
            title = "Pair with \(host)?"
            message = "This \(device) is paired with \(current). Pairing with \(host) replaces it. Only pair with a Mac you own."
        }
    }

    /// "host" or "host:port" of an http or https address.
    static func hostLabel(_ address: String) -> String? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}

// MARK: - HTTP client

public final class CargoRemoteAPIClient: @unchecked Sendable {
    public enum ClientError: LocalizedError, Equatable, Sendable {
        case invalidResponse
        case invalidRequest
        case api(CargoAPIError)
        case malformedResponse

        public var errorDescription: String? {
            switch self {
            case .invalidResponse: "Cargo returned an invalid HTTP response."
            case .invalidRequest: "Cargo title key is invalid."
            case .api(let error): error.message
            case .malformedResponse: "Cargo returned malformed API data."
            }
        }
    }

    public let baseURL: URL
    private let token: String
    private let clientID: UUID?
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseURL: URL, token: String, clientID: UUID? = nil, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.clientID = clientID
        self.session = session
        self.encoder = JSONEncoder()
        // The resident decodes dates as ISO 8601. The default encoder writes
        // numbers, and the resident refused every player state with 400.
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    public static func discover(at baseURL: URL, session: URLSession = .shared) async throws -> CargoRemoteDiscovery {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/discovery"))
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 300 else { throw ClientError.invalidResponse }
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(CargoAPIEnvelope<CargoRemoteDiscovery>.self, from: data)
        guard envelope.ok, let discovery = envelope.data, discovery.service == "Cargo" else { throw ClientError.malformedResponse }
        return discovery
    }

    public func health() async throws -> CargoAPIHealth {
        try await request(url: baseURL.appendingPathComponent("v1/health"), timeout: 5)
    }
    public func connectionMetrics() async throws -> CargoConnectionMetrics {
        try await request(url: baseURL.appendingPathComponent("v1/connection/metrics"), timeout: 5)
    }
    public func snapshot() async throws -> CargoRemoteSnapshot { try await get("v1/state") }
    public func presence() async throws -> CargoRemotePresence { try await get("v1/presence") }
    /// Reads the event feed. With `wait` (whole seconds), a resident that knows the long poll holds
    /// the request until the revision moves or the time ends. An older resident ignores `wait` and
    /// answers at once. The request timeout grows with `wait`, so the hold never times out the call.
    ///
    /// Send `epoch` from the last event only while you hold a snapshot. The resident then answers a player or
    /// position change with a small `live` update instead of a whole snapshot.
    public func events(since: UInt64? = nil, wait: Int? = nil, epoch: String? = nil) async throws -> CargoRemoteEvent {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/events"), resolvingAgainstBaseURL: false)
        var items: [URLQueryItem] = []
        if let since { items.append(URLQueryItem(name: "since", value: String(since))) }
        let seconds = max(wait ?? 0, 0)
        if seconds > 0 { items.append(URLQueryItem(name: "wait", value: String(seconds))) }
        if let epoch { items.append(URLQueryItem(name: "epoch", value: epoch)) }
        if !items.isEmpty { components?.queryItems = items }
        guard let url = components?.url else { throw ClientError.invalidResponse }
        return try await request(url: url, timeout: TimeInterval(seconds + 10))
    }

    public func registerPresence(_ registration: CargoRemotePresenceRegistration) async throws -> CargoRemotePresence {
        try await post("v1/presence/register", body: registration, timeout: 5)
    }

    public func heartbeatPresence(clientID: UUID) async throws -> CargoRemotePresence {
        try await post("v1/presence/heartbeat", body: CargoRemotePresenceHeartbeat(id: clientID), timeout: 5)
    }

    public func unregisterPresence(clientID: UUID) async throws -> CargoRemotePresence {
        try await post("v1/presence/unregister", body: CargoRemotePresenceHeartbeat(id: clientID), timeout: 5)
    }

    public func search(query: String) async throws -> CargoRemoteSearchState {
        try await post("v1/discover/search", body: CargoAPISearchRequest(query: query))
    }

    /// Searches YouTube through the resident. A YouTube link returns its one video.
    public func searchYouTube(query: String) async throws -> CargoYouTubeSearchState {
        try await post("v1/youtube/search", body: CargoAPISearchRequest(query: query))
    }

    /// The details of one YouTube video. The resident caches the answer for 24 hours.
    public func youtubeVideo(videoID: String) async throws -> CargoYouTubeVideoDetail {
        guard CargoYouTubeLink.isValidID(videoID) else { throw ClientError.invalidRequest }
        return try await post("v1/youtube/video", body: CargoYouTubeVideoRequest(videoID: videoID))
    }

    /// The IMDb trivia of a title. The resident reads the IMDb page and caches the answer for 7 days
    /// (1 hour after a failed read). A read can wait behind other titles, so the timeout is long.
    public func titleTrivia(imdbID: String, refresh: Bool = false) async throws -> CargoTitleTrivia {
        let request = CargoTitleTriviaRequest(imdbID: imdbID, refresh: refresh ? true : nil)
        guard let valid = request.validIMDbID else { throw ClientError.invalidRequest }
        return try await post(
            String(CargoTitleTriviaRequest.path.dropFirst()),
            body: CargoTitleTriviaRequest(imdbID: valid, refresh: request.refresh), timeout: 90
        )
    }

    /// The IMDb movie connections of a title. The resident reads the IMDb page and caches the answer for
    /// 7 days (1 hour after a failed read). A read can wait behind other titles, so the timeout is long.
    public func titleConnections(imdbID: String, refresh: Bool = false) async throws -> CargoTitleConnections {
        let request = CargoTitleConnectionsRequest(imdbID: imdbID, refresh: refresh ? true : nil)
        guard let valid = request.validIMDbID else { throw ClientError.invalidRequest }
        return try await post(
            String(CargoTitleConnectionsRequest.path.dropFirst()),
            body: CargoTitleConnectionsRequest(imdbID: valid, refresh: request.refresh), timeout: 90
        )
    }

    /// Searches OpenSubtitles through the resident for one Library file (cargo#481).
    /// Nil language: the resident's subtitle setting. A hash and a name search can take a while.
    public func searchSubtitles(_ target: CargoSubtitleTarget, language: String? = nil) async throws -> CargoSubtitleSearchResult {
        guard target.isValid else { throw ClientError.invalidRequest }
        return try await post(
            String(CargoSubtitleSearchRequest.path.dropFirst()),
            body: CargoSubtitleSearchRequest(target: target, language: language), timeout: 60
        )
    }

    /// Gets one search result. The resident saves it next to the media file.
    public func getSubtitle(_ target: CargoSubtitleTarget, fileID: Int, language: String?) async throws -> CargoSubtitleGetResult {
        let request = CargoSubtitleGetRequest(target: target, fileID: fileID, language: language)
        guard request.isValid else { throw ClientError.invalidRequest }
        return try await post(String(CargoSubtitleGetRequest.path.dropFirst()), body: request, timeout: 60)
    }

    /// Searches and gets the best result in one call (cargo#525). The resident saves it
    /// next to the media file. Nil language: the resident's subtitle setting.
    public func bestSubtitle(_ target: CargoSubtitleTarget, language: String?) async throws -> CargoSubtitleBestResult {
        let request = CargoSubtitleBestRequest(target: target, language: language)
        guard request.isValid else { throw ClientError.invalidRequest }
        return try await post(String(CargoSubtitleBestRequest.path.dropFirst()), body: request, timeout: 60)
    }

    /// One channel and one page of its uploads. Pass the token of the last page to read the next one.
    public func youtubeChannel(_ channel: String, pageToken: String? = nil) async throws -> CargoYouTubeChannelPage {
        guard CargoYouTubeChannelRef(channel) != nil else { throw ClientError.invalidRequest }
        return try await post("v1/youtube/channel", body: CargoYouTubeChannelRequest(channel: channel, pageToken: pageToken))
    }

    /// The Discover rows. `refresh` asks the resident to read the feeds again.
    public func youtubeDiscover(row: String? = nil, refresh: Bool = false) async throws -> CargoYouTubeDiscoverState {
        try await post("v1/youtube/discover", body: CargoYouTubeDiscoverRequest(row: row, refresh: refresh))
    }

    /// Feedback on one video: Not Interested, Fewer from This Channel or More Like This.
    /// The answer is the new mix.
    @discardableResult
    public func youtubeFeedback(videoID: String, action: CargoYouTubeFeedbackAction) async throws -> CargoYouTubeDiscoverState {
        try await post("v1/youtube/feedback", body: CargoYouTubeFeedbackRequest(videoID: videoID, action: action))
    }

    /// The Discover seeds: list, add, edit or remove.
    public func youtubeSeeds(_ request: CargoYouTubeSeedRequest) async throws -> CargoYouTubeSeedList {
        try await post("v1/youtube/seeds", body: request)
    }

    /// The year in review of the viewing diary (#106). Hours and genres need the SSD copy, so the resident computes it.
    public func yearInReview(year: Int) async throws -> CargoYearInReview {
        guard CargoViewingDiary.years.contains(year) else { throw ClientError.invalidRequest }
        return try await post("v1/diary/year", body: CargoYearInReviewRequest(year: year))
    }

    public func imdbLiteTitle(key: String) async throws -> CargoIMDbLiteTitle {
        guard let normalizedKey = CargoIMDbLiteKey.normalized(key) else {
            throw ClientError.invalidRequest
        }
        return try await post("v1/imdb-lite/title", body: CargoIMDbLiteTitleRequest(key: normalizedKey))
    }

    public func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        guard tmdbID > 0, season > 0 else {
            throw ClientError.invalidRequest
        }
        return try await post("v1/imdb-lite/season", body: CargoIMDbLiteSeasonRequest(tmdbID: tmdbID, season: season))
    }

    public func searchIMDbLite(
        query: String,
        mediaType: CargoIMDbLiteMediaType = .all,
        companyID: Int? = nil,
        genreID: Int? = nil,
        page: Int = 1
    ) async throws -> CargoIMDbLiteSearchPage {
        try await searchIMDbLite(.init(query: query, mediaType: mediaType, companyID: companyID, genreID: genreID, page: page))
    }

    public func searchIMDbLite(_ request: CargoIMDbLiteSearchRequest) async throws -> CargoIMDbLiteSearchPage {
        guard let search = request.validated() else { throw ClientError.invalidRequest }
        return try await post("v1/imdb-lite/search", body: search)
    }

    public func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        try await post("v1/imdb-lite/genres", body: [String: String]())
    }

    public func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest = .init()) async throws -> CargoIMDbLiteSearchPage {
        guard request.isValid else { throw ClientError.invalidRequest }
        return try await post("v1/imdb-lite/recent", body: request)
    }

    public func searchIMDbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw ClientError.invalidRequest }
        return try await post("v1/imdb-lite/companies", body: CargoAPISearchRequest(query: query))
    }

    public func imdbLitePerson(id: Int) async throws -> CargoIMDbLitePerson {
        guard id > 0 else { throw ClientError.invalidRequest }
        return try await post("v1/imdb-lite/person", body: CargoIMDbLitePersonRequest(id: id))
    }

    public func imdbLiteTrending(page: Int = 1, showWatched: Bool? = nil) async throws -> CargoIMDbLiteSearchPage {
        guard page > 0 else { throw ClientError.invalidRequest }
        return try await post("v1/imdb-lite/trending", body: CargoIMDbLiteTrendingRequest(page: page, showWatched: showWatched))
    }

    public func searchIMDbLitePeople(query: String, page: Int = 1) async throws -> CargoIMDbLitePeoplePage {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, page > 0 else { throw ClientError.invalidRequest }
        return try await post("v1/imdb-lite/people", body: CargoIMDbLitePeopleRequest(query: query, page: page))
    }

    public func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest) async throws -> CargoRemoteSnapshot {
        guard let key = CargoIMDbLiteKey.normalized(request.key), key == request.key else {
            throw ClientError.invalidRequest
        }
        if request.isSaved {
            guard request.title?.id == key else { throw ClientError.invalidRequest }
        } else if request.title != nil {
            throw ClientError.invalidRequest
        }
        return try await post("v1/imdb-lite/bookmark", body: request)
    }

    public func createPlaybackSession(
        itemID: String,
        season: Int? = nil,
        episode: Int? = nil,
        capabilities: CargoPlaybackCapabilities? = nil,
        audioTrack: Int? = nil
    ) async throws -> CargoRemotePlaybackSession {
        var playback: CargoRemotePlaybackSession = try await post(
            "v1/playback/sessions",
            body: CargoRemotePlaybackSessionRequest(
                libraryItemID: itemID, season: season, episode: episode, capabilities: capabilities,
                audioTrack: audioTrack
            )
        )

        // The resident returns only a relative playback route. Resolve it on
        // the paired host so a malformed response cannot redirect AVPlayer.
        guard let components = URLComponents(string: playback.playbackURL),
              components.scheme == nil,
              components.host == nil,
              components.path.hasPrefix("/v1/playback/stream/"),
              let queryItems = components.queryItems,
              queryItems.count == 1,
              queryItems[0].name == "session",
              queryItems[0].value == playback.id,
              let resolvedURL = URL(string: playback.playbackURL, relativeTo: baseURL)?.absoluteURL,
              resolvedURL.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              resolvedURL.host?.lowercased() == baseURL.host?.lowercased(),
              resolvedURL.port == baseURL.port else {
            throw ClientError.malformedResponse
        }
        playback.playbackURL = resolvedURL.absoluteString
        return playback
    }

    public func revokePlaybackSession(id: String) async throws {
        let payload = CargoRemotePlaybackSessionRevocation(id: id)
        let _: CargoRemotePlaybackSessionRevocation = try await post("v1/playback/sessions/revoke", body: payload)
    }

    /// Sends a player failure to the resident log.
    public func reportPlaybackError(_ report: CargoPlaybackErrorReport) async throws {
        let _: CargoPlaybackErrorReport = try await post("v1/playback/errors", body: report)
    }

    /// Sends the player's buffer, measured rate and stalls to the resident.
    public func reportPlaybackHealth(_ report: CargoPlaybackHealthReport) async throws {
        let _: CargoPlaybackHealthReport = try await post("v1/playback/health", body: report, timeout: 5)
    }

    public func updatePlaybackProgress(
        _ update: CargoRemotePlaybackProgressUpdate
    ) async throws -> CargoRemotePlaybackProgressUpdateResult {
        try await post("v1/playback/progress", body: update)
    }

    /// Keys of commands whose outcome is unknown, shared by every client in this process (#411).
    private static let retryKeys = CargoRetryKeys()

    /// Sends one command. A command that adds work (`needsIdempotencyKey`) carries an idempotency key.
    /// After a timeout or a lost connection the same command sent again reuses the key, so the
    /// resident starts the work once. An old resident ignores the key.
    public func execute(_ command: CargoRemoteCommand) async throws -> CargoRemoteSnapshot {
        let key = Self.retryKeys.key(for: command)
        do {
            let snapshot: CargoRemoteSnapshot = try await post(
                "v1/commands", body: CargoRemoteCommandRequest(command, idempotencyKey: key)
            )
            Self.retryKeys.finish(command)
            return snapshot
        } catch let error as ClientError {
            if case .api = error { Self.retryKeys.finish(command) }
            throw error
        }
    }

    // MARK: Extensions (cargo.ext.v1)

    /// The registered extensions. Registration and removal are local to the resident Mac.
    public func extensions() async throws -> [CargoRemoteExtensionSummary] {
        try await get("v1/extensions")
    }

    public func extensionJobs() async throws -> [CargoRemoteExternalJob] {
        try await get("v1/extensions/jobs")
    }

    public func extensionCatalog(
        extensionID: String, catalogID: String, request: CargoExtensionCatalogRequest
    ) async throws -> CargoExtensionCatalogResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(catalogID) else { throw ClientError.invalidRequest }
        return try await post("v1/extensions/\(extensionID)/catalogs/\(catalogID)", body: request, timeout: 20)
    }

    public func extensionActionOptions(
        extensionID: String, actionID: String, title: CargoExtensionTitleRef
    ) async throws -> CargoExtensionOptionsResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(actionID) else { throw ClientError.invalidRequest }
        return try await post(
            "v1/extensions/\(extensionID)/actions/\(actionID)/options",
            body: CargoExtensionOptionsRequest(title: title), timeout: 20
        )
    }

    public func runExtensionAction(
        extensionID: String, actionID: String, request: CargoExtensionRunRequest
    ) async throws -> CargoExtensionRunResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(actionID) else { throw ClientError.invalidRequest }
        return try await post("v1/extensions/\(extensionID)/actions/\(actionID)/run", body: request, timeout: 20)
    }

    public func performExtensionJobAction(
        extensionID: String, jobID: String, action: CargoExtensionJobAction
    ) async throws -> CargoExtensionJobActionResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(jobID) else { throw ClientError.invalidRequest }
        return try await post(
            "v1/extensions/\(extensionID)/jobs/\(jobID)/action",
            body: CargoExtensionJobActionRequest(action: action), timeout: 20
        )
    }

    // MARK: Player channel

    /// A screen posts its own state. The resident takes the screen ID from the client header.
    public func postPlayerState(_ state: CargoRemotePlayerState) async throws -> CargoRemotePlayerState {
        try await post("v1/players/state", body: state)
    }

    /// A screen tells the resident that it is no longer a screen, for example
    /// when the iPhone player closes. The resident drops its state and queue.
    public func withdrawPlayerState() async throws {
        let _: CargoRemotePlayerWithdrawal = try await post("v1/players/state/withdraw", body: CargoRemotePlayerWithdrawal(), timeout: 5)
    }

    public func players() async throws -> [CargoRemotePlayerState] { try await get("v1/players") }

    /// What to watch tonight, from the unwatched titles on the SSD (`POST /v1/tonight`, the same
    /// route as `cargoctl tonight`).
    public func tonight(_ request: CargoTonightRequest) async throws -> CargoTonightResult {
        try await post("v1/tonight", body: request)
    }

    /// A controller sends one command to one screen.
    public func sendPlayerCommand(
        target: UUID,
        action: CargoRemotePlayerAction,
        issuedByName: String? = nil
    ) async throws -> CargoRemotePlayerCommand {
        try await post(
            "v1/players/commands",
            body: CargoRemotePlayerCommandRequest(target: target, action: action, issuedByName: issuedByName)
        )
    }

    /// The receipts of the recent player commands: pending, delivered or expired.
    public func playerCommandReceipts() async throws -> [CargoRemotePlayerCommandReceipt] {
        try await get("v1/players/commands")
    }

    /// A screen long-polls for its next command. Pass the ID of the last command
    /// it handled as `after`: the resident keeps a delivered command until then.
    /// Returns nil when `wait` seconds (at most 25) pass with nothing queued.
    public func nextPlayerCommand(after: UUID? = nil, wait: Int = 25) async throws -> CargoRemotePlayerCommand? {
        let seconds = min(max(wait, 0), 25)
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/players/commands/next"), resolvingAgainstBaseURL: false)
        var items = [URLQueryItem(name: "wait", value: String(seconds))]
        if let after { items.append(URLQueryItem(name: "after", value: after.uuidString.lowercased())) }
        components?.queryItems = items
        guard let url = components?.url else { throw ClientError.invalidResponse }
        let next: CargoRemotePlayerNextCommand = try await request(url: url, timeout: TimeInterval(seconds) + 15)
        return next.command
    }

    /// A call that carries no token, for the public pairing routes.
    static func publicPost<Body: Encodable & Sendable, Payload: Codable & Sendable>(
        _ baseURL: URL, _ path: String, body: Body, session: URLSession
    ) async throws -> Payload {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        let envelope: CargoAPIEnvelope<Payload>
        do { envelope = try decoder.decode(CargoAPIEnvelope<Payload>.self, from: data) }
        catch { throw ClientError.malformedResponse }
        guard http.statusCode < 300, envelope.ok, let payload = envelope.data else {
            throw ClientError.api(envelope.error ?? CargoAPIError(code: "invalid_response", message: "Cargo returned an unsuccessful response."))
        }
        return payload
    }

    func get<Payload: Codable & Sendable>(_ path: String) async throws -> Payload {
        try await request(url: baseURL.appendingPathComponent(path))
    }

    func post<Body: Encodable & Sendable, Payload: Codable & Sendable>(
        _ path: String, body: Body, timeout: TimeInterval? = nil
    ) async throws -> Payload {
        try await request(url: baseURL.appendingPathComponent(path), method: "POST", body: encoder.encode(body), timeout: timeout)
    }

    private func request<Payload: Codable & Sendable>(url: URL, method: String = "GET", body: Data? = nil, timeout: TimeInterval? = nil) async throws -> Payload {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let clientID {
            request.setValue(clientID.uuidString, forHTTPHeaderField: "X-Cargo-Client-ID")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        let envelope: CargoAPIEnvelope<Payload>
        do { envelope = try decoder.decode(CargoAPIEnvelope<Payload>.self, from: data) }
        catch { throw ClientError.malformedResponse }
        guard http.statusCode < 300, envelope.ok, let payload = envelope.data else {
            throw ClientError.api(envelope.error ?? CargoAPIError(code: "invalid_response", message: "Cargo returned an unsuccessful response."))
        }
        return payload
    }

}

public struct CargoIMDbLiteTitleRequest: Codable, Sendable {
    public let key: String
    public init(key: String) { self.key = key }
}

public struct CargoIMDbLitePersonRequest: Codable, Sendable {
    public let id: Int
    public init(id: Int) { self.id = id }
}

public struct CargoIMDbLiteTrendingRequest: Codable, Sendable {
    public let page: Int
    public var showWatched: Bool?
    public init(page: Int, showWatched: Bool?) {
        self.page = page
        self.showWatched = showWatched
    }
}

public struct CargoIMDbLitePeopleRequest: Codable, Sendable {
    public let query: String
    public let page: Int
    public init(query: String, page: Int) {
        self.query = query
        self.page = page
    }
}
