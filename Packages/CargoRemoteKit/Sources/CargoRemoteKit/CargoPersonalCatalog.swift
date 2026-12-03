import Foundation

public struct CargoPersonalTitle: Codable, Equatable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let tmdbID: Int?
    public let imdbID: String?
    public let title: String
    public let year: Int?
    public let posterURL: String?

    public init(mediaType: CargoIMDbLiteMediaType, tmdbID: Int?, imdbID: String?, title: String, year: Int?,
                posterURL: String? = nil) {
        self.mediaType = mediaType
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.posterURL = posterURL
    }

    public func withPoster(_ url: String?) -> Self {
        .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID, title: title, year: year, posterURL: posterURL ?? url)
    }

    public var key: String? {
        if let tmdbID, tmdbID > 0, mediaType != .all {
            return "tmdb:\(mediaType.rawValue):\(tmdbID)"
        }
        return imdbKey
    }

    /// Every key the title answers to: the TMDB key and the IMDb key. A setting
    /// stored under one key is found from a surface that knows only the other.
    public var keys: [String] {
        var result: [String] = []
        if let tmdbID, tmdbID > 0, mediaType != .all { result.append("tmdb:\(mediaType.rawValue):\(tmdbID)") }
        if let imdbKey { result.append(imdbKey) }
        return result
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

    /// Identifies one list row while a change to it is still running.
    public var listKey: String { key ?? title }

    public var displayTitle: String { year.map { "\(title) (\($0))" } ?? title }

    public func merging(_ other: Self) -> Self {
        .init(mediaType: mediaType, tmdbID: tmdbID ?? other.tmdbID, imdbID: imdbKey ?? other.imdbKey,
              title: title, year: year ?? other.year, posterURL: posterURL ?? other.posterURL)
    }

    public func validated() -> Self? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mediaType != .all, key != nil, !name.isEmpty, name.count <= 300,
              tmdbID.map({ $0 > 0 }) ?? true, imdbID == nil || imdbKey != nil,
              year.map({ (1800...3000).contains($0) }) ?? true else { return nil }
        let poster = posterURL.flatMap { value -> String? in
            guard let url = URL(string: value), url.scheme == "https", url.host == "image.tmdb.org",
                  url.port == nil, url.user == nil, url.password == nil else { return nil }
            return value
        }
        return .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbKey, title: name, year: year, posterURL: poster)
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
    /// Watched by any audience. Setting it to true with no audience means Me.
    /// Setting it to anything else clears the audiences.
    public var isWatched: Bool? {
        didSet {
            if isWatched != true {
                audiences = []
            } else if audiences.isEmpty {
                audiences = [.me]
            }
        }
    }
    /// The audiences that watched it, one entry for each distinct audience.
    /// Data from before audiences decodes as Me.
    public private(set) var audiences: [CargoAudienceID]
    public var updatedAt: Date
    /// The user does not want to see this title in Discover. Optional so older builds decode the entry.
    public var isNotInterested: Bool?
    /// When the user marked the title Not Interested.
    public var notInterestedAt: Date?
    /// When the title's library item went to the macOS Trash. The Watchlist hides the title until a later re-add.
    /// Optional so older state decodes.
    public var trashedAt: Date?

    public init(
        title: CargoPersonalTitle, episode: CargoPersonalEpisode?, isWatched: Bool? = nil,
        audiences: [CargoAudienceID]? = nil, updatedAt: Date,
        isNotInterested: Bool? = nil, notInterestedAt: Date? = nil, trashedAt: Date? = nil
    ) {
        self.title = title
        self.episode = episode
        self.isWatched = isWatched
        self.audiences = isWatched == true ? Self.normalized(audiences ?? [.me]) : []
        if isWatched == true, self.audiences.isEmpty { self.audiences = [.me] }
        self.updatedAt = updatedAt
        self.isNotInterested = isNotInterested
        self.notInterestedAt = notInterestedAt
        self.trashedAt = trashedAt
    }

    /// An entry with no watch state, no Not Interested mark and no trash date holds nothing, so Cargo drops it.
    public var holdsRecord: Bool { isWatched != nil || isNotInterested == true || trashedAt != nil }

    private enum CodingKeys: String, CodingKey { case title, episode, isWatched, audiences, updatedAt, isNotInterested, notInterestedAt, trashedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(CargoPersonalTitle.self, forKey: .title)
        episode = try c.decodeIfPresent(CargoPersonalEpisode.self, forKey: .episode)
        let watched = try c.decodeIfPresent(Bool.self, forKey: .isWatched)
        isWatched = watched
        let stored = try c.decodeIfPresent([CargoAudienceID].self, forKey: .audiences)
        audiences = watched == true ? Self.normalized(stored ?? [.me]) : []
        if watched == true, audiences.isEmpty { audiences = [.me] }
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        isNotInterested = try c.decodeIfPresent(Bool.self, forKey: .isNotInterested)
        notInterestedAt = try c.decodeIfPresent(Date.self, forKey: .notInterestedAt)
        trashedAt = try c.decodeIfPresent(Date.self, forKey: .trashedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(isNotInterested, forKey: .isNotInterested)
        try c.encodeIfPresent(notInterestedAt, forKey: .notInterestedAt)
        try c.encodeIfPresent(trashedAt, forKey: .trashedAt)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(episode, forKey: .episode)
        try c.encodeIfPresent(isWatched, forKey: .isWatched)
        try c.encode(audiences, forKey: .audiences)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    private static func normalized(_ values: [CargoAudienceID]) -> [CargoAudienceID] {
        Array(Set(values)).sorted()
    }

    /// Adds an audience. The entry becomes watched.
    public mutating func markWatched(by audience: CargoAudienceID) {
        let next = Self.normalized(audiences + [audience])
        isWatched = true
        audiences = next
    }

    /// Removes one audience, or every audience when `audience` is nil. The
    /// entry stays watched while any audience remains.
    public mutating func clearWatched(by audience: CargoAudienceID?) {
        let remaining = audience.map { gone in audiences.filter { $0 != gone } } ?? []
        isWatched = remaining.isEmpty ? false : true
        audiences = remaining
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
    /// Who watched. Events from before audiences decode as Me.
    public let audience: CargoAudienceID

    public init(
        id: UUID, title: CargoPersonalTitle, episode: CargoPersonalEpisode?, watchedAt: Date, source: Source,
        audience: CargoAudienceID = .me
    ) {
        self.id = id
        self.title = title
        self.episode = episode
        self.watchedAt = watchedAt
        self.source = source
        self.audience = audience
    }

    private enum CodingKeys: String, CodingKey { case id, title, episode, watchedAt, source, audience }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(CargoPersonalTitle.self, forKey: .title)
        episode = try c.decodeIfPresent(CargoPersonalEpisode.self, forKey: .episode)
        watchedAt = try c.decode(Date.self, forKey: .watchedAt)
        source = try c.decode(Source.self, forKey: .source)
        audience = try c.decodeIfPresent(CargoAudienceID.self, forKey: .audience) ?? .me
    }
}

public struct CargoPersonalCatalog: Codable, Equatable, Sendable {
    public var entries: [CargoPersonalMediaEntry]
    public var viewingHistory: [CargoViewingEvent]
    /// The default audience per title key (`CargoPersonalTitle.key`).
    public var titleAudiences: [String: CargoAudienceID]
    /// The household. Empty means the two default people.
    public var people: [CargoPerson]
    /// Title keys (`CargoPersonalTitle.keys`) that the person keeps forever. Clean-up never moves them.
    public var keepForever: [String]

    public init(
        entries: [CargoPersonalMediaEntry] = [], viewingHistory: [CargoViewingEvent] = [],
        titleAudiences: [String: CargoAudienceID] = [:], people: [CargoPerson] = [], keepForever: [String] = []
    ) {
        self.entries = entries
        self.viewingHistory = viewingHistory
        self.titleAudiences = titleAudiences
        self.people = people
        self.keepForever = keepForever
    }

    private enum CodingKeys: String, CodingKey { case entries, viewingHistory, titleAudiences, people, keepForever }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([CargoPersonalMediaEntry].self, forKey: .entries) ?? []
        viewingHistory = try c.decodeIfPresent([CargoViewingEvent].self, forKey: .viewingHistory) ?? []
        titleAudiences = try c.decodeIfPresent([String: CargoAudienceID].self, forKey: .titleAudiences) ?? [:]
        people = try c.decodeIfPresent([CargoPerson].self, forKey: .people) ?? []
        keepForever = try c.decodeIfPresent([String].self, forKey: .keepForever) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entries, forKey: .entries)
        try c.encode(viewingHistory, forKey: .viewingHistory)
        if !titleAudiences.isEmpty { try c.encode(titleAudiences, forKey: .titleAudiences) }
        if !people.isEmpty { try c.encode(people, forKey: .people) }
        if !keepForever.isEmpty { try c.encode(keepForever, forKey: .keepForever) }
    }

    /// True when the person keeps the title forever.
    public func isKept(_ title: CargoPersonalTitle) -> Bool {
        title.keys.contains { keepForever.contains($0) }
    }

    /// Keeps the title forever, or lets clean-up see it again. The flag sits under every key of the title.
    /// Returns false when nothing changed.
    @discardableResult
    public mutating func setKeepForever(_ title: CargoPersonalTitle, _ keep: Bool) -> Bool {
        let before = keepForever
        let keys = Set(title.keys)
        if keep {
            keepForever = Array(Set(keepForever).union(keys)).sorted()
        } else {
            keepForever = keepForever.filter { !keys.contains($0) }
        }
        return keepForever != before
    }

    public func entry(for title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil) -> CargoPersonalMediaEntry? {
        entries.first { $0.matches(title: title, episode: episode) }
    }

    /// A title is either on the Watchlist, watched, or neither. Watched wins.
    public func isWatched(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil) -> Bool {
        entry(for: title, episode: episode)?.isWatched == true
    }

    /// True when the user marked the movie or series Not Interested.
    public func isNotInterested(_ title: CargoPersonalTitle) -> Bool {
        entry(for: title)?.isNotInterested == true
    }

    /// Titles marked Not Interested, newest first.
    public var notInterestedTitles: [CargoPersonalMediaEntry] {
        entries.filter { $0.episode == nil && $0.isNotInterested == true }
            .sorted { ($0.notInterestedAt ?? $0.updatedAt) > ($1.notInterestedAt ?? $1.updatedAt) }
    }

    /// Marks a movie or series Not Interested, or clears the mark. Not Interested excludes Watched: marking sets
    /// the title unwatched and keeps its viewing history. The same call twice changes nothing and returns false.
    /// The caller removes the title from the Watchlist.
    @discardableResult
    public mutating func setNotInterested(_ title: CargoPersonalTitle, _ notInterested: Bool, now: Date = Date()) -> Bool {
        let related = entries.filter { $0.matches(title: title, episode: nil) }.sorted { $0.updatedAt > $1.updatedAt }
        var entry = CargoPersonalMediaEntry(
            title: related.reduce(title) { $0.merging($1.title) }, episode: nil,
            isWatched: related.compactMap(\.isWatched).first, updatedAt: now,
            isNotInterested: related.compactMap(\.isNotInterested).first,
            notInterestedAt: related.compactMap(\.notInterestedAt).first,
            trashedAt: related.compactMap(\.trashedAt).first
        )
        if notInterested {
            guard entry.isNotInterested != true else { return false }
            entry.isNotInterested = true
            entry.notInterestedAt = now
            if entry.isWatched == true { entry.isWatched = false }
        } else {
            guard entry.isNotInterested == true else { return false }
            entry.isNotInterested = nil
            entry.notInterestedAt = nil
        }
        entries.removeAll { $0.matches(title: title, episode: nil) }
        if entry.holdsRecord { entries.append(entry) }
        return true
    }

    /// When the movie or series last went to the macOS Trash, if it did.
    public func trashedAt(_ title: CargoPersonalTitle) -> Date? {
        entries.filter { $0.episode == nil && $0.matches(title: title, episode: nil) }.compactMap(\.trashedAt).max()
    }

    /// Records that the library item of a movie or series went to the macOS Trash. Watched and Not Interested stay.
    public mutating func setTrashed(_ title: CargoPersonalTitle, at date: Date) {
        let related = entries.filter { $0.matches(title: title, episode: nil) }.sorted { $0.updatedAt > $1.updatedAt }
        var entry = CargoPersonalMediaEntry(
            title: related.reduce(title) { $0.merging($1.title) }, episode: nil,
            isWatched: related.compactMap(\.isWatched).first, updatedAt: related.first?.updatedAt ?? date,
            isNotInterested: related.compactMap(\.isNotInterested).first,
            notInterestedAt: related.compactMap(\.notInterestedAt).first
        )
        entry.trashedAt = date
        entries.removeAll { $0.matches(title: title, episode: nil) }
        entries.append(entry)
    }

    /// Clears the trash date, for example when the person saves the title again. Returns false when none was set.
    @discardableResult
    public mutating func clearTrashed(_ title: CargoPersonalTitle) -> Bool {
        var changed = false
        for index in entries.indices where entries[index].episode == nil && entries[index].matches(title: title, episode: nil)
            && entries[index].trashedAt != nil {
            entries[index].trashedAt = nil
            changed = true
        }
        entries.removeAll { !$0.holdsRecord }
        return changed
    }

    /// Watched movies and series, newest first.
    public var watchedTitles: [CargoPersonalMediaEntry] {
        entries.filter { $0.episode == nil && $0.isWatched == true }.sorted { $0.updatedAt > $1.updatedAt }
    }
}

