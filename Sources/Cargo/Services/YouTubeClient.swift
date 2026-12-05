import CargoRemoteKit
import Foundation

/// The YouTube Data API v3, for search only. It uses URLSession and no
/// dependency. The key goes in the query string of each request. Nothing here
/// logs the key or a URL, and no error text holds one.
@MainActor
final class YouTubeClient {
    enum ClientError: LocalizedError, Equatable {
        case noKey
        case emptyQuery
        case quotaExceeded
        /// The Discover budget for today is spent. Search and the pages are not affected.
        case budgetUsed
        case videoNotFound
        case channelNotFound
        case badChannel
        case rejected(String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .noKey: "Set the YouTube Data API key first: cargoctl youtube key set."
            case .emptyQuery: "The query cannot be empty."
            case .quotaExceeded: CargoYouTubeQuota.message
            case .budgetUsed: "The Discover budget for today is used up."
            case .videoNotFound: "YouTube has no video with that ID."
            case .channelNotFound: "YouTube has no channel with that ID or handle."
            case .badChannel: "Use a channel ID (UC and 22 characters) or a @handle."
            case .rejected(let message): "YouTube refused the request: \(message)"
            case .network(let message): "Cargo could not reach YouTube: \(message)"
            }
        }
    }

    /// The Discover job sets this for its task. Every API call of that task counts against the daily budget
    /// and stops when the budget is spent. A search or a page that a person opens is not counted.
    @TaskLocal static var discoverSpend: YouTubeDiscoverSpend?

    /// Sends one request and returns the body and the HTTP status.
    typealias Fetch = @Sendable (URL) async throws -> (Data, Int)

    static let host = "www.googleapis.com"
    static let maxResults = 25
    static let cacheLifetime: TimeInterval = 24 * 60 * 60

    private let keyProvider: @MainActor () -> String?
    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private let cache = CargoIMDbLiteCache<String, [CargoSearchHit]>(
        capacity: 100, lifetime: YouTubeClient.cacheLifetime, fallbackLifetime: 0
    )
    /// Video pages and channel pages. Each costs 1 or 2 units and stays 24 hours, like a search.
    private let videoCache = CargoIMDbLiteCache<String, CargoYouTubeVideoDetail>(
        capacity: 200, lifetime: YouTubeClient.cacheLifetime, fallbackLifetime: 0
    )
    private let channelCache = CargoIMDbLiteCache<String, ChannelInfo>(
        capacity: 100, lifetime: YouTubeClient.cacheLifetime, fallbackLifetime: 0
    )
    private let uploadsCache = CargoIMDbLiteCache<String, UploadsPage>(
        capacity: 200, lifetime: YouTubeClient.cacheLifetime, fallbackLifetime: 0
    )
    /// No API call before this time, after a `quotaExceeded` answer.
    private(set) var quotaBlockedUntil: Date?
    /// How many API calls this client sent. Tests read it.
    private(set) var requestCount = 0

    init(
        keyProvider: @escaping @MainActor () -> String?,
        fetch: @escaping Fetch = YouTubeClient.liveFetch,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.keyProvider = keyProvider
        self.fetch = fetch
        self.now = now
    }

    nonisolated static let liveFetch: Fetch = { url in
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// True when a key is saved. The key itself stays inside the client.
    var hasKey: Bool { keyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }

    /// A plain read of a public URL with the same fetcher, for the channel RSS feeds. It carries no key.
    func feedFetch(_ url: URL) async throws -> (Data, Int) { try await fetch(url) }

    /// The cache key of a query: lowercase, one space between words.
    nonisolated static func normalized(_ query: String) -> String {
        query.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Searches YouTube. A YouTube link returns its one video and makes no `search.list` call.
    /// A repeat of a query within 24 hours makes no API call.
    func search(query: String) async throws -> [CargoSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClientError.emptyQuery }
        if let id = CargoYouTubeLink.videoID(from: trimmed) {
            return try await cache.value(for: "id:\(id)") { [self] in try await lookup(videoID: id) }.0
        }
        let normalized = Self.normalized(trimmed)
        return try await cache.value(for: "q:\(normalized)") { [self] in try await searchVideos(query: normalized) }.0
    }

    // MARK: - Video and channel pages (videos.list, channels.list, playlistItems.list: 1 unit each)

    /// The details of one video. `videos.list` only, never `search.list`.
    func videoDetail(videoID: String) async throws -> CargoYouTubeVideoDetail {
        guard CargoYouTubeLink.isValidID(videoID) else { throw ClientError.videoNotFound }
        return try await videoCache.value(for: videoID) { [self] in try await loadVideoDetail(videoID: videoID) }.0
    }

    private func loadVideoDetail(videoID: String) async throws -> CargoYouTubeVideoDetail {
        let details = try await videoDetails(ids: [videoID], part: "snippet,contentDetails,statistics")
        guard let video = details[videoID], let snippet = video.snippet else { throw ClientError.videoNotFound }
        return CargoYouTubeVideoDetail(
            videoID: videoID,
            title: CargoListPage.decodeEntities(snippet.title),
            channelID: snippet.channelId,
            channelTitle: snippet.channelTitle,
            publishedAt: snippet.publishedAt,
            durationSeconds: video.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:)),
            viewCount: video.statistics?.viewCount.flatMap { Int($0) },
            description: snippet.description ?? "",
            thumbnailURL: snippet.thumbnails?.large,
            isLive: snippet.liveBroadcastContent == "live" ? true : nil
        )
    }

    /// One channel and one page of its uploads (25, newest first). The channel answer and each page stay 24 hours.
    func channelPage(channel: String, pageToken: String?) async throws -> CargoYouTubeChannelPage {
        guard let ref = CargoYouTubeChannelRef(channel) else { throw ClientError.badChannel }
        let info = try await channelCache.value(for: ref.text) { [self] in try await loadChannelInfo(ref: ref) }.0
        var uploads = UploadsPage(hits: [], nextPageToken: nil)
        if let playlist = info.uploadsPlaylistID {
            uploads = try await uploadsCache.value(for: "\(playlist)|\(pageToken ?? "")") { [self] in
                try await loadUploads(playlist: playlist, pageToken: pageToken)
            }.0
        }
        return CargoYouTubeChannelPage(
            channelID: info.id, title: info.title, handle: info.handle, avatarURL: info.avatarURL,
            subscriberCount: info.subscriberCount, uploads: uploads.hits, nextPageToken: uploads.nextPageToken
        )
    }

    private func loadChannelInfo(ref: CargoYouTubeChannelRef) async throws -> ChannelInfo {
        let parameters: [String: String]
        switch ref {
        case .id(let id): parameters = ["part": "snippet,statistics,contentDetails", "id": id]
        case .handle(let handle): parameters = ["part": "snippet,statistics,contentDetails", "forHandle": handle]
        }
        let body = try await call("channels", parameters)
        guard let item = try Self.decode(ChannelResponse.self, from: body).items?.first else {
            throw ClientError.channelNotFound
        }
        return ChannelInfo(
            id: item.id, title: CargoListPage.decodeEntities(item.snippet.title), handle: item.snippet.customUrl,
            avatarURL: item.snippet.thumbnails?.best,
            subscriberCount: item.statistics?.hiddenSubscriberCount == true
                ? nil : item.statistics?.subscriberCount.flatMap { Int($0) },
            uploadsPlaylistID: item.contentDetails?.relatedPlaylists?.uploads
        )
    }

    private func loadUploads(playlist: String, pageToken: String?) async throws -> UploadsPage {
        var parameters = ["part": "contentDetails", "playlistId": playlist, "maxResults": String(Self.maxResults)]
        if let pageToken, !pageToken.isEmpty { parameters["pageToken"] = pageToken }
        let body = try await call("playlistItems", parameters)
        let page = try Self.decode(PlaylistResponse.self, from: body)
        let ids = page.items.compactMap { $0.contentDetails.videoId }
        guard !ids.isEmpty else { return UploadsPage(hits: [], nextPageToken: page.nextPageToken) }
        let details = try await videoDetails(ids: ids, part: "snippet,contentDetails")
        let hits = ids.compactMap { id -> CargoSearchHit? in
            guard let video = details[id], let snippet = video.snippet else { return nil }
            // Skip upcoming broadcasts and videos that are private or gone. A live stream stays, with a LIVE badge.
            let broadcast = snippet.liveBroadcastContent ?? "none"
            if broadcast == "upcoming" { return nil }
            let seconds = video.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:))
            if seconds == 0 && broadcast != "live" { return nil }
            return Self.hit(
                id: id, title: CargoListPage.decodeEntities(snippet.title), snippet: snippet, durationSeconds: seconds
            )
        }
        return UploadsPage(hits: hits, nextPageToken: page.nextPageToken)
    }

    // MARK: - Channel follow (#248): channels.list once on follow, then one playlistItems.list per check

    /// The channel behind a channel ID or handle. `channels.list`, 1 unit, cached 24 hours.
    func followChannelInfo(channel: String) async throws -> ChannelInfo {
        guard let ref = CargoYouTubeChannelRef(channel) else { throw ClientError.badChannel }
        return try await channelCache.value(for: ref.text) { [self] in try await loadChannelInfo(ref: ref) }.0
    }

    /// The IDs of the newest uploads, newest first. `playlistItems.list`, 1 unit. It skips the cache, so
    /// every check sees the live feed.
    func latestUploadIDs(playlist: String, count: Int) async throws -> [String] {
        let body = try await call("playlistItems", [
            "part": "contentDetails", "playlistId": playlist, "maxResults": String(max(1, min(count, Self.maxResults)))
        ])
        return try Self.decode(PlaylistResponse.self, from: body).items.compactMap { $0.contentDetails.videoId }
    }

    /// What a follow check needs to know about new uploads. `videos.list`, 1 unit for up to 50 IDs.
    /// A video that is live, upcoming or private has no entry.
    func downloadableUploads(ids: [String]) async throws -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        let details = try await videoDetails(ids: ids, part: "snippet,contentDetails")
        var result: [String: String] = [:]
        for (id, video) in details {
            guard let snippet = video.snippet, (snippet.liveBroadcastContent ?? "none") == "none" else { continue }
            let seconds = video.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:))
            if seconds == 0 { continue }
            result[id] = CargoListPage.decodeEntities(snippet.title)
        }
        return result
    }

    // MARK: - API calls

    private func searchVideos(query: String) async throws -> [CargoSearchHit] {
        let body = try await call("search", [
            "part": "snippet", "type": "video", "maxResults": String(Self.maxResults), "q": query
        ])
        let items = try Self.decode(SearchResponse.self, from: body).items
        // Live streams stay (Play now only). Upcoming broadcasts have nothing to play yet, so they go.
        let candidates = items.filter { $0.id.videoId != nil && ($0.snippet.liveBroadcastContent ?? "none") != "upcoming" }
        guard !candidates.isEmpty else { return [] }
        let ids = candidates.compactMap(\.id.videoId)
        let details = try await videoDetails(ids: ids, part: "contentDetails")
        return candidates.compactMap { item in
            guard let id = item.id.videoId else { return nil }
            let seconds = details[id]?.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:))
            // A zero length marks a live stream or a premiere that has not started.
            if seconds == 0 && item.snippet.liveBroadcastContent != "live" { return nil }
            return Self.hit(
                id: id, title: CargoListPage.decodeEntities(item.snippet.title), snippet: item.snippet,
                durationSeconds: seconds
            )
        }
    }

    private func lookup(videoID: String) async throws -> [CargoSearchHit] {
        let details = try await videoDetails(ids: [videoID], part: "snippet,contentDetails")
        guard let video = details[videoID], let snippet = video.snippet else { throw ClientError.videoNotFound }
        let seconds = video.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:))
        return [Self.hit(id: videoID, title: snippet.title, snippet: snippet, durationSeconds: seconds)]
    }

    private func videoDetails(ids: [String], part: String) async throws -> [String: VideoItem] {
        let body = try await call("videos", ["part": part, "id": ids.joined(separator: ",")])
        let items = try Self.decode(VideoResponse.self, from: body).items
        return Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func hit(id: String, title: String, snippet: Snippet, durationSeconds: Int?) -> CargoSearchHit {
        CargoSearchHit(
            sourceID: "youtube",
            title: title,
            artworkURL: snippet.thumbnails?.best,
            ref: .youtubeVideo(id: id),
            channel: snippet.channelTitle,
            durationSeconds: snippet.liveBroadcastContent == "live" ? nil : durationSeconds,
            publishedAt: snippet.publishedAt,
            isLive: snippet.liveBroadcastContent == "live" ? true : nil
        )
    }

    /// One API call. It checks the quota block and the key, and maps the HTTP errors.
    func call(_ endpoint: String, _ parameters: [String: String]) async throws -> Data {
        if let until = quotaBlockedUntil {
            if now() < until { throw ClientError.quotaExceeded }
            quotaBlockedUntil = nil
        }
        guard let key = keyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ClientError.noKey
        }
        if let spend = Self.discoverSpend {
            guard spend.reserve(endpoint == "search" ? CargoYouTubeDiscoverPlan.topicSeedUnits : 1) else {
                throw ClientError.budgetUsed
            }
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = "/youtube/v3/\(endpoint)"
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "key", value: key)]
        guard let url = components.url else { throw ClientError.rejected("bad request") }
        requestCount += 1
        let data: Data
        let status: Int
        do {
            (data, status) = try await fetch(url)
        } catch {
            // `localizedDescription` of a URLError holds no URL.
            throw ClientError.network((error as? URLError)?.localizedDescription ?? "the request failed")
        }
        guard (200..<300).contains(status) else {
            let failure = try? JSONDecoder().decode(ErrorResponse.self, from: data).error
            if status == 403, failure?.errors?.contains(where: { $0.reason == "quotaExceeded" }) == true {
                quotaBlockedUntil = CargoYouTubeQuota.nextReset(after: now())
                throw ClientError.quotaExceeded
            }
            throw ClientError.rejected(failure?.message ?? "HTTP \(status)")
        }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw ClientError.rejected("unexpected answer")
        }
    }

    // MARK: - Wire shapes of the Data API

    private struct ErrorResponse: Decodable {
        struct Failure: Decodable {
            struct Detail: Decodable { let reason: String? }
            let message: String?
            let errors: [Detail]?
        }
        let error: Failure
    }

    struct Snippet: Decodable {
        struct Thumbnail: Decodable { let url: String? }
        struct Thumbnails: Decodable {
            let medium: Thumbnail?
            let high: Thumbnail?
            let `default`: Thumbnail?
            let standard: Thumbnail?
            var best: String? { (medium ?? high ?? `default`)?.url }
            /// The large picture of the video page.
            var large: String? { (standard ?? high ?? medium ?? `default`)?.url }
        }
        let title: String
        let channelId: String?
        let description: String?
        let channelTitle: String?
        let publishedAt: String?
        let liveBroadcastContent: String?
        let thumbnails: Thumbnails?
    }

    struct SearchResponse: Decodable {
        struct Item: Decodable {
            struct ID: Decodable { let videoId: String? }
            let id: ID
            let snippet: Snippet
        }
        let items: [Item]
    }

    struct VideoItem: Decodable {
        struct Content: Decodable { let duration: String? }
        let id: String
        let snippet: Snippet?
        let contentDetails: Content?
        let statistics: Statistics?
    }

    struct Statistics: Decodable { let viewCount: String? }

    struct ChannelInfo: Sendable {
        let id: String
        let title: String
        let handle: String?
        let avatarURL: String?
        let subscriberCount: Int?
        let uploadsPlaylistID: String?
    }

    struct UploadsPage: Sendable {
        let hits: [CargoSearchHit]
        let nextPageToken: String?
    }

    private struct ChannelResponse: Decodable {
        struct Snippet: Decodable {
            let title: String
            let customUrl: String?
            let thumbnails: Snippet_Thumbnails?
        }
        typealias Snippet_Thumbnails = YouTubeClient.Snippet.Thumbnails
        struct Stats: Decodable {
            let subscriberCount: String?
            let hiddenSubscriberCount: Bool?
        }
        struct Content: Decodable {
            struct Related: Decodable { let uploads: String? }
            let relatedPlaylists: Related?
        }
        struct Item: Decodable {
            let id: String
            let snippet: Snippet
            let statistics: Stats?
            let contentDetails: Content?
        }
        let items: [Item]?
    }

    struct PlaylistResponse: Decodable {
        struct Item: Decodable {
            struct Details: Decodable { let videoId: String? }
            let contentDetails: Details
        }
        let items: [Item]
        let nextPageToken: String?
    }

    struct VideoResponse: Decodable {
        let items: [VideoItem]
    }
}

/// `youtube`: YouTube search through the Data API.
@MainActor
struct YouTubeSearcher: CargoSearcher {
    let client: YouTubeClient
    let id = "youtube"
    let displayName = "YouTube"

    func search(query: String) async throws -> [CargoSearchHit] {
        try await client.search(query: query)
    }
}
