import Foundation

public struct CargoPersonalTitle: Codable, Equatable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let tmdbID: Int?
    public let imdbID: String?
    public let title: String
    public let year: Int?
    public let posterURL: String?
    /// Set for a downloaded YouTube video. It has no TMDB or IMDb ID, so the video ID is its identity.
    public let youtubeID: String?

    public init(mediaType: CargoIMDbLiteMediaType, tmdbID: Int?, imdbID: String?, title: String, year: Int?,
                posterURL: String? = nil, youtubeID: String? = nil) {
        self.mediaType = mediaType
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.posterURL = posterURL
        self.youtubeID = youtubeID
    }

    /// The identity of a downloaded YouTube video. A video counts as a movie in the watched log.
    public static func video(id: String, title: String) -> Self {
        .init(mediaType: .movie, tmdbID: nil, imdbID: nil, title: title, year: nil, youtubeID: id)
    }

    public func withPoster(_ url: String?) -> Self {
        .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID, title: title, year: year, posterURL: posterURL ?? url,
              youtubeID: youtubeID)
    }

    private var youtubeKey: String? {
        guard let youtubeID, CargoYouTubeLink.isValidID(youtubeID) else { return nil }
        return "youtube:\(youtubeID)"
    }

    public var key: String? {
        if let youtubeKey { return youtubeKey }
        if let tmdbID, tmdbID > 0, mediaType != .all {
            return "tmdb:\(mediaType.rawValue):\(tmdbID)"
        }
        return imdbKey
    }

    /// Every key the title answers to: the TMDB key and the IMDb key. A setting
    /// stored under one key is found from a surface that knows only the other.
    public var keys: [String] {
        var result: [String] = []
        if let youtubeKey { result.append(youtubeKey) }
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
        if let youtubeKey { return youtubeKey == other.youtubeKey }
        if other.youtubeKey != nil { return false }
        if let tmdbID, tmdbID > 0, tmdbID == other.tmdbID { return true }
        return imdbKey.map { $0 == other.imdbKey } ?? false
    }

    /// Identifies one list row while a change to it is still running.
    public var listKey: String { key ?? title }

    public var displayTitle: String { year.map { "\(title) (\($0))" } ?? title }

    public func merging(_ other: Self) -> Self {
        .init(mediaType: mediaType, tmdbID: tmdbID ?? other.tmdbID, imdbID: imdbKey ?? other.imdbKey,
              title: title, year: year ?? other.year, posterURL: posterURL ?? other.posterURL,
              youtubeID: youtubeID ?? other.youtubeID)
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
        return .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbKey, title: name, year: year, posterURL: poster,
                     youtubeID: youtubeKey == nil ? nil : youtubeID)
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
        let code = CargoEpisodeCode.text(season: season, episode: episode)
        return [code, name].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct CargoPersonalMediaEntry: Codable, Equatable, Sendable {
    public var title: CargoPersonalTitle
    public var episode: CargoPersonalEpisode?
    public var isWatched: Bool?
    public var updatedAt: Date
    /// The user does not want to see this title in Discover. Optional so older builds decode the entry.
    public var isNotInterested: Bool?
    /// When the user marked the title Not Interested.
    public var notInterestedAt: Date?
    /// When the title's library item went to the macOS Trash. The Watchlist hides the title until a later re-add.
    /// Optional so older state decodes.
    public var trashedAt: Date?
    /// When the person dismissed the imported IMDb Watchlist row of the title. Cargo hides the imported row
    /// until IMDb adds the title again after this date. The IMDb list itself does not change.
    /// Optional so older state decodes.
    public var dismissedAt: Date?

    public init(
        title: CargoPersonalTitle, episode: CargoPersonalEpisode?, isWatched: Bool? = nil, updatedAt: Date,
        isNotInterested: Bool? = nil, notInterestedAt: Date? = nil, trashedAt: Date? = nil, dismissedAt: Date? = nil
    ) {
        self.title = title
        self.episode = episode
        self.isWatched = isWatched
        self.updatedAt = updatedAt
        self.isNotInterested = isNotInterested
        self.notInterestedAt = notInterestedAt
        self.trashedAt = trashedAt
        self.dismissedAt = dismissedAt
    }

    /// An entry with no watch state, no Not Interested mark, no trash date and no dismissal holds nothing,
    /// so Cargo drops it.
    public var holdsRecord: Bool {
        isWatched != nil || isNotInterested == true || trashedAt != nil || dismissedAt != nil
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

    /// The earliest watch date Cargo accepts.
    public static let earliestDate = Date(timeIntervalSince1970: -2_208_988_800) // 1900-01-01

    /// A watch date is valid from 1900 to now. One day of margin lets a client clock run ahead of the resident.
    public static func isValidDate(_ date: Date, now: Date = Date()) -> Bool {
        date >= earliestDate && date <= now.addingTimeInterval(86_400)
    }

    /// The same watch on another date. Title, episode, source and ID stay.
    public func withDate(_ date: Date) -> Self {
        .init(id: id, title: title, episode: episode, watchedAt: date, source: source)
    }

    /// True when a Library item holds the watched title or episode. The history matches by IMDb or TMDB ID,
    /// never by file name, so a file added again under another name reconnects.
    public func isAvailable(in library: [CargoRemoteLibraryItem], libraryAvailable: Bool?) -> Bool {
        libraryAvailable != false && library.contains { $0.contains(title, episode: episode) }
    }
}

public struct CargoPersonalCatalog: Codable, Equatable, Sendable {
    public var entries: [CargoPersonalMediaEntry]
    public var viewingHistory: [CargoViewingEvent]
    /// Title keys (`CargoPersonalTitle.keys`) that the person keeps forever. Clean-up never moves them.
    public var keepForever: [String]
    /// One line of the person's own words per title, under every key of the title (`CargoPersonalTitle.keys`).
    /// The diary shows it and the Letterboxd export sends it as the review (#106).
    public var viewingNotes: [String: String]

    public init(
        entries: [CargoPersonalMediaEntry] = [], viewingHistory: [CargoViewingEvent] = [], keepForever: [String] = [],
        viewingNotes: [String: String] = [:]
    ) {
        self.entries = entries
        self.viewingHistory = viewingHistory
        self.keepForever = keepForever
        self.viewingNotes = viewingNotes
    }

    /// Keys that old builds wrote (`titleAudiences`, `people`) are ignored on decode and dropped on the next save.
    private enum CodingKeys: String, CodingKey { case entries, viewingHistory, keepForever, viewingNotes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([CargoPersonalMediaEntry].self, forKey: .entries) ?? []
        viewingHistory = try c.decodeIfPresent([CargoViewingEvent].self, forKey: .viewingHistory) ?? []
        keepForever = try c.decodeIfPresent([String].self, forKey: .keepForever) ?? []
        viewingNotes = try c.decodeIfPresent([String: String].self, forKey: .viewingNotes) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entries, forKey: .entries)
        try c.encode(viewingHistory, forKey: .viewingHistory)
        if !keepForever.isEmpty { try c.encode(keepForever, forKey: .keepForever) }
        if !viewingNotes.isEmpty { try c.encode(viewingNotes, forKey: .viewingNotes) }
    }

    /// The person's one-line note on the title, if there is one.
    public func viewingNote(for title: CargoPersonalTitle) -> String? {
        title.keys.lazy.compactMap { viewingNotes[$0] }.first
    }

    /// Sets the one-line note of a title, or clears it with nil or empty text. The note sits under every key of
    /// the title. Returns false when nothing changed.
    @discardableResult
    public mutating func setViewingNote(_ title: CargoPersonalTitle, _ note: String?) -> Bool {
        let before = viewingNotes
        let keys = title.keys
        for key in keys { viewingNotes[key] = nil }
        if let text = CargoViewingDiary.normalizedNote(note) {
            for key in keys { viewingNotes[key] = text }
        }
        return viewingNotes != before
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
            trashedAt: related.compactMap(\.trashedAt).first,
            dismissedAt: related.compactMap(\.dismissedAt).first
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
            notInterestedAt: related.compactMap(\.notInterestedAt).first,
            dismissedAt: related.compactMap(\.dismissedAt).first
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

    /// A new Cargo save of a movie or series. It ends the trash hiding and the dismissal of the imported
    /// row, and clears Watched and Not Interested, because the Watchlist excludes both. Viewing history
    /// stays. Every path that saves a title calls this.
    public mutating func noteSaved(_ title: CargoPersonalTitle, now: Date = Date()) {
        clearTrashed(title)
        setDismissed(title, at: nil)
        for index in entries.indices where entries[index].episode == nil && entries[index].title.matches(title) {
            if entries[index].isWatched == true {
                entries[index].isWatched = false
                entries[index].updatedAt = now
            }
            if entries[index].isNotInterested == true {
                entries[index].isNotInterested = nil
                entries[index].notInterestedAt = nil
                entries[index].updatedAt = now
            }
        }
        entries.removeAll { !$0.holdsRecord }
    }

    /// When the person last dismissed the imported IMDb row of the movie or series, if they did.
    public func dismissedAt(_ title: CargoPersonalTitle) -> Date? {
        entries.filter { $0.episode == nil && $0.matches(title: title, episode: nil) }.compactMap(\.dismissedAt).max()
    }

    /// The imported IMDb Watchlist is an intake source. A row stays dismissed while the IMDb list still holds
    /// it. IMDb adding the title again after the dismissal is a new addition, so the row comes back.
    public static func isDismissed(addedAt: Date?, dismissedAt: Date?) -> Bool {
        guard let dismissedAt else { return false }
        guard let addedAt else { return true }
        return addedAt <= dismissedAt
    }

    /// True when the person dismissed this imported row.
    public func isDismissed(_ title: CargoPersonalTitle, addedAt: Date?) -> Bool {
        Self.isDismissed(addedAt: addedAt, dismissedAt: dismissedAt(title))
    }

    /// Dismisses the imported IMDb row of a movie or series, or clears the dismissal with nil. Watched,
    /// Not Interested, the trash date and the Library do not change. Returns false when nothing changed.
    @discardableResult
    public mutating func setDismissed(_ title: CargoPersonalTitle, at date: Date?) -> Bool {
        let related = entries.filter { $0.matches(title: title, episode: nil) }.sorted { $0.updatedAt > $1.updatedAt }
        let current = related.compactMap(\.dismissedAt).max()
        guard current != date else { return false }
        let entry = CargoPersonalMediaEntry(
            title: related.reduce(title) { $0.merging($1.title) }, episode: nil,
            isWatched: related.compactMap(\.isWatched).first, updatedAt: related.first?.updatedAt ?? date ?? Date(),
            isNotInterested: related.compactMap(\.isNotInterested).first,
            notInterestedAt: related.compactMap(\.notInterestedAt).first,
            trashedAt: related.compactMap(\.trashedAt).first,
            dismissedAt: date
        )
        entries.removeAll { $0.matches(title: title, episode: nil) }
        if entry.holdsRecord { entries.append(entry) }
        return true
    }

    /// Corrects the date of one viewing event. Every other event, the watched state and the Library stay.
    /// Returns false when no event has the ID or the date is the same.
    @discardableResult
    public mutating func setViewingEventDate(id: UUID, watchedAt: Date) -> Bool {
        guard let index = viewingHistory.firstIndex(where: { $0.id == id }),
              viewingHistory[index].watchedAt != watchedAt else { return false }
        viewingHistory[index] = viewingHistory[index].withDate(watchedAt)
        return true
    }

    /// Watched movies and series, newest first.
    public var watchedTitles: [CargoPersonalMediaEntry] {
        entries.filter { $0.episode == nil && $0.isWatched == true }.sorted { $0.updatedAt > $1.updatedAt }
    }
}

public enum CargoPersonalCatalogChange: Codable, Equatable, Sendable {
    case setWatched(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, watched: Bool, requestID: UUID)
    case recordRewatch(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, requestID: UUID)
    case removeViewingEvent(id: UUID)
    /// Corrects the date of one viewing event, for example to the day the person really watched it.
    /// The other events of the title stay. Applying it twice changes nothing.
    case setViewingEventDate(id: UUID, watchedAt: Date)
    /// Hides a movie or series from Discover. It never starts or cancels a download. Applying it twice changes nothing.
    case setNotInterested(title: CargoPersonalTitle, notInterested: Bool, requestID: UUID)
    /// Keeps a title forever, or lets clean-up see it again. Applying it twice changes nothing.
    case setKeepForever(title: CargoPersonalTitle, keep: Bool)
    /// Dismisses the imported IMDb Watchlist row of a title, or brings it back. The IMDb list and the
    /// Library do not change. A retry keeps the row hidden.
    case setDismissed(title: CargoPersonalTitle, dismissed: Bool)
    /// Sets or clears the one-line diary note of a title. Applying it twice changes nothing.
    case setViewingNote(title: CargoPersonalTitle, note: String?)
}

extension CargoIMDbLiteSearchHit {
    public var personalTitle: CargoPersonalTitle {
        .init(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID, title: title, year: year, posterURL: posterURL)
    }
}

extension CargoRemoteLibraryItem {
    public var personalTitle: CargoPersonalTitle? {
        if kind == .video { return videoID.map { .video(id: $0, title: title) } }
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType), mediaType != .all else {
            return nil
        }
        return .init(mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, title: title, year: year,
                     posterURL: metadata.posterURL)
    }

    public func contains(_ title: CargoPersonalTitle, episode: CargoPersonalEpisode? = nil) -> Bool {
        if kind == .video { return episode == nil && videoID != nil && personalTitle?.matches(title) == true }
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType),
              title.matches(.init(mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID,
                                  title: self.title, year: year)) else { return false }
        guard let episode else { return true }
        return episodes[episode.season, default: []].contains(episode.episode)
    }
}
