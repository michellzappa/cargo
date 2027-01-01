import Foundation
import Security

// MARK: - Continue Watching (one rule for the app and the Top Shelf)

/// One episode of a show, ordered by season, then episode.
public struct CargoEpisodeKey: Hashable, Comparable, Sendable {
    public let season: Int
    public let episode: Int

    public init(season: Int, episode: Int) {
        self.season = season
        self.episode = episode
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.season, lhs.episode) < (rhs.season, rhs.episode)
    }

    /// "S2 E4".
    public var label: String { CargoEpisodeCode.text(season: season, episode: episode) }
    public var personalEpisode: CargoPersonalEpisode { .init(season: season, episode: episode) }
}

/// What a title plays next: a resume point, the next episode after the last
/// watched one, or the start.
public struct CargoNextUp: Equatable, Sendable {
    public let episode: CargoEpisodeKey?
    public let progress: CargoRemotePlaybackProgress?
    /// When the person last played or finished something of this title.
    public let date: Date?

    public init(episode: CargoEpisodeKey?, progress: CargoRemotePlaybackProgress?, date: Date?) {
        self.episode = episode
        self.progress = progress
        self.date = date
    }

    public var resumePosition: Double? { progress?.positionSeconds }
}

/// What Continue Watching lists (cargo#291). A title that leaves the list keeps
/// its saved position until the end rule says there is nothing left to resume.
public enum CargoContinueWatching {
    /// A shorter start does not put a title on the list.
    public static let minimumSeconds: Double = 30
    /// The share of a title that counts as finished, matching the watched mark.
    public static let endFraction: Double = 0.9
    /// A title nobody touched for longer leaves the list.
    public static let idleWindow: TimeInterval = 7 * 86_400
    /// Below this share the person only tried the title.
    public static let barelyStartedFraction: Double = 0.1
    /// A title that was only tried leaves the list sooner.
    public static let barelyStartedIdleWindow: TimeInterval = 2 * 86_400

    /// At or past the last tenth of the title.
    public static func isAtEnd(position: Double, duration: Double?) -> Bool {
        guard let duration, duration > 0 else { return false }
        return position >= duration * endFraction
    }

    /// Still in the first tenth of the title. False when Cargo does not know the duration.
    public static func isBarelyStarted(position: Double, duration: Double?) -> Bool {
        guard let duration, duration > 0 else { return false }
        return position < duration * barelyStartedFraction
    }

    public static func isIdle(since date: Date, now: Date, barelyStarted: Bool) -> Bool {
        now.timeIntervalSince(date) > (barelyStarted ? barelyStartedIdleWindow : idleWindow)
    }
}

/// One entry per title: a saved position, or the next episode after a
/// finished one (Up Next).
public struct CargoContinueWatchingEntry: Identifiable, Sendable {
    public let libraryItem: CargoRemoteLibraryItem
    public let nextUp: CargoNextUp

    public var id: String { libraryItem.id }
    public var season: Int? { nextUp.episode?.season }
    public var episode: Int? { nextUp.episode?.episode }
    public var progress: CargoRemotePlaybackProgress? { nextUp.progress }
    public var isUpNext: Bool { nextUp.progress == nil }

    /// 0...1, or nil when Cargo does not know the duration or the entry is Up Next.
    public var fraction: Double? {
        guard let progress, let duration = progress.durationSeconds, duration > 0 else { return nil }
        return min(max(progress.positionSeconds / duration, 0), 1)
    }
}

extension CargoRemoteSnapshot {
    /// True when a library item belongs in home Continue Watching and Top Shelf Continue Watching.
    /// YouTube videos stay out; they resume from the YouTube shelf's own Continue Watching row (cargo#535).
    public static func showsInHomeContinueWatching(_ item: CargoRemoteLibraryItem) -> Bool {
        item.videoID?.isEmpty ?? true
    }

    /// Saved positions and Up Next episodes, most recent first, one entry per title.
    public var continueWatching: [CargoContinueWatchingEntry] { continueWatching(now: Date()) }

