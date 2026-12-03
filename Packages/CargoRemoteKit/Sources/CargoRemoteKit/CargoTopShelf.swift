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
    public var label: String { "S\(season) E\(episode)" }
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

/// One entry per title: a saved position, or the next episode after a
/// finished one (Up Next).
public struct CargoContinueWatchingEntry: Identifiable, Sendable {
    public let libraryItem: CargoRemoteLibraryItem
    public let nextUp: CargoNextUp
    /// The row this entry belongs to.
    public let audience: CargoAudienceID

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

/// What the watch rules read: the Library, the saved positions and the
/// personal catalog. The remote snapshot and `CargoWatchState` both have them.
public protocol CargoWatchData {
    var library: [CargoRemoteLibraryItem] { get }
    var playbackProgress: [CargoRemotePlaybackProgress] { get }
    var personalCatalog: CargoPersonalCatalog { get }
}

/// The watch rules over plain values. The Mac resident uses it, because it
/// holds no remote snapshot.
public struct CargoWatchState: CargoWatchData, Sendable {
    public let library: [CargoRemoteLibraryItem]
    public let playbackProgress: [CargoRemotePlaybackProgress]
    public let personalCatalog: CargoPersonalCatalog

    public init(library: [CargoRemoteLibraryItem], playbackProgress: [CargoRemotePlaybackProgress], personalCatalog: CargoPersonalCatalog) {
        self.library = library
        self.playbackProgress = playbackProgress
        self.personalCatalog = personalCatalog
    }
}

extension CargoRemoteSnapshot: CargoWatchData {}

extension CargoWatchData {
    /// Up Next entries stay this long after the last finished episode.
    public static var upNextWindowSeconds: TimeInterval { 30 * 86_400 }

    public var audienceNames: CargoAudienceNames { personalCatalog.audienceNames }

    /// Saved positions and Up Next episodes of Me, most recent first, one entry per title.
    public var continueWatching: [CargoContinueWatchingEntry] { continueWatching(for: .me) }

    /// Saved positions and Up Next episodes of Together, most recent first.
    public var continueTogether: [CargoContinueWatchingEntry] { continueWatching(for: .together) }

    /// A title is in the row of an audience only when that audience has its
    /// own part in it: a saved position, or a watched episode. A show that only
    /// Together watched does not fill the Me row.
    public func continueWatching(for audience: CargoAudienceID) -> [CargoContinueWatchingEntry] {
        let since = Date().addingTimeInterval(-Self.upNextWindowSeconds)
        return library
            .compactMap { item -> CargoContinueWatchingEntry? in
                let next = nextUp(for: item, audience: audience)
                if next.progress != nil { return .init(libraryItem: item, nextUp: next, audience: audience) }
                guard item.kind == .show, next.episode != nil, let date = next.date, date > since,
                      hasActivity(of: audience, in: item) else { return nil }
                return .init(libraryItem: item, nextUp: next, audience: audience)
            }
            .sorted { ($0.nextUp.date ?? .distantPast) > ($1.nextUp.date ?? .distantPast) }
    }

    /// The episodes on the SSD, in order. Specials (season 0) stay out.
    public func libraryEpisodes(of item: CargoRemoteLibraryItem) -> [CargoEpisodeKey] {
        item.episodes
            .filter { $0.key > 0 }
            .flatMap { season, episodes in episodes.map { CargoEpisodeKey(season: season, episode: $0) } }
            .sorted()
    }

    /// With no audience: watched in any audience (the Watchlist and Watched rule).
    public func isWatched(_ item: CargoRemoteLibraryItem, episode: CargoEpisodeKey? = nil, audience: CargoAudienceID? = nil) -> Bool {
        guard let title = item.personalTitle else { return false }
        guard let audience else { return personalCatalog.isWatched(title, episode: episode?.personalEpisode) }
        return personalCatalog.hasWatched(title, episode: episode?.personalEpisode, by: audience)
    }

