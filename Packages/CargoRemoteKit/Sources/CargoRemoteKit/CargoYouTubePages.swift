import Foundation

/// The details of one YouTube video, for the video page. `videos.list` gives all of it in one call.
/// The apps only render it. The text rules live here, so Mac, iPhone, Apple TV and `cargoctl` agree.
public struct CargoYouTubeVideoDetail: Codable, Equatable, Sendable {
    public let videoID: String
    public let title: String
    public let channelID: String?
    public let channelTitle: String?
    /// ISO 8601 date and time of the upload, as YouTube gives it.
    public let publishedAt: String?
    public let durationSeconds: Int?
    public let viewCount: Int?
    public let description: String
    public let thumbnailURL: String?
    /// True for a live stream that is on air now. Nil (not sent) for other videos.
    public let isLive: Bool?

    public init(
        videoID: String, title: String, channelID: String? = nil, channelTitle: String? = nil,
        publishedAt: String? = nil, durationSeconds: Int? = nil, viewCount: Int? = nil,
        description: String = "", thumbnailURL: String? = nil, isLive: Bool? = nil
    ) {
        self.isLive = isLive
        self.videoID = videoID
        self.title = title
        self.channelID = channelID
        self.channelTitle = channelTitle
        self.publishedAt = publishedAt
        self.durationSeconds = durationSeconds
        self.viewCount = viewCount
        self.description = description
        self.thumbnailURL = thumbnailURL
    }

    public var thumbnail: URL? { thumbnailURL.flatMap { URL(string: $0) } }

    /// The ID that Play now sends where a Library item ID goes.
    public var playID: String { CargoYouTubePlayID.id(forVideo: videoID) }

    /// The public page of the video, for Open in YouTube.
    public var watchURL: URL? { URL(string: "https://www.youtube.com/watch?v=\(videoID)") }

    /// The video as a search hit, so Get and Play now use the same row type as a search result.
    public var hit: CargoSearchHit {
        CargoSearchHit(
            sourceID: "youtube", title: title, artworkURL: thumbnailURL, ref: .youtubeVideo(id: videoID),
            channel: channelTitle, durationSeconds: durationSeconds, publishedAt: publishedAt,
            isLive: isLive
        )
    }

    /// The result row of this video. Never nil, because `hit` is a YouTube video.
    public var resultRow: CargoYouTubeResultRow? { CargoYouTubeResultRow(hit: hit) }

    /// `Mar 4, 2024`. Nil when YouTube gave no upload date.
    public var uploadDateText: String? { CargoYouTubeText.date(publishedAt) }

    public var durationText: String? { isLive == true ? nil : durationSeconds.map { CargoYouTubeDuration.clock(seconds: $0) } }

    public var viewCountText: String? { viewCount.map { CargoYouTubeText.count($0, noun: "view") } }

    /// `Mar 4, 2024 · 12:03 · 1.2M views`, with the parts that exist. The channel has its own link.
    public var metaLine: String {
        [uploadDateText, durationText, viewCountText].compactMap { $0 }.joined(separator: " · ")
    }
}

/// One channel and one page of its uploads, newest first. `playlistItems.list` on the uploads playlist
/// gives the page and one `videos.list` call gives the lengths.
public struct CargoYouTubeChannelPage: Codable, Equatable, Sendable {
    public let channelID: String
    public let title: String
    public let handle: String?
    public let avatarURL: String?
    /// Nil when the channel hides its subscriber count.
    public let subscriberCount: Int?
    public let uploads: [CargoSearchHit]
    /// Pass it back as the page token to read the next 25 uploads. Nil on the last page.
    public let nextPageToken: String?

    public init(
        channelID: String, title: String, handle: String? = nil, avatarURL: String? = nil,
        subscriberCount: Int? = nil, uploads: [CargoSearchHit] = [], nextPageToken: String? = nil
    ) {
        self.channelID = channelID
        self.title = title
        self.handle = handle
        self.avatarURL = avatarURL
        self.subscriberCount = subscriberCount
        self.uploads = uploads
        self.nextPageToken = nextPageToken
    }

    public var avatar: URL? { avatarURL.flatMap { URL(string: $0) } }

    public var subscriberText: String? { subscriberCount.map { CargoYouTubeText.count($0, noun: "subscriber") } }

    /// `@handle · 1.2M subscribers`, with the parts that exist.
    public var metaLine: String { [handle, subscriberText].compactMap { $0 }.joined(separator: " · ") }

    public var uploadRows: [CargoYouTubeResultRow] { CargoYouTubeResultRow.rows(from: uploads) }

