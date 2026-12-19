import Foundation

// MARK: - Followed List Sources (cargo#114)

/// How often Cargo re-imports a followed list source.
public enum CargoFollowedListInterval: String, Codable, CaseIterable, Equatable, Identifiable, Sendable {
    case daily
    case weekly
    case monthly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        }
    }

    public var seconds: TimeInterval {
        switch self {
        case .daily: 86_400
        case .weekly: 7 * 86_400
        case .monthly: 30 * 86_400
        }
    }
}

/// A web list (such as Criterion leaving-this-month, MUBI, or a festival feed) that Cargo
/// re-imports on a schedule, surfacing only new titles for review.
public struct CargoFollowedListSource: Codable, Equatable, Identifiable, Sendable {
    /// Cap on stored seen keys so state stays bounded even for long-running feeds.
    public static let maxSeenKeys = 2_000

    public let id: UUID
    public let url: String
    public var name: String
    public var interval: CargoFollowedListInterval
    public var paused: Bool
    public let createdAt: Date
    public var lastCheckedAt: Date?
    public var lastError: String?
    /// Typed TMDB keys (`tmdb:movie:603`) already seen from this source.
    public var seenTitleKeys: [String]
    /// New keys found on the latest check that have not yet been reviewed or dismissed.
    public var pendingKeys: [String]

    public init(
        id: UUID = UUID(),
        url: String,
        name: String,
        interval: CargoFollowedListInterval = .weekly,
        paused: Bool = false,
        createdAt: Date = Date(),
        lastCheckedAt: Date? = nil,
        lastError: String? = nil,
        seenTitleKeys: [String] = [],
        pendingKeys: [String] = []
    ) {
        self.id = id
        self.url = url
        self.name = name
        self.interval = interval
        self.paused = paused
        self.createdAt = createdAt
        self.lastCheckedAt = lastCheckedAt
        self.lastError = lastError
        self.seenTitleKeys = seenTitleKeys
        self.pendingKeys = pendingKeys
    }

    /// True when the source is active and due for a scheduled re-import.
    public func isDue(now: Date = Date()) -> Bool {
        guard !paused else { return false }
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= interval.seconds
    }

    /// Filters a fresh `CargoListImportReview` down to only titles not yet seen from this source
    /// (and not already saved or watched), returning the updated source and the new matches.
    public func recordingCheck(
        review: CargoListImportReview,
        now: Date = Date()
    ) -> (source: CargoFollowedListSource, newMatches: [CargoListImportMatch]) {
        let seen = Set(seenTitleKeys)
        let newMatches = review.matches.filter { match in
            !seen.contains(match.id) && !match.inLibrary && !match.onWatchlist && !match.isWatched
        }

        var next = self
        if next.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next.name = review.sourceName
        }
        next.lastCheckedAt = now
        next.lastError = nil

        var updatedSeen = seenTitleKeys
        var seenLookup = seen
        for match in review.matches where !seenLookup.contains(match.id) {
            seenLookup.insert(match.id)
            updatedSeen.append(match.id)
        }
        if updatedSeen.count > Self.maxSeenKeys {
            updatedSeen = Array(updatedSeen.suffix(Self.maxSeenKeys))
        }
        next.seenTitleKeys = updatedSeen

        var pending = next.pendingKeys
        var pendingLookup = Set(pending)
        for match in newMatches where !pendingLookup.contains(match.id) {
            pendingLookup.insert(match.id)
            pending.append(match.id)
        }
        next.pendingKeys = pending
        return (next, newMatches)
    }

    /// Records a failed scheduled check without losing seen or pending keys.
    public func recordingFailure(_ message: String, now: Date = Date()) -> CargoFollowedListSource {
        var next = self
        next.lastCheckedAt = now
        next.lastError = message
        return next
    }

    /// Marks the given keys as reviewed (confirmed or dismissed), removing them from `pendingKeys`.
    public func markingReviewed(keys: [String]) -> CargoFollowedListSource {
        let reviewed = Set(keys)
        var next = self
        next.pendingKeys.removeAll { reviewed.contains($0) }
        var seenLookup = Set(next.seenTitleKeys)
        for key in keys where !seenLookup.contains(key) {
            seenLookup.insert(key)
            next.seenTitleKeys.append(key)
        }
        if next.seenTitleKeys.count > Self.maxSeenKeys {
            next.seenTitleKeys = Array(next.seenTitleKeys.suffix(Self.maxSeenKeys))
        }
        return next
    }
}

public struct CargoFollowedListFollowRequest: Codable, Equatable, Sendable {
    public let url: String
    public let name: String?
    public let interval: CargoFollowedListInterval?

    public init(url: String, name: String? = nil, interval: CargoFollowedListInterval? = nil) {
        self.url = url
        self.name = name
        self.interval = interval
    }
}

public struct CargoFollowedListUnfollowRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public init(id: UUID) { self.id = id }
}

public struct CargoFollowedListUnfollowResponse: Codable, Equatable, Sendable {
    public let removed: Bool
    public init(removed: Bool) { self.removed = removed }
}

public struct CargoFollowedListPauseRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public let paused: Bool
    public init(id: UUID, paused: Bool) {
        self.id = id
        self.paused = paused
    }
}

public struct CargoFollowedListCheckRequest: Codable, Equatable, Sendable {
    public let id: UUID?
    public let force: Bool
    public init(id: UUID? = nil, force: Bool = false) {
        self.id = id
        self.force = force
    }
}