    /// A start under 30 seconds counts for nothing here. A show comes back to the list
    /// when a new episode arrives, because the idle time starts again.
    public func continueWatching(now: Date) -> [CargoContinueWatchingEntry] {
        let started = playbackProgress.filter { $0.positionSeconds >= CargoContinueWatching.minimumSeconds }
        return visibleLibrary
            .compactMap { item -> CargoContinueWatchingEntry? in
                guard Self.showsInHomeContinueWatching(item) else { return nil }
                let next = Self.nextUp(for: item, playbackProgress: started, personalCatalog: personalCatalog)
                guard next.progress != nil || (item.kind == .show && next.episode != nil), let date = next.date else {
                    return nil
                }
                let touched = item.kind == .show ? max(date, item.addedAt) : date
                let barelyStarted = isBarelyStarted(item, started: started)
                guard !CargoContinueWatching.isIdle(since: touched, now: now, barelyStarted: barelyStarted) else { return nil }
                return .init(libraryItem: item, nextUp: next)
            }
            .sorted { ($0.nextUp.date ?? .distantPast) > ($1.nextUp.date ?? .distantPast) }
    }

    /// The person only tried this title: every saved position is in the first tenth, and no episode is watched.
    private func isBarelyStarted(_ item: CargoRemoteLibraryItem, started: [CargoRemotePlaybackProgress]) -> Bool {
        let positions = started.filter { $0.libraryItemID == item.id }
        guard !positions.isEmpty, positions.allSatisfy({
            CargoContinueWatching.isBarelyStarted(position: $0.positionSeconds, duration: $0.durationSeconds)
        }) else { return false }
        return item.kind != .show || !libraryEpisodes(of: item).contains { isWatched(item, episode: $0) }
    }

    /// The episodes on the SSD, in order. Specials (season 0) stay out.
    public func libraryEpisodes(of item: CargoRemoteLibraryItem) -> [CargoEpisodeKey] {
        Self.libraryEpisodes(of: item)
    }

    public static func libraryEpisodes(of item: CargoRemoteLibraryItem) -> [CargoEpisodeKey] {
        item.episodes
            .filter { $0.key > 0 }
            .flatMap { season, episodes in episodes.map { CargoEpisodeKey(season: season, episode: $0) } }
            .sorted()
    }

    public func isWatched(_ item: CargoRemoteLibraryItem, episode: CargoEpisodeKey? = nil) -> Bool {
        guard let title = item.personalTitle else { return false }
        return personalCatalog.isWatched(title, episode: episode?.personalEpisode)
    }

    /// Saved positions that are valid and not at the end (`CargoContinueWatching.isAtEnd`).
    public func activeProgress(itemID: String) -> [CargoRemotePlaybackProgress] {
        Self.activeProgress(itemID: itemID, in: playbackProgress)
    }

    public static func activeProgress(itemID: String, in playbackProgress: [CargoRemotePlaybackProgress]) -> [CargoRemotePlaybackProgress] {
        playbackProgress.filter { progress in
            guard progress.libraryItemID == itemID,
                  progress.positionSeconds > 0, progress.positionSeconds <= 86_400 else { return false }
            return !CargoContinueWatching.isAtEnd(position: progress.positionSeconds, duration: progress.durationSeconds)
        }
    }

    public func nextUp(for item: CargoRemoteLibraryItem) -> CargoNextUp {
        Self.nextUp(for: item, playbackProgress: playbackProgress, personalCatalog: personalCatalog)
    }

