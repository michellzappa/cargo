import CargoRemoteKit
import Foundation

/// The quota that one Discover job may spend. The job sets it as a task-local, and `YouTubeClient.call`
/// reserves the cost of each request before it sends the request.
@MainActor
final class YouTubeDiscoverSpend {
    private(set) var budget: CargoYouTubeDiscoverBudget

    init(budget: CargoYouTubeDiscoverBudget) { self.budget = budget }

    func reserve(_ units: Int) -> Bool {
        guard budget.canSpend(units) else { return false }
        budget.spend(units)
        return true
    }
}

/// One video as Discover reads it: `videos.list` with snippet, contentDetails and statistics.
struct YouTubeDiscoverVideo: Sendable, Equatable {
    let videoID: String
    let title: String
    let channelID: String?
    let channelTitle: String?
    let publishedAt: Date
    let durationSeconds: Int?
    let viewCount: Int?
    let thumbnailURL: String?
    let isLive: Bool
}

// The Discover calls. They use `videos.list`, `playlistItems.list` and `channelSections.list` at 1 unit each,
// and the channel RSS feed at no cost. The key stays in `call`. Nothing here logs a URL.
extension YouTubeClient {
    /// `videos.list` for any number of IDs, 50 per call.
    func discoverVideos(ids: [String]) async throws -> [YouTubeDiscoverVideo] {
        var result: [YouTubeDiscoverVideo] = []
        var seen = Set<String>()
        let unique = ids.filter { CargoYouTubeLink.isValidID($0) && seen.insert($0).inserted }
        for start in stride(from: 0, to: unique.count, by: 50) {
            let chunk = Array(unique[start..<min(start + 50, unique.count)])
            let body = try await call("videos", [
                "part": "snippet,contentDetails,statistics", "id": chunk.joined(separator: ","),
                "maxResults": "50"
            ])
            result += Self.discoverVideos(from: try Self.decode(VideoResponse.self, from: body).items)
        }
        return result
    }

    /// The most popular videos of a region, in the order YouTube gives them. One call, 1 unit.
    func trendingVideos(region: String, categoryID: String?) async throws -> [YouTubeDiscoverVideo] {
        var parameters = [
            "part": "snippet,contentDetails,statistics", "chart": "mostPopular", "regionCode": region,
            "maxResults": "25"
        ]
        if let categoryID { parameters["videoCategoryId"] = categoryID }
        let body = try await call("videos", parameters)
        return Self.discoverVideos(from: try Self.decode(VideoResponse.self, from: body).items)
    }

    /// The newest video IDs of a channel. The uploads playlist ID follows from the channel ID. 1 unit.
    func uploadVideoIDs(channelID: String, count: Int) async throws -> [String] {
        guard let playlist = CargoYouTubeFeed.uploadsPlaylistID(channelID: channelID) else { throw ClientError.badChannel }
        return try await playlistVideoIDs(playlist: playlist, count: count)
    }

    /// The video IDs of a playlist, in the order YouTube lists them. 1 unit.
    func playlistVideoIDs(playlist: String, count: Int) async throws -> [String] {
        let body = try await call("playlistItems", [
            "part": "contentDetails", "playlistId": playlist, "maxResults": String(min(max(count, 1), 50))
        ])
        return try Self.decode(PlaylistResponse.self, from: body).items.compactMap { $0.contentDetails.videoId }
    }

    /// A topic search for new videos. 100 units, so the caller runs it at most once a day per topic.
    func searchVideoIDs(query: String, publishedAfter: Date?) async throws -> [String] {
        var params = ["part": "id", "type": "video", "q": query, "maxResults": "15", "order": "relevance"]
        if let publishedAfter {
            params["publishedAfter"] = ISO8601DateFormatter().string(from: publishedAfter)
        }
        let body = try await call("search", params)
        struct Found: Decodable {
            struct Item: Decodable {
                struct ID: Decodable { let videoId: String? }
                let id: ID
            }
            let items: [Item]
        }
        return try Self.decode(Found.self, from: body).items.compactMap(\.id.videoId)
    }

    /// The channels that a channel features on its page. 1 unit.
    func featuredChannelIDs(channelID: String) async throws -> [String] {
        struct Sections: Decodable {
            struct Item: Decodable {
                struct Details: Decodable { let channels: [String]? }
                let contentDetails: Details?
            }
            let items: [Item]?
        }
        let body = try await call("channelSections", ["part": "contentDetails", "channelId": channelID])
        let sections = try Self.decode(Sections.self, from: body)
        var seen = Set<String>()
        return (sections.items ?? []).flatMap { $0.contentDetails?.channels ?? [] }
            .filter { CargoYouTubeChannelRef.isValidID($0) && $0 != channelID && seen.insert($0).inserted }
    }

    /// The channel RSS feed. No quota and no key. A failed read gives an empty list.
    func feedEntries(channelID: String) async -> [CargoYouTubeFeedEntry] {
        guard let url = CargoYouTubeFeed.url(channelID: channelID) else { return [] }
        guard let (data, status) = try? await feedFetch(url), (200..<300).contains(status) else { return [] }
        return CargoYouTubeFeed.parse(data)
    }

    private static func discoverVideos(from items: [VideoItem]) -> [YouTubeDiscoverVideo] {
        items.compactMap { item in
            guard let snippet = item.snippet, let published = snippet.publishedAt.flatMap(parseDate) else { return nil }
            let seconds = item.contentDetails?.duration.flatMap(CargoYouTubeDuration.seconds(fromISO8601:))
            let live = (snippet.liveBroadcastContent ?? "none") != "none" || seconds == 0
            return YouTubeDiscoverVideo(
                videoID: item.id, title: CargoListPage.decodeEntities(snippet.title), channelID: snippet.channelId,
                channelTitle: snippet.channelTitle, publishedAt: published, durationSeconds: seconds,
                viewCount: item.statistics?.viewCount.flatMap { Int($0) }, thumbnailURL: snippet.thumbnails?.best,
                isLive: live
            )
        }
    }

    private static func parseDate(_ text: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}
