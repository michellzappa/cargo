import Foundation

/// One identity for a movie, a series or one episode. Every surface that shows a title builds a ref
/// and asks the same questions of it. A ref holds IMDb and TMDB IDs when it knows both, and two refs
/// are the same title when either ID matches.
public struct CargoTitleRef: Codable, Hashable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let tmdbID: Int?
    public let imdbID: String?
    public let season: Int?
    public let episode: Int?

    /// Nil when the media type is `.all` or no ID is valid.
    public init?(
        mediaType: CargoIMDbLiteMediaType, tmdbID: Int?, imdbID: String?, season: Int? = nil, episode: Int? = nil
    ) {
        let imdb = CargoIMDbLiteKey.normalized(imdbID).flatMap { $0.hasPrefix("tt") ? $0 : nil }
        let tmdb = tmdbID.flatMap { $0 > 0 ? $0 : nil }
        guard mediaType != .all, tmdb != nil || imdb != nil else { return nil }
        self.mediaType = mediaType
        self.tmdbID = tmdb
        self.imdbID = imdb
        self.season = season
        self.episode = episode
    }

    /// The typed TMDB key, such as `tmdb:movie:603`.
    public var tmdbKey: String? { tmdbID.map { "tmdb:\(mediaType.rawValue):\($0)" } }

    /// The stable key for dictionaries. The TMDB key wins, else the IMDb ID.
    public var key: String { tmdbKey ?? imdbID ?? "" }

    /// Every key the title goes by, for lookups.
    public var keys: [String] { [tmdbKey, imdbID].compactMap { $0 } }

    /// The same title without season and episode.
    public var title: CargoTitleRef {
        CargoTitleRef(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID) ?? self
    }

    public func withEpisode(season: Int, episode: Int) -> CargoTitleRef {
        CargoTitleRef(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID, season: season, episode: episode) ?? self
    }

    /// True when both refs name the same title. IDs reconcile across sources: a ref with only an IMDb ID
    /// matches a ref with that IMDb ID and a TMDB ID. Episodes must be equal.
    public func matches(_ other: CargoTitleRef) -> Bool {
        guard mediaType == other.mediaType, season == other.season, episode == other.episode else { return false }
        if let tmdbID, tmdbID == other.tmdbID { return true }
        if let imdbID, imdbID == other.imdbID { return true }
        return false
    }

    /// Fills a missing ID from another ref of the same title.
    public func merging(_ other: CargoTitleRef) -> CargoTitleRef {
        guard matches(other) else { return self }
        return CargoTitleRef(
            mediaType: mediaType, tmdbID: tmdbID ?? other.tmdbID, imdbID: imdbID ?? other.imdbID,
            season: season, episode: episode
        ) ?? self
    }
}

// MARK: Resolvers from every source type

extension CargoPersonalTitle {
    public var ref: CargoTitleRef? { CargoTitleRef(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID) }
}

extension CargoPersonalMediaEntry {
    public var ref: CargoTitleRef? {
        CargoTitleRef(
            mediaType: title.mediaType, tmdbID: title.tmdbID, imdbID: title.imdbID,
            season: episode?.season, episode: episode?.episode
        )
    }
}

extension CargoViewingEvent {
    public var ref: CargoTitleRef? {
        CargoTitleRef(
            mediaType: title.mediaType, tmdbID: title.tmdbID, imdbID: title.imdbID,
            season: episode?.season, episode: episode?.episode
        )
    }
}

extension CargoIMDbLiteSearchHit {
    public var ref: CargoTitleRef? { CargoTitleRef(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID) }
}

extension CargoIMDbLiteBookmark {
    public var ref: CargoTitleRef? { title.ref }
}

extension CargoRemoteLibraryItem {
    public var ref: CargoTitleRef? {
        guard let metadata else { return nil }
        let type = CargoIMDbLiteMediaType(rawValue: metadata.mediaType) ?? (kind == .show ? .tv : .movie)
        return CargoTitleRef(mediaType: type, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID)
    }
}

extension CargoRemoteWatchlistItem {
    /// An imported IMDb watchlist row. Series are rows whose metadata or IMDb type says TV.
    public var ref: CargoTitleRef? {
        let type = titleType?.lowercased() ?? ""
        let isSeries = metadata.map { $0.mediaType == "tv" }
            ?? (type != "tvmovie" && (type.contains("series") || type.contains("tv")))
        return CargoTitleRef(mediaType: isSeries ? .tv : .movie, tmdbID: metadata?.tmdbID, imdbID: id)
    }
}

extension CargoRemoteSubscription {
    /// The series a subscription follows. Feed subscriptions follow no title.
    public var ref: CargoTitleRef? {
        guard case .series(let imdbID, let tmdbID, _, _) = kind else { return nil }
        return CargoTitleRef(mediaType: .tv, tmdbID: tmdbID, imdbID: imdbID)
    }
}

extension Collection where Element == CargoRemoteSubscription {
    /// The series subscription that follows `ref`. It matches through `CargoTitleRef`, the same rule as
    /// `CargoSeriesProgress.isFollowed`, so the menu label and the tap always agree.
    public func series(matching ref: CargoTitleRef) -> CargoRemoteSubscription? {
        first { $0.ref?.matches(ref.title) == true }
    }
}

extension CargoRemoteSubscriptionSchedule {
    public var ref: CargoTitleRef? { CargoTitleRef(mediaType: .tv, tmdbID: tmdbID, imdbID: imdbID) }
}

/// A title the resident knows by name, with every ID it has.
public struct CargoKnownTitle: Equatable, Sendable {
    public var ref: CargoTitleRef
    public let name: String
    public let year: Int?
}

extension CargoRemoteSnapshot {
    public var knownTitles: [CargoKnownTitle] { titleStateIndex.knownTitles }

    /// Resolves a Put.io release name, a Library file name or an Inbox label to a known title.
    /// Nil when no known title matches, or when more than one does. The ref carries the season and
    /// episode when the name has them.
    public func resolveRef(releaseName: String, displayName: String? = nil) -> CargoTitleRef? {
        let matches = knownTitles.filter {
            CargoTitleStageMatcher.matches(releaseName: releaseName, displayName: displayName, title: $0.name, year: $0.year)
        }
        guard matches.count == 1, let found = matches.first?.ref else { return nil }
        let label = displayName ?? CargoRemoteMediaTitle.clean(releaseName)
        guard found.mediaType == .tv, let marker = Self.episodeMarker(in: label) else { return found }
        return found.withEpisode(season: marker.season, episode: marker.episode)
    }

    private static func episodeMarker(in value: String) -> (season: Int, episode: Int)? {
        let patterns = [#"(?i)\bs(\d{1,2})e(\d{1,3})\b"#, #"(?i)\b(\d{1,2})x(\d{1,3})\b"#]
        for pattern in patterns {
            guard let range = value.range(of: pattern, options: .regularExpression) else { continue }
            let numbers = value[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if numbers.count == 2 { return (numbers[0], numbers[1]) }
        }
        return nil
    }
}