    /// The same rule on plain values, so the Mac can run it on its own state.
    public static func nextUp(
        for item: CargoRemoteLibraryItem, playbackProgress: [CargoRemotePlaybackProgress],
        personalCatalog: CargoPersonalCatalog
    ) -> CargoNextUp {
        let progress = activeProgress(itemID: item.id, in: playbackProgress)
        if item.kind != .show {
            let saved = progress.first { $0.season == nil }
            return .init(episode: nil, progress: saved, date: saved?.updatedAt)
        }
        let episodes = libraryEpisodes(of: item)
        let title = item.personalTitle
        func isWatched(_ episode: CargoEpisodeKey) -> Bool {
            guard let title else { return false }
            return personalCatalog.isWatched(title, episode: episode.personalEpisode)
        }
        let latestProgress = progress
            .filter { $0.season != nil && $0.episode != nil }
            .max { $0.updatedAt < $1.updatedAt }
        var lastWatched: (key: CargoEpisodeKey, date: Date)?
        if let title {
            lastWatched = personalCatalog.entries
                .filter { $0.isWatched == true && $0.title.matches(title) }
                .compactMap { entry in
                    entry.episode.map { (key: CargoEpisodeKey(season: $0.season, episode: $0.episode), date: entry.updatedAt) }
                }
                .max { $0.date < $1.date }
        }
        if let latestProgress, let season = latestProgress.season, let episode = latestProgress.episode,
           lastWatched.map({ latestProgress.updatedAt >= $0.date }) ?? true {
            return .init(
                episode: .init(season: season, episode: episode), progress: latestProgress, date: latestProgress.updatedAt
            )
        }
        if let lastWatched,
           let next = episodes.first(where: { $0 > lastWatched.key && !isWatched($0) }) {
            return .init(episode: next, progress: nil, date: lastWatched.date)
        }
        let first = episodes.first { !isWatched($0) } ?? episodes.first
        return .init(episode: first, progress: nil, date: nil)
    }
}

// MARK: - Deep links

/// `cargo://title?id=` and `cargo://play?id=[&season=&episode=]`. The Top
/// Shelf writes them and the tvOS app reads them.
public enum CargoDeepLink: Equatable, Sendable {
    case title(id: String)
    case play(id: String, season: Int?, episode: Int?)

    public init?(parsing url: URL) {
        guard url.scheme?.lowercased() == "cargo", let host = url.host?.lowercased(),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
        switch host {
        case "title":
            self = .title(id: id)
        case "play":
            let season = items.first(where: { $0.name == "season" })?.value.flatMap(Int.init)
            let episode = items.first(where: { $0.name == "episode" })?.value.flatMap(Int.init)
            guard (season == nil) == (episode == nil) else { return nil }
            self = .play(id: id, season: season, episode: episode)
        default:
            return nil
        }
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = "cargo"
        switch self {
        case let .title(id):
            components.host = "title"
            components.queryItems = [URLQueryItem(name: "id", value: id)]
        case let .play(id, season, episode):
            components.host = "play"
            var items = [URLQueryItem(name: "id", value: id)]
            if let season, let episode {
                items.append(URLQueryItem(name: "season", value: String(season)))
                items.append(URLQueryItem(name: "episode", value: String(episode)))
            }
            components.queryItems = items
        }
        return components.url ?? URL(string: "cargo://title")!
    }
}

// MARK: - Top Shelf cache

/// The Top Shelf section an item belongs to.
public enum CargoTopShelfSection: String, Codable, Sendable {
    /// Playing, paused, resumable and Up Next titles.
    case continueWatching
    case recentlyAdded
}

/// One title on the Top Shelf.
public struct CargoTopShelfItem: Codable, Equatable, Identifiable, Sendable {
    public let libraryItemID: String
    public let title: String
    public let season: Int?
    public let episode: Int?
    /// A TMDB poster, or the thumbnail of a video.
    public let posterURL: URL
    /// A 16:9 https backdrop URL, or nil. The snapshot has no backdrop for
    /// library items yet, so the app writes nil and the Top Shelf shows posters.
    public let backdropURL: URL?
    /// 0...1, or nil for a title with no progress bar.
    public let progress: Double?
    public var section: CargoTopShelfSection
    /// A video. Its image is a 16:9 thumbnail.
    public let isVideo: Bool

    public var id: String { libraryItemID }

    public init(
        libraryItemID: String, title: String, season: Int? = nil, episode: Int? = nil, posterURL: URL,
        backdropURL: URL? = nil, progress: Double? = nil, section: CargoTopShelfSection = .continueWatching,
        isVideo: Bool = false
    ) {
        self.libraryItemID = libraryItemID
        self.title = title
        self.season = season
        self.episode = episode
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.progress = progress
        self.section = section
        self.isVideo = isVideo
    }

