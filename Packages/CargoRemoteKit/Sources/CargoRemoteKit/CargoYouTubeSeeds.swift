import Foundation

// Seeds (ADR 0003, #316): what mz injects into the Discover mix. A topic, a channel or a playlist,
// with a weight and an optional end date. The text rules live here, so Mac, iPhone, Apple TV and
// `cargoctl` agree.

public enum CargoYouTubeSeedKind: String, Codable, CaseIterable, Sendable {
    case topic, channel, playlist
}

public enum CargoYouTubeSeedWeight: String, Codable, CaseIterable, Sendable {
    case normal, boost

    public var title: String { self == .boost ? "Boost" : "Normal" }
}

public struct CargoYouTubeSeed: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: CargoYouTubeSeedKind
    /// The search text of a topic, a channel ID (`UC...`) or a playlist ID.
    public let value: String
    /// The name to show. A topic shows its text. A channel shows its name once the resident has read it.
    public var title: String
    public var weight: CargoYouTubeSeedWeight
    /// The last day the seed counts, in the Pacific day of the quota. Nil means no end.
    public var until: Date?
    /// Optional minimum duration floor in seconds for videos from this seed.
    public var minDurationSeconds: Int?
    /// True to keep items older than the 60-day Discover window.
    public var allowBackCatalog: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(), kind: CargoYouTubeSeedKind, value: String, title: String? = nil,
        weight: CargoYouTubeSeedWeight = .normal, until: Date? = nil,
        minDurationSeconds: Int? = nil, allowBackCatalog: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.value = value
        self.title = title ?? value
        self.weight = weight
        self.until = until
        self.minDurationSeconds = minDurationSeconds.flatMap { $0 > 0 ? $0 : nil }
        self.allowBackCatalog = allowBackCatalog
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, value, title, weight, until, minDurationSeconds, allowBackCatalog, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            kind: try c.decode(CargoYouTubeSeedKind.self, forKey: .kind),
            value: try c.decode(String.self, forKey: .value),
            title: try c.decodeIfPresent(String.self, forKey: .title),
            weight: try c.decodeIfPresent(CargoYouTubeSeedWeight.self, forKey: .weight) ?? .normal,
            until: try c.decodeIfPresent(Date.self, forKey: .until),
            minDurationSeconds: try c.decodeIfPresent(Int.self, forKey: .minDurationSeconds),
            allowBackCatalog: try c.decodeIfPresent(Bool.self, forKey: .allowBackCatalog) ?? false,
            createdAt: try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(value, forKey: .value)
        try c.encode(title, forKey: .title)
        try c.encode(weight, forKey: .weight)
        try c.encodeIfPresent(until, forKey: .until)
        try c.encodeIfPresent(minDurationSeconds, forKey: .minDurationSeconds)
        if allowBackCatalog { try c.encode(true, forKey: .allowBackCatalog) }
        try c.encode(createdAt, forKey: .createdAt)
    }

    public var isBoosted: Bool { weight == .boost }

    /// A seed counts until the end of its last day.
    public func isActive(now: Date) -> Bool {
        guard let until else { return true }
        return now <= CargoYouTubeQuota.nextReset(after: until)
    }

    /// `Topic · Boost · 20+ min · Back catalog · until Dec 31, 2026`
    public var summary: String {
        var parts = [kind.rawValue.prefix(1).uppercased() + kind.rawValue.dropFirst()]
        if isBoosted { parts.append("Boost") }
        if let minDurationSeconds {
            let mins = max(1, minDurationSeconds / 60)
            parts.append("\(mins)+ min")
        }
        if allowBackCatalog { parts.append("Back catalog") }
        if let until, let text = CargoYouTubeText.date(CargoDiscoverCandidate.isoText(until)) { parts.append("until \(text)") }
        return parts.joined(separator: " · ")
    }

    /// The same seed in the list, for the match on add: a second add of the same thing edits it.
    public func matches(kind: CargoYouTubeSeedKind, value: String) -> Bool {
        self.kind == kind && self.value.lowercased() == value.lowercased()
    }
}

/// What the text of a seed means. It makes no network call.
public enum CargoYouTubeSeedText {
    public enum Parsed: Equatable, Sendable {
        case topic(String)
        /// A channel ID, or a `@handle` that the resident turns into an ID.
        case channel(CargoYouTubeChannelRef)
        case playlist(String)
    }