public enum CargoPersonalCatalogChange: Codable, Equatable, Sendable {
    /// `audience` nil means Me when `watched` is true, and every audience when it is false.
    case setWatched(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, watched: Bool, requestID: UUID, audience: CargoAudienceID? = nil)
    case recordRewatch(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, requestID: UUID, audience: CargoAudienceID? = nil)
    case removeViewingEvent(id: UUID)
    /// Hides a movie or series from Discover. It never starts or cancels a download. Applying it twice changes nothing.
    case setNotInterested(title: CargoPersonalTitle, notInterested: Bool, requestID: UUID)
    /// Remembers the audience a title plays for. Nil forgets the choice.
    case setDefaultAudience(title: CargoPersonalTitle, audience: CargoAudienceID?)
    /// Names one person of the household. Nil or empty restores the default name.
    case setPersonName(person: CargoPersonID, name: String?)
    /// Keeps a title forever, or lets clean-up see it again. Applying it twice changes nothing.
    case setKeepForever(title: CargoPersonalTitle, keep: Bool)
}

extension CargoIMDbLiteSearchHit {
    public var personalTitle: CargoPersonalTitle {
        .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID, title: title, year: year, posterURL: posterURL)
    }
}

extension CargoRemoteLibraryItem {
    public var personalTitle: CargoPersonalTitle? {
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType), mediaType != .all else {
            return nil
        }
        return .init(mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, title: title, year: year,
                     posterURL: metadata.posterURL)
    }

    public func contains(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil) -> Bool {
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType),
              title.matches(.init(mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID,
                                  title: self.title, year: year)) else { return false }
        guard let episode else { return true }
        return episodes[episode.season, default: []].contains(episode.episode)
    }
}