    /// An old cache has no `section` and no `backdropURL`. An item with a
    /// progress value was in Continue Watching. Any other item was in Recently Added.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        libraryItemID = try values.decode(String.self, forKey: .libraryItemID)
        title = try values.decode(String.self, forKey: .title)
        season = try values.decodeIfPresent(Int.self, forKey: .season)
        episode = try values.decodeIfPresent(Int.self, forKey: .episode)
        posterURL = try values.decode(URL.self, forKey: .posterURL)
        backdropURL = try values.decodeIfPresent(URL.self, forKey: .backdropURL)
        progress = try values.decodeIfPresent(Double.self, forKey: .progress)
        section = try values.decodeIfPresent(CargoTopShelfSection.self, forKey: .section)
            ?? (progress == nil ? .recentlyAdded : .continueWatching)
        isVideo = try values.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
    }

    /// The title with the episode label, for example "Severance - S2 E4".
    public var displayTitle: String {
        guard let season, let episode else { return title }
        return "\(title) - \(CargoEpisodeKey(season: season, episode: episode).label)"
    }

    func withoutBackdrop() -> Self {
        Self(
            libraryItemID: libraryItemID, title: title, season: season, episode: episode, posterURL: posterURL,
            backdropURL: nil, progress: progress, section: section, isVideo: isVideo
        )
    }

    public var display: CargoDeepLink { .title(id: libraryItemID) }
    public var play: CargoDeepLink {
        let hasEpisode = season != nil && episode != nil
        return .play(id: libraryItemID, season: hasEpisode ? season : nil, episode: hasEpisode ? episode : nil)
    }
}

/// The file the app writes and the Top Shelf extension reads. The extension
/// makes no network call.
public struct CargoTopShelfCache: Codable, Equatable, Sendable {
    public static let maxItems = 20
    public static let recentlyAddedLimit = 12
    /// tvOS draws the sections side by side in one row, so a long first section
    /// hides Recently Added off screen.
    public static let continueWatchingLimit = 2
    public static let appGroup = "group.app.cargo.CargoTVOS"

    public var items: [CargoTopShelfItem]
    public var updatedAt: Date

    public init(items: [CargoTopShelfItem], updatedAt: Date = Date()) {
        self.items = items
        self.updatedAt = updatedAt
    }