    /// `@handle`, `UC...`, a channel link, a playlist link or a bare playlist ID is not a topic.
    /// Anything else is a topic: a search text.
    public static func parse(_ text: String) -> Parsed? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { return nil }
        if let playlist = playlistID(from: trimmed) { return .playlist(playlist) }
        let looksLikeChannel = trimmed.hasPrefix("@") || CargoYouTubeChannelRef.isValidID(trimmed)
            || trimmed.lowercased().contains("youtube.com/")
        if looksLikeChannel, let ref = CargoYouTubeChannelRef(trimmed) { return .channel(ref) }
        if trimmed.lowercased().hasPrefix("http") { return nil }
        return .topic(trimmed.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    /// The `list` ID of a playlist link, or a bare playlist ID (`PL`, `UU`, `OLAK5uy_`, `FL`, `LL` prefixes).
    public static func playlistID(from text: String) -> String? {
        if let components = URLComponents(string: text.lowercased().hasPrefix("http") ? text : "https://\(text)"),
           let host = components.host?.lowercased(), host.hasSuffix("youtube.com") || host == "youtu.be",
           let list = components.queryItems?.first(where: { $0.name == "list" })?.value, isPlaylistID(list) {
            return list
        }
        return isPlaylistID(text) && !text.contains(" ") ? text : nil
    }

    public static func isPlaylistID(_ text: String) -> Bool {
        guard text.count >= 13, text.count <= 64 else { return false }
        guard ["PL", "UU", "OL", "FL", "RD"].contains(where: { text.hasPrefix($0) }) else { return false }
        return text.utf8.allSatisfy { byte in
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39) || byte == 0x5F || byte == 0x2D
        }
    }

    /// `2026-12-31` in the Pacific day. `cargoctl youtube seed add --until` takes this form.
    public static func isoDay(_ date: Date) -> String { CargoYouTubeDiscoverBudget.dayKey(for: date) }

    /// Reads `2026-12-31` as the middle of that day in Pacific time. Nil for any other text.
    public static func day(from text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, text.count == 10, (1...12).contains(parts[1]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = CargoYouTubeQuota.timeZone
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        components.hour = 12
        guard let date = calendar.date(from: components), calendar.component(.day, from: date) == parts[2] else { return nil }
        return date
    }
}

/// The seeds, with what they cost.
public struct CargoYouTubeSeedList: Codable, Equatable, Sendable {
    public let seeds: [CargoYouTubeSeed]
    /// Quota units per day that the active seeds cost, as `CargoYouTubeSeed.dailyUnits` adds them.
    public let dailyUnits: Int
    public let unitsBudget: Int

    public init(seeds: [CargoYouTubeSeed], now: Date = Date()) {
        self.seeds = seeds
        dailyUnits = Self.dailyUnits(seeds, now: now)
        unitsBudget = CargoYouTubeDiscoverPlan.dailyBudgetUnits
    }

    /// A topic costs 100 units, once a day. A channel or a playlist costs 1 unit at each of the 8 refreshes.
    public static func dailyUnits(_ seeds: [CargoYouTubeSeed], now: Date) -> Int {
        let refreshesPerDay = Int(86_400 / CargoYouTubeDiscoverPlan.refreshInterval)
        return seeds.filter { $0.isActive(now: now) }.reduce(0) { total, seed in
            total + (seed.kind == .topic ? CargoYouTubeDiscoverPlan.topicSeedUnits : refreshesPerDay)
        }
    }

    /// `Seeds cost 300 of 1,500 units a day.`
    public var costLine: String {
        "Seeds cost \(Self.grouped(dailyUnits)) of \(Self.grouped(unitsBudget)) units a day."
    }

    private static func grouped(_ value: Int) -> String {
        value >= 1_000 ? "\(value / 1_000),\(String(format: "%03d", value % 1_000))" : String(value)
    }
}

/// The body of `/v1/youtube/seeds`.
public struct CargoYouTubeSeedRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case list, add, edit, remove }

    public let action: Action
    /// `add`: a topic, a `@handle`, a channel ID or link, or a playlist link or ID.
    public let text: String?
    /// `edit` and `remove`: the seed ID.
    public let id: String?
    public let weight: CargoYouTubeSeedWeight?
    /// `add` and `edit`: the last day, as `2026-12-31`.
    public let until: String?
    /// `edit`: remove the end date.
    public let clearUntil: Bool?
    public let minDurationSeconds: Int?
    public let clearMinDuration: Bool?
    public let allowBackCatalog: Bool?

    public init(
        action: Action, text: String? = nil, id: String? = nil, weight: CargoYouTubeSeedWeight? = nil,
        until: String? = nil, clearUntil: Bool? = nil,
        minDurationSeconds: Int? = nil, clearMinDuration: Bool? = nil, allowBackCatalog: Bool? = nil
    ) {
        self.action = action
        self.text = text
        self.id = id
        self.weight = weight
        self.until = until
        self.clearUntil = clearUntil
        self.minDurationSeconds = minDurationSeconds
        self.clearMinDuration = clearMinDuration
        self.allowBackCatalog = allowBackCatalog
    }
}
