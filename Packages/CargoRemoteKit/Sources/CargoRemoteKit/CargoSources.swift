import Foundation

/// The kind of an acquisition reference. A downloader lists the kinds it takes.
public enum CargoAcquisitionKind: String, Codable, CaseIterable, Equatable, Sendable {
    case release, chillEpisode, youtubeVideo, extensionVideo
}

/// What a downloader must fetch. One case for each kind of thing. The JSON
/// has a `type` key and the fields of that case.
public enum CargoAcquisitionRef: Codable, Equatable, Hashable, Sendable {
    /// A magnet or torrent link.
    case release(url: String)
    case chillEpisode(imdbID: String, season: Int, episode: Int)
    case youtubeVideo(id: String)
    case extensionVideo(extensionID: String, sourceID: String, id: String)

    public var kind: CargoAcquisitionKind {
        switch self {
        case .release: .release
        case .chillEpisode: .chillEpisode
        case .youtubeVideo: .youtubeVideo
        case .extensionVideo: .extensionVideo
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, url, imdbID, season, episode, id, extensionID, sourceID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(CargoAcquisitionKind.self, forKey: .type) {
        case .release:
            self = .release(url: try container.decode(String.self, forKey: .url))
        case .chillEpisode:
            self = .chillEpisode(
                imdbID: try container.decode(String.self, forKey: .imdbID),
                season: try container.decode(Int.self, forKey: .season),
                episode: try container.decode(Int.self, forKey: .episode)
            )
        case .youtubeVideo:
            self = .youtubeVideo(id: try container.decode(String.self, forKey: .id))
        case .extensionVideo:
            self = .extensionVideo(
                extensionID: try container.decode(String.self, forKey: .extensionID),
                sourceID: try container.decode(String.self, forKey: .sourceID),
                id: try container.decode(String.self, forKey: .id)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .release(let url):
            try container.encode(url, forKey: .url)
        case .chillEpisode(let imdbID, let season, let episode):
            try container.encode(imdbID, forKey: .imdbID)
            try container.encode(season, forKey: .season)
            try container.encode(episode, forKey: .episode)
        case .youtubeVideo(let id):
            try container.encode(id, forKey: .id)
        case .extensionVideo(let extensionID, let sourceID, let id):
            try container.encode(extensionID, forKey: .extensionID)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encode(id, forKey: .id)
        }
    }
}

/// One result from a searcher. It names the searcher and carries the
/// reference that a downloader needs.
public struct CargoSearchHit: Codable, Equatable, Identifiable, Sendable {
    public let sourceID: String
    public let title: String
    public let artworkURL: String?
    public let ref: CargoAcquisitionRef
    /// A video hit carries these three. Chill hits leave them nil.
    public let channel: String?
    public let durationSeconds: Int?
    /// ISO 8601 date and time of the upload, as the source gives it.
    public let publishedAt: String?
    /// True for a YouTube live stream that is on air now. Nil (not sent) for every other hit.
    public let isLive: Bool?

    /// Stable within one searcher: the same hit has the same ID.
    public var id: String { "\(sourceID):\(ref.kind.rawValue):\(Self.key(of: ref))" }

    public init(
        sourceID: String, title: String, artworkURL: String? = nil, ref: CargoAcquisitionRef,
        channel: String? = nil, durationSeconds: Int? = nil, publishedAt: String? = nil,
        isLive: Bool? = nil
    ) {
        self.sourceID = sourceID
        self.title = title
        self.artworkURL = artworkURL
        self.ref = ref
        self.channel = channel
        self.durationSeconds = durationSeconds
        self.publishedAt = publishedAt
        self.isLive = isLive
    }

    private enum CodingKeys: String, CodingKey {
        case sourceID, title, artworkURL, ref, channel, durationSeconds, publishedAt, isLive
    }

    private static func key(of ref: CargoAcquisitionRef) -> String {
        switch ref {
        case .release(let url): url
        case .chillEpisode(let imdbID, let season, let episode): "\(imdbID)-\(season)-\(episode)"
        case .youtubeVideo(let id): id
        case .extensionVideo(let extensionID, let sourceID, let id): "\(extensionID)-\(sourceID)-\(id)"
        }
    }
}

public enum CargoDownloadJobState: String, Codable, CaseIterable, Equatable, Sendable {
    case queued, running, done, failed
}

/// One job that a downloader runs. Put.io transfers and local sync jobs keep
/// their own wire types for now.
public struct CargoDownloadJob: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sourceID: String
    public let title: String
    public let state: CargoDownloadJobState
    /// 0 to 1. Nil when the downloader does not know.
    public let progress: Double?
    public let error: String?

    public init(
        id: String, sourceID: String, title: String, state: CargoDownloadJobState,
        progress: Double? = nil, error: String? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.title = title
        self.state = state
        self.progress = progress
        self.error = error
    }
}