    /// Order: playing or paused titles, Continue Watching, Recently Added. Each
    /// item gets the section of its list. One item per title (the first wins).
    /// Items without an https poster drop out. A backdrop that is not https
    /// is removed. Continue Watching holds `continueWatchingLimit` titles; a title
    /// past it may still show as Recently Added. At most `maxItems`.
    public static func ordered(nowPlaying: [CargoTopShelfItem], continueWatching: [CargoTopShelfItem], recentlyAdded: [CargoTopShelfItem]) -> [CargoTopShelfItem] {
        func isHTTPS(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" }
        let staged = (nowPlaying + continueWatching).map { ($0, CargoTopShelfSection.continueWatching) }
            + recentlyAdded.map { ($0, CargoTopShelfSection.recentlyAdded) }
        var seen = Set<String>()
        var result: [CargoTopShelfItem] = []
        for (staged, section) in staged {
            if section == .continueWatching, result.count == continueWatchingLimit { continue }
            guard isHTTPS(staged.posterURL), seen.insert(staged.libraryItemID).inserted else { continue }
            var item = staged
            item.section = section
            if let backdrop = item.backdropURL, !isHTTPS(backdrop) { item = item.withoutBackdrop() }
            result.append(item)
            if result.count == maxItems { break }
        }
        return result
    }

    /// Items of one section, in cache order.
    public func items(in section: CargoTopShelfSection) -> [CargoTopShelfItem] {
        items.filter { $0.section == section }
    }

    public init(snapshot: CargoRemoteSnapshot, now: Date = Date()) {
        func item(_ library: CargoRemoteLibraryItem, season: Int?, episode: Int?, progress: Double?) -> CargoTopShelfItem? {
            // A video has no TMDB poster. Its art is the thumbnail.
            let isVideo = library.kind == .video
            let art = isVideo ? library.videoThumbnailURL : library.metadata?.posterURL.flatMap(URL.init(string:))
            guard let url = art else { return nil }
            return CargoTopShelfItem(libraryItemID: library.id, title: library.title, season: season, episode: episode, posterURL: url, progress: progress, isVideo: isVideo)
        }
        let libraryByID = Dictionary(snapshot.library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let playing = snapshot.players
            .filter { [.playing, .paused, .loading].contains($0.status) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { player -> CargoTopShelfItem? in
                guard let id = player.libraryItemID, let library = libraryByID[id] else { return nil }
                // Left open in the credits: the episode is over, so offer the next one.
                // A movie, or a show with no next episode, follows the Continue Watching rule below.
                if CargoContinueWatching.isAtEnd(position: player.positionSeconds, duration: player.durationSeconds) {
                    guard let season = player.season, let episode = player.episode else { return nil }
                    let ended = CargoEpisodeKey(season: season, episode: episode)
                    guard let next = snapshot.libraryEpisodes(of: library)
                        .first(where: { $0 > ended && !snapshot.isWatched(library, episode: $0) }) else { return nil }
                    return item(library, season: next.season, episode: next.episode, progress: nil)
                }
                var fraction: Double?
                if let duration = player.durationSeconds, duration > 0, player.positionSeconds > 0 {
                    fraction = min(max(player.positionSeconds / duration, 0), 1)
                }
                return item(library, season: player.season, episode: player.episode, progress: fraction)
            }
        let resume = snapshot.continueWatching(now: now).compactMap {
            item($0.libraryItem, season: $0.season, episode: $0.episode, progress: $0.fraction ?? ($0.isUpNext ? nil : 0.01))
        }
        // A shelf with Show in All and Home off (Practice) stays out of Recently Added.
        let recent = snapshot.visibleLibrary
            .filter { CargoShelf.showsInHome(shelfID: $0.shelfID, shelves: snapshot.shelves) }
            .sorted { $0.addedAt > $1.addedAt }
            .prefix(Self.recentlyAddedLimit)
            .compactMap { item($0, season: nil, episode: nil, progress: nil) }
        self.init(items: Self.ordered(nowPlaying: playing, continueWatching: resume, recentlyAdded: recent), updatedAt: now)
    }
}

/// The cache file in the App Group container.
public struct CargoTopShelfCacheStore: Sendable {
    private let fileURL: URL?

    /// tvOS lets an app write only to `Library/Caches` in the App Group
    /// container. A write to the container root fails.
    public init(fileURL: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: CargoTopShelfCache.appGroup)?
        .appendingPathComponent("Library/Caches/topshelf.json")) {
        self.fileURL = fileURL
    }

    public func read() -> CargoTopShelfCache? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CargoTopShelfCache.self, from: data)
    }

    /// Returns true when the items changed and the file was written.
    @discardableResult
    public func write(_ cache: CargoTopShelfCache) -> Bool {
        guard let fileURL else { return false }
        if let existing = read(), existing.items == cache.items { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(cache) else { return false }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            NSLog("Cargo Top Shelf: could not write the cache: %@", error.localizedDescription)
            return false
        }
    }

    public func clear() {
        guard let fileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - Shared credentials

/// What the Top Shelf extension needs to reach the resident. One Keychain item
/// in a shared access group, never UserDefaults.
public struct CargoSharedCredentials: Codable, Equatable, Sendable {
    public let address: String
    public let clientID: UUID
    public let token: String

    public init(address: String, clientID: UUID, token: String) {
        self.address = address
        self.clientID = clientID
        self.token = token
    }
}

public struct CargoSharedCredentialStore: Sendable {
    /// Both targets carry `CargoKeychainAccessGroup` in Info.plist, set to
    /// `$(AppIdentifierPrefix)app.cargo.CargoTVOS.shared`.
    public static let accessGroupInfoKey = "CargoKeychainAccessGroup"
    private static let service = "app.cargo.CargoTVOS.shared"
    private static let account = "resident"

    private let accessGroup: String?

    public init(bundle: Bundle = .main) {
        let value = bundle.object(forInfoDictionaryKey: Self.accessGroupInfoKey) as? String
        // An unexpanded or empty value means an unsigned build: use the default group.
        accessGroup = value.flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
    }

    private func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func read() -> CargoSharedCredentials? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(CargoSharedCredentials.self, from: data)
    }

    @discardableResult
    public func save(_ credentials: CargoSharedCredentials) -> Bool {
        guard let data = try? JSONEncoder().encode(credentials) else { return false }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(baseQuery() as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery()
            item.merge(attributes) { _, new in new }
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    public func delete() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
