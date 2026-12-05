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
        case videoNotFound
        case rejected(String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .noKey: "Set the YouTube Data API key first: cargoctl youtube key set."
            case .emptyQuery: "The query cannot be empty."
            case .quotaExceeded: CargoYouTubeQuota.message
            case .videoNotFound: "YouTube has no video with that ID."
            case .rejected(let message): "YouTube refused the request: \(message)"
            case .network(let message): "Cargo could not reach YouTube: \(message)"
            }
        }
    }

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

    // MARK: - API calls

    private func searchVideos(query: String) async throws -> [CargoSearchHit] {
        let body = try await call("search", [
            "part": "snippet", "type": "video", "maxResults": String(Self.maxResults), "q": query
        ])
        let items = try Self.decode(SearchResponse.self, from: body).items
        // Live and upcoming broadcasts have no file to fetch.
        let candidates = items.filter { $0.id.videoId != nil && ($0.snippet.liveBroadcastContent ?? "none") == "none" }
        guard !candidates.isEmpty else { return [] }
        let ids = candidates.compactMap(\.id.videoId)
        let details = try await videoDetails(ids: ids, part: "contentDetails")
        return candidates.compactMap { item in
            guard let id = item.id.videoId else { return nil }
            let seconds = details[id]?.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:))
            // A zero length marks a live stream or a premiere that has not started.
            if seconds == 0 { return nil }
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
            durationSeconds: durationSeconds,
            publishedAt: snippet.publishedAt
        )
    }

    /// One API call. It checks the quota block and the key, and maps the HTTP errors.
    private func call(_ endpoint: String, _ parameters: [String: String]) async throws -> Data {
        if let until = quotaBlockedUntil {
            if now() < until { throw ClientError.quotaExceeded }
            quotaBlockedUntil = nil
        }
        guard let key = keyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ClientError.noKey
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

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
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

    private struct Snippet: Decodable {
        struct Thumbnail: Decodable { let url: String? }
        struct Thumbnails: Decodable {
            let medium: Thumbnail?
            let high: Thumbnail?
            let `default`: Thumbnail?
            var best: String? { (medium ?? high ?? `default`)?.url }
        }
        let title: String
        let channelTitle: String?
        let publishedAt: String?
        let liveBroadcastContent: String?
        let thumbnails: Thumbnails?
    }

    private struct SearchResponse: Decodable {
        struct Item: Decodable {
            struct ID: Decodable { let videoId: String? }
            let id: ID
            let snippet: Snippet
        }
        let items: [Item]
    }

    private struct VideoItem: Decodable {
        struct Content: Decodable { let duration: String? }
        let id: String
        let snippet: Snippet?
        let contentDetails: Content?
    }

    private struct VideoResponse: Decodable {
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
