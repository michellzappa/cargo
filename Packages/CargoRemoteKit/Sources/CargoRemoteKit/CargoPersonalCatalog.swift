import Foundation

public struct CargoPersonalTitle: Codable, Equatable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let tmdbID: Int?
    public let imdbID: String?
    public let title: String
    public let year: Int?

    public init(mediaType: CargoIMDbLiteMediaType, tmdbID: Int?, imdbID: String?, title: String, year: Int?) {
        self.mediaType = mediaType
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.title = title
        self.year = year
    }

    public var key: String? {
        if let tmdbID, tmdbID > 0, mediaType != .all {
            return "tmdb:\(mediaType.rawValue):\(tmdbID)"
        }
        return imdbKey
    }

    private var imdbKey: String? {
        guard let imdbID, let normalized = CargoIMDbLiteKey.normalized(imdbID), normalized.hasPrefix("tt") else {
            return nil
        }
        return normalized
    }

    public func matches(_ other: Self) -> Bool {
        guard mediaType == other.mediaType else { return false }
        if let tmdbID, tmdbID > 0, tmdbID == other.tmdbID { return true }
        return imdbKey.map { $0 == other.imdbKey } ?? false
    }

    public var displayTitle: String { year.map { "\(title) (\($0))" } ?? title }

    public func merging(_ other: Self) -> Self {
        .init(mediaType: mediaType, tmdbID: tmdbID ?? other.tmdbID, imdbID: imdbKey ?? other.imdbKey,
              title: title, year: year ?? other.year)
    }

    public func validated() -> Self? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mediaType != .all, key != nil, !name.isEmpty, name.count <= 300,
              tmdbID.map({ $0 > 0 }) ?? true, imdbID == nil || imdbKey != nil,
              year.map({ (1800...3000).contains($0) }) ?? true else { return nil }
        return .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbKey, title: name, year: year)
    }
}

public struct CargoPersonalEpisode: Codable, Equatable, Sendable {
    public let season: Int
    public let episode: Int
    public let name: String?

    public init(season: Int, episode: Int, name: String? = nil) {
        self.season = season
        self.episode = episode
        self.name = name
    }

    public var isValid: Bool {
        (0...10_000).contains(season) && (1...10_000).contains(episode) && (name?.count ?? 0) <= 300
    }

    public func matches(_ other: Self) -> Bool { season == other.season && episode == other.episode }

    public var label: String {
        let code = String(format: "S%02dE%02d", season, episode)
        return [code, name].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct CargoPersonalMediaEntry: Codable, Equatable, Sendable {
    public var title: CargoPersonalTitle
    public var episode: CargoPersonalEpisode?
    public var rating: Int?
    public var isWatched: Bool?
    public var updatedAt: Date

    public init(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, rating: Int? = nil,
                isWatched: Bool? = nil, updatedAt: Date) {
        self.title = title
        self.episode = episode
        self.rating = rating
        self.isWatched = isWatched
        self.updatedAt = updatedAt
    }

    public func matches(title: CargoPersonalTitle, episode: CargoPersonalEpisode?) -> Bool {
        guard self.title.matches(title) else { return false }
        switch (self.episode, episode) {
        case (nil, nil): return true
        case (let stored?, let incoming?): return stored.matches(incoming)
        default: return false
        }
    }
}

public struct CargoViewingEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable { case manual, playback }

    public let id: UUID
    public let title: CargoPersonalTitle
    public let episode: CargoPersonalEpisode?
    public let watchedAt: Date
    public let source: Source

    public init(id: UUID, title: CargoPersonalTitle, episode: CargoPersonalEpisode?, watchedAt: Date, source: Source) {
        self.id = id
        self.title = title
        self.episode = episode
        self.watchedAt = watchedAt
        self.source = source
    }
}

public struct CargoPersonalCatalog: Codable, Equatable, Sendable {
    public var entries: [CargoPersonalMediaEntry]
    public var viewingHistory: [CargoViewingEvent]

    public init(entries: [CargoPersonalMediaEntry] = [], viewingHistory: [CargoViewingEvent] = []) {
        self.entries = entries
        self.viewingHistory = viewingHistory
    }

    public func entry(for title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil) -> CargoPersonalMediaEntry? {
        entries.first { $0.matches(title: title, episode: episode) }
    }
}

public enum CargoPersonalCatalogChange: Codable, Equatable, Sendable {
    case setRating(title: CargoPersonalTitle, rating: Int?)
    case setWatched(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, watched: Bool, requestID: UUID)
    case recordRewatch(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, requestID: UUID)
    case removeViewingEvent(id: UUID)
}

extension CargoRemoteLibraryItem {
    public func contains(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil) -> Bool {
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType),
              title.matches(.init(mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID,
                                  title: self.title, year: year)) else { return false }
        guard let episode else { return true }
        return episodes[episode.season, default: []].contains(episode.episode)
    }
}