    /// This page with the uploads of a later page added behind it.
    public func appending(_ next: CargoYouTubeChannelPage) -> CargoYouTubeChannelPage {
        var seen = Set(uploads.map(\.id))
        let added = next.uploads.filter { seen.insert($0.id).inserted }
        return CargoYouTubeChannelPage(
            channelID: channelID, title: title, handle: handle, avatarURL: avatarURL,
            subscriberCount: subscriberCount, uploads: uploads + added, nextPageToken: next.nextPageToken
        )
    }
}

/// The body of `/v1/youtube/video`.
public struct CargoYouTubeVideoRequest: Codable, Equatable, Sendable {
    public let videoID: String

    public init(videoID: String) { self.videoID = videoID }
}

/// The body of `/v1/youtube/channel`. `channel` is a channel ID (`UC` and 22 characters) or a `@handle`.
public struct CargoYouTubeChannelRequest: Codable, Equatable, Sendable {
    public let channel: String
    public let pageToken: String?

    public init(channel: String, pageToken: String? = nil) {
        self.channel = channel
        self.pageToken = pageToken
    }
}

/// Reads a channel from a channel ID, a `@handle` or a channel link. It makes no network call.
public enum CargoYouTubeChannelRef: Equatable, Sendable {
    case id(String)
    case handle(String)

    /// A channel ID is `UC` and 22 characters of letters, digits, `_` and `-`.
    public static func isValidID(_ text: String) -> Bool {
        text.hasPrefix("UC") && text.utf8.count == 24 && text.utf8.allSatisfy { byte in
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39) || byte == 0x5F || byte == 0x2D
        }
    }

    /// A handle is 3 to 30 characters of letters, digits, `_`, `-` and `.`, after the `@`.
    public static func isValidHandle(_ text: String) -> Bool {
        guard text.count >= 3, text.count <= 30 else { return false }
        return text.utf8.allSatisfy { byte in
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39) || byte == 0x5F || byte == 0x2D || byte == 0x2E
        }
    }

    /// Takes `UC...`, `@name`, `name`, `youtube.com/@name` and `youtube.com/channel/UC...`.
    /// Returns nil for anything else, so a bad value never reaches the API.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        var candidate = trimmed
        if trimmed.contains("/") || trimmed.lowercased().hasPrefix("http") {
            let lower = trimmed.lowercased()
            let withScheme = (lower.hasPrefix("http://") || lower.hasPrefix("https://")) ? trimmed : "https://" + trimmed
            guard let components = URLComponents(string: withScheme), var host = components.host?.lowercased() else {
                return nil
            }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            guard host == "youtube.com" || host == "m.youtube.com" else { return nil }
            let segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if segments.count >= 2, segments[0] == "channel" {
                candidate = segments[1]
            } else if let first = segments.first, first.hasPrefix("@") {
                candidate = first
            } else {
                return nil
            }
        }
        if Self.isValidID(candidate) {
            self = .id(candidate)
        } else {
            let name = candidate.hasPrefix("@") ? String(candidate.dropFirst()) : candidate
            guard Self.isValidHandle(name) else { return nil }
            self = .handle("@" + name)
        }
    }

    /// The text the wire and the cache use: the ID, or the handle with its `@`.
    public var text: String {
        switch self {
        case .id(let id): id
        case .handle(let handle): handle
        }
    }
}

/// Text rules for counts and dates on the YouTube pages.
public enum CargoYouTubeText {
    /// `1 view`, `842 views`, `1.2M views`.
    public static func count(_ value: Int, noun: String) -> String {
        "\(short(value)) \(noun)\(value == 1 ? "" : "s")"
    }

    /// `842`, `1.2K`, `12K`, `1.2M`, `3.4B`.
    public static func short(_ value: Int) -> String {
        let value = max(0, value)
        let units: [(limit: Double, suffix: String)] = [(1_000_000_000, "B"), (1_000_000, "M"), (1_000, "K")]
        let number = Double(value)
        for unit in units where number >= unit.limit {
            let scaled = number / unit.limit
            let text = scaled < 10 ? String(format: "%.1f", (scaled * 10).rounded(.down) / 10) : String(Int(scaled))
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + unit.suffix
        }
        return String(value)
    }

    /// `Mar 4, 2024` from an ISO 8601 date, in UTC. Nil when the text is not a date.
    public static func date(_ iso: String?) -> String? {
        guard let iso, let parsed = parse(iso) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: parsed)
        guard let year = parts.year, let month = parts.month, let day = parts.day, (1...12).contains(month) else {
            return nil
        }
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(names[month - 1]) \(day), \(year)"
    }

    private static func parse(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

/// The description of a video, cut to a few lines until the person expands it.
public enum CargoYouTubeDescription {
    public static let collapsedLines = 4
}
