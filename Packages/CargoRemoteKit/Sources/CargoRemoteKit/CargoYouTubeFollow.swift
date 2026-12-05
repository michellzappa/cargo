import Foundation

/// One followed YouTube channel (#248). The resident checks the channel on a schedule and
/// downloads the newest uploads that it has not seen. The apps only render this and send
/// `youtubeFollow` and `youtubeUnfollow`.
public struct CargoYouTubeFollow: Codable, Equatable, Identifiable, Sendable {
    public let channelID: String
    public var title: String
    public let handle: String?
    public let avatarURL: String?
    /// The channel's uploads playlist, so a check costs one `playlistItems.list` call.
    public let uploadsPlaylistID: String?
    public let followedAt: Date
    /// When the last check finished, with or without an error. Nil before the first check.
    public var lastCheckedAt: Date?
    /// The error of the last check. Nil when it worked.
    public var lastError: String?
    /// Videos that the resident already queued or skipped. A video never downloads twice, so a
    /// video that watched clean-up removed does not come back. Newest first, capped.
    public var seenVideoIDs: [String]

    public var id: String { channelID }

    public init(
        channelID: String, title: String, handle: String? = nil, avatarURL: String? = nil,
        uploadsPlaylistID: String? = nil, followedAt: Date, lastCheckedAt: Date? = nil,
        lastError: String? = nil, seenVideoIDs: [String] = []
    ) {
        self.channelID = channelID
        self.title = title
        self.handle = handle
        self.avatarURL = avatarURL
        self.uploadsPlaylistID = uploadsPlaylistID
        self.followedAt = followedAt
        self.lastCheckedAt = lastCheckedAt
        self.lastError = lastError
        self.seenVideoIDs = seenVideoIDs
    }

    /// The line a list shows under the name: the handle, then the state of the last check.
    public var detailLine: String {
        var parts: [String] = []
        if let handle, !handle.isEmpty { parts.append(handle.hasPrefix("@") ? handle : "@" + handle) }
        if let lastError {
            parts.append(lastError)
        } else if let lastCheckedAt {
            parts.append("Checked " + CargoYouTubeFollowRules.checkedText(lastCheckedAt))
        } else {
            parts.append("Not checked yet")
        }
        return parts.joined(separator: " · ")
    }
}

/// The rules of channel follow. One place, so the resident and its tests agree.
public enum CargoYouTubeFollowRules {
    /// Each check reads this many of the newest uploads of a channel.
    public static let keepNewest = 5
    /// A channel is due this long after its last check.
    public static let checkInterval: TimeInterval = 3 * 60 * 60
    /// The ledger keeps this many video IDs per channel.
    public static let seenLimit = 50

    /// True when the channel was never checked or the interval passed.
    public static func isDue(_ follow: CargoYouTubeFollow, now: Date) -> Bool {
        guard let last = follow.lastCheckedAt else { return true }
        return now.timeIntervalSince(last) >= checkInterval
    }

    /// The videos of the feed (newest first) that the ledger has not seen, in feed order, at most `keepNewest`.
    public static func newVideoIDs(latest: [String], follow: CargoYouTubeFollow) -> [String] {
        let seen = Set(follow.seenVideoIDs)
        var result: [String] = []
        for id in latest.prefix(keepNewest) where !seen.contains(id) && CargoYouTubeLink.isValidID(id) {
            if !result.contains(id) { result.append(id) }
        }
        return result
    }

    /// The ledger after a check: the new IDs first, then the old ones, capped.
    public static func ledger(adding ids: [String], to seen: [String]) -> [String] {
        var result: [String] = []
        for id in ids + seen where !result.contains(id) { result.append(id) }
        return Array(result.prefix(seenLimit))
    }

    /// `3 hr. ago` style text for a list line.
    static func checkedText(_ date: Date) -> String {
        let style = RelativeDateTimeFormatter()
        style.unitsStyle = .abbreviated
        return style.localizedString(for: date, relativeTo: Date())
    }
}

public extension Sequence where Element == CargoYouTubeFollow {
    /// The channels, sorted by name.
    var sortedByTitle: [CargoYouTubeFollow] {
        sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

public extension CargoRemoteSnapshot {
    /// True when the resident follows the channel. Every screen reads it for the Follow button.
    func isFollowingYouTube(channelID: String) -> Bool {
        youtubeFollows?.contains { $0.channelID == channelID } == true
    }
}
