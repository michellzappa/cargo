import Foundation
import Security

// MARK: - Continue Watching (one rule for the app and the Top Shelf)

public struct CargoContinueWatchingEntry: Identifiable, Sendable {
    public let libraryItem: CargoRemoteLibraryItem
    public let progress: CargoRemotePlaybackProgress

    public var id: String { progress.id }
    public var season: Int? { progress.season }
    public var episode: Int? { progress.episode }

    /// 0...1. A progress row with no known duration counts as barely started.
    public var fraction: Double {
        guard let duration = progress.durationSeconds, duration > 0 else { return 0.01 }
        return min(max(progress.positionSeconds / duration, 0), 1)
    }
}

extension CargoRemoteSnapshot {
    /// In-progress titles, most recent first. Drops rows with a bad position
    /// and rows within 30 seconds of the end.
    public var continueWatching: [CargoContinueWatchingEntry] {
        let libraryByID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return playbackProgress
            .filter { $0.positionSeconds > 0 && $0.positionSeconds <= 86_400 }
            .compactMap { progress in
                guard let item = libraryByID[progress.libraryItemID] else { return nil }
                if let duration = progress.durationSeconds, duration > 0,
                   progress.positionSeconds >= duration - 30 { return nil }
                return CargoContinueWatchingEntry(libraryItem: item, progress: progress)
            }
            .sorted { $0.progress.updatedAt > $1.progress.updatedAt }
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

// MARK: - Top Shelf content

public struct CargoTopShelfEntry: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let posterURL: URL?
    /// 0...1, or nil for a title with no progress bar.
    public let progress: Double?
    public let display: CargoDeepLink
    public let play: CargoDeepLink
}

public struct CargoTopShelfSection: Equatable, Sendable {
    public let title: String
    public let entries: [CargoTopShelfEntry]
}

public enum CargoTopShelfContent {
    public static let recentlyAddedLimit = 12

    /// Now Playing, Continue Watching and Recently Added. Empty sections are
    /// dropped. A title in Now Playing is not repeated in Continue Watching.
    public static func sections(from snapshot: CargoRemoteSnapshot) -> [CargoTopShelfSection] {
        let libraryByID = Dictionary(snapshot.library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sections: [CargoTopShelfSection] = []

        var seenNowPlaying = Set<String>()
        var nowPlaying: [CargoTopShelfEntry] = []
        let active = snapshot.players
            .filter { [.playing, .paused, .loading].contains($0.status) }
            .sorted { $0.updatedAt > $1.updatedAt }
        for player in active {
            guard let itemID = player.libraryItemID, let item = libraryByID[itemID] else { continue }
            let key = progressKey(itemID, player.season, player.episode)
            guard seenNowPlaying.insert(key).inserted else { continue }
            var fraction: Double?
            if let duration = player.durationSeconds, duration > 0, player.positionSeconds > 0 {
                fraction = min(max(player.positionSeconds / duration, 0), 1)
            }
            nowPlaying.append(entry(item, id: "now:" + key, season: player.season, episode: player.episode, progress: fraction))
        }
        if !nowPlaying.isEmpty { sections.append(CargoTopShelfSection(title: "Now Playing", entries: nowPlaying)) }

        let resume = snapshot.continueWatching
            .filter { !seenNowPlaying.contains(progressKey($0.libraryItem.id, $0.season, $0.episode)) }
            .map { entry($0.libraryItem, id: "continue:" + $0.id, season: $0.season, episode: $0.episode, progress: $0.fraction) }
        if !resume.isEmpty { sections.append(CargoTopShelfSection(title: "Continue Watching", entries: resume)) }

        let recent = snapshot.library
            .sorted { $0.addedAt > $1.addedAt }
            .prefix(recentlyAddedLimit)
            .map { entry($0, id: "recent:" + $0.id, season: nil, episode: nil, progress: nil) }
        if !recent.isEmpty { sections.append(CargoTopShelfSection(title: "Recently Added", entries: recent)) }

        return sections
    }

    private static func progressKey(_ id: String, _ season: Int?, _ episode: Int?) -> String {
        guard let season, let episode else { return id }
        return CargoRemotePlaybackProgress.episodeID(libraryItemID: id, season: season, episode: episode)
    }

    private static func entry(
        _ item: CargoRemoteLibraryItem, id: String, season: Int?, episode: Int?, progress: Double?
    ) -> CargoTopShelfEntry {
        let hasEpisode = season != nil && episode != nil
        return CargoTopShelfEntry(
            id: id,
            title: item.title,
            posterURL: item.metadata?.posterURL.flatMap(URL.init(string:)),
            progress: progress,
            display: .title(id: item.id),
            play: .play(id: item.id, season: hasEpisode ? season : nil, episode: hasEpisode ? episode : nil)
        )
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

extension CargoRemoteAPIClient {
    /// A client for the Top Shelf extension: every request ends within `timeout` seconds.
    public static func topShelf(credentials: CargoSharedCredentials, timeout: TimeInterval = 5) -> CargoRemoteAPIClient? {
        guard var components = URLComponents(string: credentials.address),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.host != nil else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let baseURL = components.url else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        return CargoRemoteAPIClient(
            baseURL: baseURL, token: credentials.token, clientID: credentials.clientID,
            session: URLSession(configuration: configuration)
        )
    }
}