    /// Me has seen what any audience watched. Another audience has seen only its own.
    public func hasSeen(_ item: CargoRemoteLibraryItem, episode: CargoEpisodeKey?, as audience: CargoAudienceID) -> Bool {
        guard let title = item.personalTitle else { return false }
        return personalCatalog.hasSeen(title, episode: episode?.personalEpisode, as: audience)
    }

    /// True when the audience has a saved position or a watched episode of this title.
    public func hasActivity(of audience: CargoAudienceID, in item: CargoRemoteLibraryItem) -> Bool {
        if playbackProgress.contains(where: { $0.libraryItemID == item.id && $0.audience == audience }) { return true }
        guard let title = item.personalTitle else { return false }
        return personalCatalog.hasActivity(of: audience, in: title)
    }

    /// The audience a new playback of this item uses.
    public func defaultAudience(for item: CargoRemoteLibraryItem) -> CargoAudienceID {
        personalCatalog.defaultAudience(for: item.personalTitle)
    }

    /// The audience a playback starts with on a screen that keeps a current
    /// audience (Apple TV): the title's remembered choice, else the current one.
    public func playAudience(for item: CargoRemoteLibraryItem, current: CargoAudienceID) -> CargoAudienceID {
        personalCatalog.rememberedAudience(for: item.personalTitle) ?? current
    }

    /// What Play does on a device with no current audience of its own. A show
    /// that another audience has started, with no remembered choice, asks first.
    public func audienceChoice(for item: CargoRemoteLibraryItem, deviceDefault: CargoAudienceID = .me) -> CargoAudienceChoice {
        if let remembered = personalCatalog.rememberedAudience(for: item.personalTitle) { return .use(remembered) }
        let othersStarted = item.kind == .show && CargoAudienceID.known.contains { $0 != deviceDefault && hasActivity(of: $0, in: item) }
        return othersStarted ? .ask : .use(deviceDefault)
    }

    /// Saved positions that are valid and not within 30 seconds of the end.
    public func activeProgress(itemID: String, audience: CargoAudienceID = .me) -> [CargoRemotePlaybackProgress] {
        playbackProgress.filter { progress in
            guard progress.libraryItemID == itemID, progress.audience == audience,
                  progress.positionSeconds > 0, progress.positionSeconds <= 86_400 else { return false }
            if let duration = progress.durationSeconds, duration > 0,
               progress.positionSeconds >= duration - 30 { return false }
            return true
        }
    }

    /// What this audience plays next in a title. Resume reads only the saved
    /// positions of the audience. Up Next skips every episode the audience has seen.
    public func nextUp(for item: CargoRemoteLibraryItem, audience: CargoAudienceID = .me) -> CargoNextUp {
        let progress = activeProgress(itemID: item.id, audience: audience)
        if item.kind == .movie {
            let saved = progress.first { $0.season == nil }
            return .init(episode: nil, progress: saved, date: saved?.updatedAt)
        }
        let episodes = libraryEpisodes(of: item)
        let latestProgress = progress
            .filter { $0.season != nil && $0.episode != nil }
            .max { $0.updatedAt < $1.updatedAt }
        var lastWatched: (key: CargoEpisodeKey, date: Date)?
        if let title = item.personalTitle {
            lastWatched = personalCatalog.entries
                .filter { $0.title.matches(title) && $0.audiences.contains { $0.isSuperset(of: audience) } }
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
           let next = episodes.first(where: { $0 > lastWatched.key && !hasSeen(item, episode: $0, as: audience) }) {
            return .init(episode: next, progress: nil, date: lastWatched.date)
        }
        let first = episodes.first { !hasSeen(item, episode: $0, as: audience) } ?? episodes.first
        return .init(episode: first, progress: nil, date: nil)
    }
}

extension CargoWatchData {
    /// One line per audience for a title page: "Me: Next S1 E3" and
    /// "Me & Anna: Resume S1 E2 at 12:30". Empty until an audience other than
    /// the viewer's has something in the title, so a title nobody shared shows
    /// no extra line.
    public func progressLines(for item: CargoRemoteLibraryItem, viewer: CargoAudienceID = .me) -> [String] {
        guard CargoAudienceID.known.contains(where: { $0 != viewer && hasActivity(of: $0, in: item) }) else { return [] }
        let names = audienceNames
        return CargoAudienceID.known.compactMap { audience in
            guard audience == viewer || hasActivity(of: audience, in: item) else { return nil }
            let next = nextUp(for: item, audience: audience)
            let label = names.name(for: audience)
            if let progress = next.progress {
                let place = next.episode.map { "\($0.label) at " } ?? ""
                return "\(label): Resume \(place)\(Self.clock(progress.positionSeconds))"
            }
            if let episode = next.episode { return "\(label): Next \(episode.label)" }
            return item.kind == .movie && hasWatched(item, by: audience) ? "\(label): Watched" : nil
        }
    }

