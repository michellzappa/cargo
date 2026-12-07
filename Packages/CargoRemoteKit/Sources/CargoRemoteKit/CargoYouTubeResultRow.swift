import Foundation

/// One YouTube search result as every screen shows it: thumbnail, title, channel, duration and age.
/// The apps only render it. The text rules live here, so Mac, iPhone and Apple TV agree.
public struct CargoYouTubeResultRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let videoID: String
    public let extensionID: String?
    public let sourceID: String?
    public let title: String
    public let channel: String?
    /// `4:05` or `1:02:03`. Nil when the source gave no duration.
    public let durationText: String?
    /// `3 days ago`. Nil when the source gave no upload date.
    public let ageText: String?
    public let thumbnailURL: URL?
    public let ref: CargoAcquisitionRef
    /// True for a live stream that is on air now. The row shows a LIVE badge, Play now only, and no length.
    public let isLive: Bool
    /// The text of the LIVE badge. One word for every screen.
    public static let liveBadgeText = "LIVE"

    public var isExtensionVideo: Bool { extensionID != nil && sourceID != nil }

    /// Nil for a hit that is neither a YouTube video nor an extension video.
    public init?(hit: CargoSearchHit, now: Date = Date()) {
        switch hit.ref {
        case .youtubeVideo(let videoID):
            self.videoID = videoID
            self.extensionID = nil
            self.sourceID = nil
        case .extensionVideo(let extensionID, let sourceID, let videoID):
            self.videoID = videoID
            self.extensionID = extensionID
            self.sourceID = sourceID
        case .release, .chillEpisode:
            return nil
        }
        id = hit.id
        title = hit.title
        let trimmedChannel = hit.channel?.trimmingCharacters(in: .whitespacesAndNewlines)
        channel = (trimmedChannel?.isEmpty ?? true) ? nil : trimmedChannel
        isLive = hit.isLive == true
        durationText = isLive ? nil : hit.durationSeconds.map { CargoYouTubeDuration.clock(seconds: $0) }
        ageText = isLive ? nil : hit.publishedAt.flatMap { Self.ageText(publishedAt: $0, now: now) }
        thumbnailURL = hit.artworkURL.flatMap { URL(string: $0) }
        ref = hit.ref
    }

    /// The rows of a search answer, in the order of the hits.
    public static func rows(from hits: [CargoSearchHit], now: Date = Date()) -> [CargoYouTubeResultRow] {
        hits.compactMap { CargoYouTubeResultRow(hit: $0, now: now) }
    }

    /// The ID that Play now sends where a Library item ID goes.
    public var playID: String {
        if let extensionID, let sourceID {
            return CargoExtensionVideoPlayID.id(extensionID: extensionID, sourceID: sourceID, videoID: videoID)
        }
        return CargoYouTubePlayID.id(forVideo: videoID)
    }

    /// `Channel · 4:05 · 3 days ago`, with the parts that exist.
    public var detailLine: String {
        [channel, durationText, ageText].compactMap { $0 }.joined(separator: " · ")
    }

    /// `3 days ago` from an ISO 8601 upload date. Nil when the text is not a date.
    public static func ageText(publishedAt: String, now: Date) -> String? {
        guard let date = parse(publishedAt) else { return nil }
        let seconds = Int(now.timeIntervalSince(date))
        guard seconds >= 60 else { return "just now" }
        let units: [(name: String, seconds: Int)] = [
            ("year", 31_536_000), ("month", 2_592_000), ("week", 604_800),
            ("day", 86_400), ("hour", 3_600), ("minute", 60)
        ]
        for unit in units where seconds >= unit.seconds {
            let count = seconds / unit.seconds
            return "\(count) \(unit.name)\(count == 1 ? "" : "s") ago"
        }
        return "just now"
    }

    private static func parse(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

extension CargoRemoteSnapshot {
    /// The resident has the YouTube key and every tool (yt-dlp, deno, ffmpeg). The YouTube search scope,
    /// Get and Play now show only then. Play now needs ffmpeg, so the same check covers it.
    public var isYouTubeReady: Bool { youtube?.connected == true }
}

extension CargoDownloadJob {
    /// The name of the source that runs the job, for a transfer list.
    public var sourceName: String { CargoSourceNames.name(forSourceID: sourceID) }

    /// The ID of the job that downloads one video. One job per video.
    public static func youtubeJobID(_ videoID: String) -> String { "youtube-\(videoID)" }

    /// The video ID a YouTube job downloads. Nil for a job of another source.
    public var youtubeVideoID: String? {
        let prefix = "youtube-"
        guard sourceID == "youtube", id.hasPrefix(prefix) else { return nil }
        let video = String(id.dropFirst(prefix.count))
        return CargoYouTubeLink.isValidID(video) ? video : nil
    }

    public var isInProgress: Bool { state == .queued || state == .running }

    /// The one-line state for a transfer list: `YouTube · Downloading 42%`, `YouTube · Failed: reason`.
    public var statusLine: String {
        let text = step.label.text
        guard state == .failed, let error else { return "\(sourceName) · \(text)" }
        return "\(sourceName) · \(text): \(error)"
    }
}

extension CargoDownloadJobState {
    /// The status of a transfer row. A download job uses the same words and colours as a Put.io
    /// transfer, so every row in Transfers looks the same whatever its source.
    public var transferStatus: CargoRemoteTransferStatus {
        switch self {
        case .queued: .waiting
        case .running: .downloading
        case .done: .completed
        case .failed: .failed
        }
    }
}

extension CargoDownloadJob {
    /// The detail line of a Transfers row: the source first, then the progress or the reason it failed.
    /// The status word is the badge, so the line does not repeat it.
    public var transferLine: String {
        var parts = [sourceName]
        switch state {
        case .running:
            if let progress { parts.append("\(Int((min(max(progress, 0), 1) * 100).rounded()))%") }
        case .failed:
            if let error { parts.append(error) }
        case .queued, .done:
            break
        }
        return parts.joined(separator: " · ")
    }
}

/// The detail line of a Put.io row in Transfers: `Put.io · 42% · 2.1 GB` while it runs, `Put.io · 2.1 GB`
/// after. The same shape as `CargoDownloadJob.transferLine`. Each app formats the size and adds its date.
public enum CargoTransferLine {
    public static func putio(progress: Double, sizeText: String, isActive: Bool) -> String {
        let percent = "\(Int((min(max(progress, 0), 1) * 100).rounded()))%"
        return (["Put.io"] + (isActive ? [percent] : []) + [sizeText]).joined(separator: " · ")
    }
}

/// The display names of the sources, by source ID. One list for every screen.
public enum CargoSourceNames {
    public static func name(forSourceID id: String) -> String {
        switch id {
        case "youtube": "YouTube"
        case "putio": "Put.io"
        case "chill": "Chill"
        default: id.prefix(1).uppercased() + id.dropFirst()
        }
    }
}

extension CargoRemoteLibraryItem {
    /// `Channel · 4:05` for a downloaded video. Nil for other items.
    public var videoDetailLine: String? {
        guard kind == .video else { return nil }
        let length = durationSeconds.map { CargoYouTubeDuration.clock(seconds: $0) }
        let parts = [channel ?? "YouTube", length].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    /// The thumbnail of a video. A video has no poster and no TMDB data. A YouTube video has a YouTube URL.
    /// A local video has a frame the resident made, as a path on the resident's API.
    public var videoThumbnailURL: URL? {
        CargoResidentAddress.resolve(thumbnailURL)
    }
}