    private func hasWatched(_ item: CargoRemoteLibraryItem, by audience: CargoAudienceID) -> Bool {
        isWatched(item, audience: audience)
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// What starting playback of a title needs from the person.
public enum CargoAudienceChoice: Equatable, Sendable {
    case use(CargoAudienceID)
    case ask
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

/// One poster on the Top Shelf.
public struct CargoTopShelfItem: Codable, Equatable, Identifiable, Sendable {
    public let libraryItemID: String
    public let title: String
    public let season: Int?
    public let episode: Int?
    /// A TMDB https poster URL.
    public let posterURL: URL
    /// 0...1, or nil for a title with no progress bar.
    public let progress: Double?

    public var id: String { libraryItemID }

    public init(libraryItemID: String, title: String, season: Int? = nil, episode: Int? = nil, posterURL: URL, progress: Double? = nil) {
        self.libraryItemID = libraryItemID
        self.title = title
        self.season = season
        self.episode = episode
        self.posterURL = posterURL
        self.progress = progress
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
    public static let appGroup = "group.app.cargo.CargoTVOS"

    public var items: [CargoTopShelfItem]
    public var updatedAt: Date

    public init(items: [CargoTopShelfItem], updatedAt: Date = Date()) {
        self.items = items
        self.updatedAt = updatedAt
    }

    /// Order: playing or paused titles, Continue Watching, Recently Added. One
    /// item per title (the first wins). Items without an https poster drop out.
    /// At most `maxItems`.
    public static func ordered(nowPlaying: [CargoTopShelfItem], continueWatching: [CargoTopShelfItem], recentlyAdded: [CargoTopShelfItem]) -> [CargoTopShelfItem] {
        var seen = Set<String>()
        var result: [CargoTopShelfItem] = []
        for item in nowPlaying + continueWatching + recentlyAdded {
            guard item.posterURL.scheme?.lowercased() == "https", seen.insert(item.libraryItemID).inserted else { continue }
            result.append(item)
            if result.count == maxItems { break }
        }
        return result
    }

    public init(snapshot: CargoRemoteSnapshot, now: Date = Date()) {
        func item(_ library: CargoRemoteLibraryItem, season: Int?, episode: Int?, progress: Double?) -> CargoTopShelfItem? {
            guard let url = library.metadata?.posterURL.flatMap(URL.init(string:)) else { return nil }
            return CargoTopShelfItem(libraryItemID: library.id, title: library.title, season: season, episode: episode, posterURL: url, progress: progress)
        }
        let libraryByID = Dictionary(snapshot.library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let playing = snapshot.players
            .filter { [.playing, .paused, .loading].contains($0.status) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { player -> CargoTopShelfItem? in
                guard let id = player.libraryItemID, let library = libraryByID[id] else { return nil }
                var fraction: Double?
                if let duration = player.durationSeconds, duration > 0, player.positionSeconds > 0 {
                    fraction = min(max(player.positionSeconds / duration, 0), 1)
                }
                return item(library, season: player.season, episode: player.episode, progress: fraction)
            }
        let resume = snapshot.continueWatching.compactMap {
            item($0.libraryItem, season: $0.season, episode: $0.episode, progress: $0.fraction ?? ($0.isUpNext ? nil : 0.01))
        }
        let recent = snapshot.library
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
