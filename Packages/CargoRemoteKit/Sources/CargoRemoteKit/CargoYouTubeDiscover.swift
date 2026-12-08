import Foundation

// YouTube Discover (ADR 0003): our own mix with an API key only.
// Every number of the ADR lives in `CargoYouTubeDiscoverPlan`. The ranker is a pure function:
// the resident feeds it candidates and signals, and the apps only render the rows it returns.

/// The numbers of ADR 0003. One place, so no screen and no job keeps a second copy.
public enum CargoYouTubeDiscoverPlan {
    /// The ID of the For You row. Apple TV Home shows this row.
    public static let forYouRowID = "for-you"
    /// The ID of the Live Now row for on-air streams from extension video sources.
    public static let liveNowRowID = "live-now"
    /// Quota units per day that Discover may spend, out of the 10,000 of the key.
    public static let dailyBudgetUnits = 1_500
    /// The resident refreshes the feeds this often, and when a client asks.
    public static let refreshInterval: TimeInterval = 3 * 60 * 60
    /// A client that asks for a refresh gets the saved mix when the last refresh is newer than this.
    public static let minimumRefreshGap: TimeInterval = 60
    /// `search.list` costs 100 units. A topic seed refreshes at most once a day.
    public static let topicSeedUnits = 100
    public static let topicSeedGap: TimeInterval = 24 * 60 * 60

    /// Channel affinity is the decayed sum of its signals.
    public static let affinityHalfLifeDays = 30.0
    public static let freshnessHalfLifeDays = 7.0
    public static let maxAgeDays = 60.0
    public static let trendingMaxAgeDays = 7.0
    /// A video of this length or less is a Short. Discover drops it.
    public static let shortsMaxSeconds = 60

    /// The shares of For You: known, adjacent, new.
    public static let knownShare = 0.60
    public static let adjacentShare = 0.25
    public static let newShare = 0.15

    public static let forYouCount = 30
    public static let rowCount = 20
    public static let maxPerChannelInFirst20 = 2
    public static let diversityWindow = 20
    public static let maxRunFromSource = 3
    /// One slot in each 10 goes to a random candidate from the new group.
    public static let explorationEvery = 10

    /// Signals older than this no longer move the mix, and the store drops them.
    public static let signalRetentionDays = 180.0

    /// Trending regions besides the resident's own, and the categories (YouTube category IDs; nil is all).
    public static let extraRegions = ["US"]
    public static let trendingCategories: [(id: String?, name: String)] = [
        (nil, "All"), ("10", "Music"), ("1", "Film and Animation"), ("28", "Science and Technology")
    ]
    /// Extra optional YouTube trending categories (Education 27, News and Politics 25) enabled per resident setting.
    public static let optionalTrendingCategories: [(id: String, name: String)] = [
        ("27", "Education"), ("25", "News and Politics")
    ]
    public static func trendingCategories(includingExtraIDs extraIDs: Set<String>) -> [(id: String?, name: String)] {
        trendingCategories + optionalTrendingCategories
            .filter { extraIDs.contains($0.id) }
            .map { (Optional($0.id), $0.name) }
    }
    public static let followedChannelLimit = 40
    public static let watchedChannelLimit = 10
    public static let featuredTopChannels = 3
    public static let featuredChannelLimit = 6
    public static let uploadsPerChannel = 5
}

/// Where a candidate comes from.
public enum CargoDiscoverSource: String, Codable, CaseIterable, Sendable {
    case following, watched, featured, trending, seed, extensionSource

    public enum Group: String, Sendable { case known, adjacent, new }

    /// Following and Watched are known, Featured is adjacent, Trending, Seeds and Extension Sources are new.
    public var group: Group {
        switch self {
        case .following, .watched: .known
        case .featured: .adjacent
        case .trending, .seed, .extensionSource: .new
        }
    }

    /// The source term of the score. A boosted seed doubles it.
    public var weight: Double {
        switch self {
        case .following: 1.0
        case .watched: 0.8
        case .extensionSource: 0.7
        case .featured: 0.6
        case .seed: 0.5
        case .trending: 0.4
        }
    }
}

/// One video that a source offers, with what `videos.list` or an extension video source told about it.
public struct CargoDiscoverCandidate: Codable, Equatable, Identifiable, Sendable {
    public let videoID: String
    public let title: String
    public let channelID: String?
    public let channelTitle: String?
    public let publishedAt: Date
    public let durationSeconds: Int?
    public let viewCount: Int?
    public let thumbnailURL: String?
    /// True for a live or upcoming video. Extension live streams surface in the Live Now row.
    public let isLive: Bool
    public var source: CargoDiscoverSource
    /// A boosted seed doubles its source weight.
    public var boosted: Bool
    /// The channel whose Featured list gave this video. "Because you watched" uses it.
    public var viaChannelID: String?
    /// The seed that gave this video.
    public var seedID: String?
    /// When the resident read the video data. It reuses data younger than a day.
    public let fetchedAt: Date
    /// Present for items from an extension video source. Nil for YouTube items.
    public let extensionID: String?
    public let videoSourceID: String?
    public let videoSourceName: String?
    /// Evergreen items and back-catalog sources bypass the 60-day max age limit.
    public var evergreen: Bool
    public var allowBackCatalog: Bool
    /// Minimum duration floor carried from a seed or video source.
    public var minDurationSeconds: Int?

    public var id: String { trackingID }

    public var isExtensionVideo: Bool { extensionID != nil && videoSourceID != nil }

    /// Unique candidate/exclusion key (`extvideo:...` for extension sources, raw ID for YouTube).
    public var trackingID: String {
        if let extensionID, let videoSourceID {
            return CargoExtensionVideoPlayID.id(extensionID: extensionID, sourceID: videoSourceID, videoID: videoID)
        }
        return videoID
    }

    public init(
        videoID: String, title: String, channelID: String?, channelTitle: String?, publishedAt: Date,
        durationSeconds: Int?, viewCount: Int?, thumbnailURL: String?, isLive: Bool = false,
        source: CargoDiscoverSource, boosted: Bool = false, viaChannelID: String? = nil, seedID: String? = nil,
        fetchedAt: Date = Date(),
        extensionID: String? = nil, videoSourceID: String? = nil, videoSourceName: String? = nil,
        evergreen: Bool = false, allowBackCatalog: Bool = false, minDurationSeconds: Int? = nil
    ) {
        self.videoID = videoID
        self.title = title
        self.channelID = channelID
        self.channelTitle = channelTitle
        self.publishedAt = publishedAt
        self.durationSeconds = durationSeconds
        self.viewCount = viewCount
        self.thumbnailURL = thumbnailURL
        self.isLive = isLive
        self.source = source
        self.boosted = boosted
        self.viaChannelID = viaChannelID
        self.seedID = seedID
        self.fetchedAt = fetchedAt
        self.extensionID = extensionID
        self.videoSourceID = videoSourceID
        self.videoSourceName = videoSourceName
        self.evergreen = evergreen
        self.allowBackCatalog = allowBackCatalog
        self.minDurationSeconds = minDurationSeconds.flatMap { $0 > 0 ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case videoID, title, channelID, channelTitle, publishedAt, durationSeconds, viewCount, thumbnailURL
        case isLive, source, boosted, viaChannelID, seedID, fetchedAt
        case extensionID, videoSourceID, videoSourceName, evergreen, allowBackCatalog, minDurationSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            videoID: try c.decode(String.self, forKey: .videoID),
            title: try c.decode(String.self, forKey: .title),
            channelID: try c.decodeIfPresent(String.self, forKey: .channelID),
            channelTitle: try c.decodeIfPresent(String.self, forKey: .channelTitle),
            publishedAt: try c.decode(Date.self, forKey: .publishedAt),
            durationSeconds: try c.decodeIfPresent(Int.self, forKey: .durationSeconds),
            viewCount: try c.decodeIfPresent(Int.self, forKey: .viewCount),
            thumbnailURL: try c.decodeIfPresent(String.self, forKey: .thumbnailURL),
            isLive: try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false,
            source: try c.decode(CargoDiscoverSource.self, forKey: .source),
            boosted: try c.decodeIfPresent(Bool.self, forKey: .boosted) ?? false,
            viaChannelID: try c.decodeIfPresent(String.self, forKey: .viaChannelID),
            seedID: try c.decodeIfPresent(String.self, forKey: .seedID),
            fetchedAt: try c.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? Date(),
            extensionID: try c.decodeIfPresent(String.self, forKey: .extensionID),
            videoSourceID: try c.decodeIfPresent(String.self, forKey: .videoSourceID),
            videoSourceName: try c.decodeIfPresent(String.self, forKey: .videoSourceName),
            evergreen: try c.decodeIfPresent(Bool.self, forKey: .evergreen) ?? false,
            allowBackCatalog: try c.decodeIfPresent(Bool.self, forKey: .allowBackCatalog) ?? false,
            minDurationSeconds: try c.decodeIfPresent(Int.self, forKey: .minDurationSeconds)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(videoID, forKey: .videoID)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(channelID, forKey: .channelID)
        try c.encodeIfPresent(channelTitle, forKey: .channelTitle)
        try c.encode(publishedAt, forKey: .publishedAt)
        try c.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try c.encodeIfPresent(viewCount, forKey: .viewCount)
        try c.encodeIfPresent(thumbnailURL, forKey: .thumbnailURL)
        try c.encode(isLive, forKey: .isLive)
        try c.encode(source, forKey: .source)
        try c.encode(boosted, forKey: .boosted)
        try c.encodeIfPresent(viaChannelID, forKey: .viaChannelID)
        try c.encodeIfPresent(seedID, forKey: .seedID)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encodeIfPresent(extensionID, forKey: .extensionID)
        try c.encodeIfPresent(videoSourceID, forKey: .videoSourceID)
        try c.encodeIfPresent(videoSourceName, forKey: .videoSourceName)
        if evergreen { try c.encode(true, forKey: .evergreen) }
        if allowBackCatalog { try c.encode(true, forKey: .allowBackCatalog) }
        try c.encodeIfPresent(minDurationSeconds, forKey: .minDurationSeconds)
    }

    /// The video as a search hit, so every screen uses the one result row.
    public var hit: CargoSearchHit {
        if let extensionID, let videoSourceID {
            return CargoSearchHit(
                sourceID: "ext:\(extensionID):\(videoSourceID)",
                title: title,
                artworkURL: thumbnailURL,
                ref: .extensionVideo(extensionID: extensionID, sourceID: videoSourceID, id: videoID),
                channel: channelTitle,
                durationSeconds: durationSeconds,
                publishedAt: Self.isoText(publishedAt),
                isLive: isLive ? true : nil
            )
        }
        return CargoSearchHit(
            sourceID: "youtube", title: title, artworkURL: thumbnailURL, ref: .youtubeVideo(id: videoID),
            channel: channelTitle, durationSeconds: durationSeconds, publishedAt: Self.isoText(publishedAt),
            isLive: isLive ? true : nil
        )
    }

    public static func isoText(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// The key that "at most 2 per channel" uses. A video with no channel counts alone.
    var channelKey: String { channelID ?? "video:\(videoID)" }
}

/// What the person did. The resident stores these per channel and per video. Nothing leaves the resident.
public enum CargoDiscoverSignalKind: String, Codable, CaseIterable, Sendable {
    case finished, getVideo, keepForever, follow, moreLikeThis
    case played30, openedPage
    case stoppedEarly, notInterested, fewerFromChannel, unfollow

    /// Strong positive 1.0, weak positive 0.3, negative -0.5 (Unfollow -1.0). Fewer from This Channel
    /// does not add. It halves the channel, see `CargoDiscoverRanker.channelFactors`.
    public var weight: Double {
        switch self {
        case .finished, .getVideo, .keepForever, .follow, .moreLikeThis: 1.0
        case .played30, .openedPage: 0.3
        case .stoppedEarly, .notInterested: -0.5
        case .unfollow: -1.0
        case .fewerFromChannel: 0
        }
    }
}

public struct CargoDiscoverSignal: Codable, Equatable, Sendable {
    public let kind: CargoDiscoverSignalKind
    public let videoID: String?
    public let channelID: String?
    public let at: Date

    public init(kind: CargoDiscoverSignalKind, videoID: String? = nil, channelID: String? = nil, at: Date) {
        self.kind = kind
        self.videoID = videoID
        self.channelID = channelID
        self.at = at
    }
}

/// The three feedback actions on every item.
public enum CargoYouTubeFeedbackAction: String, Codable, CaseIterable, Sendable {
    case notInterested, fewerFromChannel, moreLikeThis

    /// The signal kind that the action records.
    public var signalKind: CargoDiscoverSignalKind {
        switch self {
        case .notInterested: .notInterested
        case .fewerFromChannel: .fewerFromChannel
        case .moreLikeThis: .moreLikeThis
        }
    }

    /// The SF Symbol of the menu item.
    public var symbolName: String {
        switch self {
        case .notInterested: "eye.slash"
        case .fewerFromChannel: "person.crop.circle.badge.minus"
        case .moreLikeThis: "sparkles"
        }
    }

    /// The menu title. Every screen uses these names.
    public var title: String {
        switch self {
        case .notInterested: "Not Interested"
        case .fewerFromChannel: "Fewer from This Channel"
        case .moreLikeThis: "More Like This"
        }
    }

    /// The word `cargoctl youtube feedback` takes.
    public var cliName: String {
        switch self {
        case .notInterested: "not-interested"
        case .fewerFromChannel: "fewer-channel"
        case .moreLikeThis: "more"
        }
    }

    public init?(cliName: String) {
        guard let match = Self.allCases.first(where: { $0.cliName == cliName.lowercased() }) else { return nil }
        self = match
    }

    /// The action hides the video from the rows at once.
    public var hidesVideo: Bool { self == .notInterested }
}

// MARK: - Budget

/// The quota that Discover spent today. The day runs from midnight Pacific, like the YouTube quota.
public struct CargoYouTubeDiscoverBudget: Codable, Equatable, Sendable {
    public private(set) var day: String
    public private(set) var used: Int
    public let limit: Int

    public init(day: String = "", used: Int = 0, limit: Int = CargoYouTubeDiscoverPlan.dailyBudgetUnits) {
        self.day = day
        self.used = used
        self.limit = limit
    }

    public static func dayKey(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = CargoYouTubeQuota.timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Starts a new day with zero spent when the Pacific day changed.
    public mutating func roll(now: Date) {
        let key = Self.dayKey(for: now)
        if key != day {
            day = key
            used = 0
        }
    }

    public var remaining: Int { max(0, limit - used) }

    public func canSpend(_ units: Int) -> Bool { units <= remaining }

    public mutating func spend(_ units: Int) { used += max(0, units) }
}

// MARK: - Wire

/// One item of a row: the video as a result row, plus the channel for the feedback menu.
public struct CargoYouTubeDiscoverItem: Codable, Equatable, Identifiable, Sendable {
    public let hit: CargoSearchHit
    public let channelID: String?
    /// The source label: `following`, `watched`, `featured`, `trending`, `seed`, or `extensionSource`.
    public let source: String

    public var id: String { hit.id }

    public init(hit: CargoSearchHit, channelID: String?, source: String) {
        self.hit = hit
        self.channelID = channelID
        self.source = source
    }

    public init(_ candidate: CargoDiscoverCandidate) {
        self.init(hit: candidate.hit, channelID: candidate.channelID, source: candidate.source.rawValue)
    }

    public var row: CargoYouTubeResultRow? { CargoYouTubeResultRow(hit: hit) }
    public var videoID: String? {
        switch hit.ref {
        case .youtubeVideo(let id): return id
        case .extensionVideo(_, _, let id): return id
        case .release, .chillEpisode: return nil
        }
    }

    public var playID: String? { row?.playID }
}

public struct CargoYouTubeDiscoverRow: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let items: [CargoYouTubeDiscoverItem]

    public init(id: String, title: String, items: [CargoYouTubeDiscoverItem]) {
        self.id = id
        self.title = title
        self.items = items
    }

    /// The rows of the Discover page, with the hidden videos removed at once.
    public var resultRows: [CargoYouTubeResultRow] { items.compactMap(\.row) }
}

/// The answer of `/v1/youtube/discover`.
public struct CargoYouTubeDiscoverState: Codable, Equatable, Sendable {
    public let rows: [CargoYouTubeDiscoverRow]
    /// When the resident last read the feeds. Nil before the first refresh.
    public let refreshedAt: Date?
    public let unitsUsed: Int
    public let unitsBudget: Int
    /// Set when the mix is not complete: the budget ran out, or the quota did. The text is ready to show.
    public let note: String?

    public init(
        rows: [CargoYouTubeDiscoverRow], refreshedAt: Date? = nil, unitsUsed: Int = 0,
        unitsBudget: Int = CargoYouTubeDiscoverPlan.dailyBudgetUnits, note: String? = nil
    ) {
        self.rows = rows
        self.refreshedAt = refreshedAt
        self.unitsUsed = unitsUsed
        self.unitsBudget = unitsBudget
        self.note = note
    }

    /// The same state without the video that the person hid (by raw videoID or `extvideo:` playID).
    public func hiding(videoID: String) -> CargoYouTubeDiscoverState {
        CargoYouTubeDiscoverState(
            rows: rows.map { row in
                CargoYouTubeDiscoverRow(
                    id: row.id,
                    title: row.title,
                    items: row.items.filter { $0.videoID != videoID && $0.playID != videoID }
                )
            }.filter { !$0.items.isEmpty },
            refreshedAt: refreshedAt, unitsUsed: unitsUsed, unitsBudget: unitsBudget, note: note
        )
    }

    /// The same state without the videos of one channel, for Fewer from This Channel.
    public func hiding(channelID: String) -> CargoYouTubeDiscoverState {
        CargoYouTubeDiscoverState(
            rows: rows.map { row in
                CargoYouTubeDiscoverRow(id: row.id, title: row.title, items: row.items.filter { $0.channelID != channelID })
            }.filter { !$0.items.isEmpty },
            refreshedAt: refreshedAt, unitsUsed: unitsUsed, unitsBudget: unitsBudget, note: note
        )
    }

    public func row(id: String) -> CargoYouTubeDiscoverRow? { rows.first { $0.id == id } }
}

/// The body of `/v1/youtube/discover`. `row` limits the answer to one row. `refresh` asks the resident
/// to rebuild the mix first (pull to refresh).
public struct CargoYouTubeDiscoverRequest: Codable, Equatable, Sendable {
    public let row: String?
    public let refresh: Bool

    public init(row: String? = nil, refresh: Bool = false) {
        self.row = row
        self.refresh = refresh
    }
}

/// The body of `/v1/youtube/feedback`. The resident finds the channel of the video.
public struct CargoYouTubeFeedbackRequest: Codable, Equatable, Sendable {
    public let videoID: String
    public let action: CargoYouTubeFeedbackAction

    public init(videoID: String, action: CargoYouTubeFeedbackAction) {
        self.videoID = videoID
        self.action = action
    }
}

// MARK: - Ranker

/// The mix. A pure function: the same candidates, signals and clock give the same rows.
public enum CargoDiscoverRanker {
    /// A video is in the mix when it meets duration floors, is not live, young enough (or evergreen), and not excluded.
    /// `excluded` holds the videos mz watched, the videos in the Library and the hidden videos.
    public static func isEligible(_ candidate: CargoDiscoverCandidate, now: Date, excluded: Set<String>) -> Bool {
        if excluded.contains(candidate.trackingID) || excluded.contains(candidate.videoID) { return false }
        if candidate.isLive { return false }
        if let seconds = candidate.durationSeconds {
            if seconds <= CargoYouTubeDiscoverPlan.shortsMaxSeconds { return false }
            if let minDuration = candidate.minDurationSeconds, seconds < minDuration { return false }
        }
        if candidate.evergreen || candidate.allowBackCatalog { return true }
        let limit = candidate.source == .trending
            ? CargoYouTubeDiscoverPlan.trendingMaxAgeDays : CargoYouTubeDiscoverPlan.maxAgeDays
        return ageDays(candidate.publishedAt, now: now) <= limit
    }

    /// The videos that Not Interested hid, from the signals.
    public static func hiddenVideoIDs(_ signals: [CargoDiscoverSignal]) -> Set<String> {
        Set(signals.filter { $0.kind == .notInterested }.compactMap(\.videoID))
    }

    /// Channel affinity: the sum of the signal weights, each halved every 30 days.
    public static func affinities(_ signals: [CargoDiscoverSignal], now: Date) -> [String: Double] {
        var result: [String: Double] = [:]
        for signal in signals {
            guard let channel = signal.channelID, signal.kind.weight != 0 else { continue }
            let decay = pow(0.5, max(0, ageDays(signal.at, now: now)) / CargoYouTubeDiscoverPlan.affinityHalfLifeDays)
            result[channel, default: 0] += signal.kind.weight * decay
        }
        return result
    }

    /// Fewer from This Channel cuts the channel weight by half each time.
    public static func channelFactors(_ signals: [CargoDiscoverSignal]) -> [String: Double] {
        var counts: [String: Int] = [:]
        for signal in signals where signal.kind == .fewerFromChannel {
            if let channel = signal.channelID { counts[channel, default: 0] += 1 }
        }
        return counts.mapValues { pow(0.5, Double($0)) }
    }

    /// The score: channel affinity, freshness, source weight and a small popularity term.
    public static func score(
        _ candidate: CargoDiscoverCandidate, affinity: [String: Double], factors: [String: Double], now: Date
    ) -> Double {
        let channelAffinity = candidate.channelID.flatMap { affinity[$0] } ?? 0
        let age = max(0, ageDays(candidate.publishedAt, now: now))
        let freshness = pow(0.5, age / CargoYouTubeDiscoverPlan.freshnessHalfLifeDays)
        let source = candidate.source.weight * (candidate.boosted ? 2 : 1)
        // Views per day on a log scale, capped, so a hit cannot bury everything else.
        let perDay = Double(max(0, candidate.viewCount ?? 0)) / max(age, 1)
        let popularity = min(1, log10(1 + perDay) / 5) * 0.3
        let base = 2 * tanh(channelAffinity) + freshness + source + popularity
        let factor = candidate.channelID.flatMap { factors[$0] } ?? 1
        return base > 0 ? base * factor : base
    }

    /// For You. 60% known, 25% adjacent and 15% new. An unused share flows to the next group.
    /// At most 2 videos per channel in the first 20 and at most 3 in a row from one source.
    /// One slot in each 10 goes to a random candidate from the new group. `random(n)` returns 0..<n.
    public static func forYou(
        candidates: [CargoDiscoverCandidate], signals: [CargoDiscoverSignal], excluded: Set<String>, now: Date,
        count: Int = CargoYouTubeDiscoverPlan.forYouCount, random: (Int) -> Int
    ) -> [CargoDiscoverCandidate] {
        let hidden = hiddenVideoIDs(signals)
        let pool = deduplicated(candidates.filter { isEligible($0, now: now, excluded: excluded.union(hidden)) })
        guard !pool.isEmpty, count > 0 else { return [] }
        let affinity = affinities(signals, now: now)
        let factors = channelFactors(signals)
        let scored = pool.map { (candidate: $0, score: score($0, affinity: affinity, factors: factors, now: now)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.candidate.trackingID < $1.candidate.trackingID }
        func group(_ group: CargoDiscoverSource.Group) -> [CargoDiscoverCandidate] {
            scored.filter { $0.candidate.source.group == group }.map(\.candidate)
        }
        let known = group(.known), adjacent = group(.adjacent), new = group(.new)

        let exploreSlots = count / CargoYouTubeDiscoverPlan.explorationEvery
        let shared = count - exploreSlots
        let knownQuota = Int((Double(shared) * CargoYouTubeDiscoverPlan.knownShare).rounded())
        let adjacentQuota = Int((Double(shared) * CargoYouTubeDiscoverPlan.adjacentShare).rounded())
        let newQuota = shared - knownQuota - adjacentQuota

        // A channel fills at most 2 of the chosen slots, so the order below never has to place more.
        var channelUse: [String: Int] = [:]
        var taken = Set<String>()
        func take(_ list: [CargoDiscoverCandidate], _ limit: Int) -> [CargoDiscoverCandidate] {
            var picked: [CargoDiscoverCandidate] = []
            for candidate in list where picked.count < limit && !taken.contains(candidate.trackingID) {
                guard channelUse[candidate.channelKey, default: 0] < CargoYouTubeDiscoverPlan.maxPerChannelInFirst20 else { continue }
                channelUse[candidate.channelKey, default: 0] += 1
                taken.insert(candidate.trackingID)
                picked.append(candidate)
            }
            return picked
        }
        let pickedKnown = take(known, knownQuota)
        let adjacentRoom = adjacentQuota + (knownQuota - pickedKnown.count)
        let pickedAdjacent = take(adjacent, adjacentRoom)
        let newRoom = newQuota + (adjacentRoom - pickedAdjacent.count)
        let pickedNew = take(new, newRoom)
        var chosen = pickedKnown + pickedAdjacent + pickedNew

        // A share that no group can use goes to the best of what is left, so the list is full.
        if chosen.count < shared {
            chosen += take(scored.map(\.candidate), shared - chosen.count)
        }
        let takenIDs = Set(chosen.map(\.trackingID))
        var explorePool = new.filter { !takenIDs.contains($0.trackingID) }
        let order = Dictionary(uniqueKeysWithValues: scored.enumerated().map { ($0.element.candidate.trackingID, $0.offset) })
        var remaining = chosen.sorted { (order[$0.trackingID] ?? 0) < (order[$1.trackingID] ?? 0) }

        var result: [CargoDiscoverCandidate] = []
        var perChannel: [String: Int] = [:]
        func allowsChannel(_ candidate: CargoDiscoverCandidate, at slot: Int) -> Bool {
            slot >= CargoYouTubeDiscoverPlan.diversityWindow
                || perChannel[candidate.channelKey, default: 0] < CargoYouTubeDiscoverPlan.maxPerChannelInFirst20
        }
        func allowsRun(_ candidate: CargoDiscoverCandidate) -> Bool {
            let run = CargoYouTubeDiscoverPlan.maxRunFromSource
            guard result.count >= run else { return true }
            return !result.suffix(run).allSatisfy { $0.source == candidate.source }
        }
        for slot in 0..<count {
            var next: CargoDiscoverCandidate?
            if (slot + 1) % CargoYouTubeDiscoverPlan.explorationEvery == 0 {
                let open = explorePool.indices.filter { allowsChannel(explorePool[$0], at: slot) }
                if !open.isEmpty {
                    let index = open[min(max(0, random(open.count)), open.count - 1)]
                    next = explorePool.remove(at: index)
                }
            }
            if next == nil {
                // When one source holds most of what is left, it goes first where the run rule allows it.
                // Else the tail would hold only that source and break the run rule.
                let counts = Dictionary(grouping: remaining, by: \.source).mapValues(\.count)
                let dominant = counts.max { $0.value < $1.value }.flatMap { $0.value * 2 > remaining.count ? $0.key : nil }
                let index = remaining.firstIndex { allowsChannel($0, at: slot) && allowsRun($0) && $0.source == dominant }
                    ?? remaining.firstIndex { allowsChannel($0, at: slot) && allowsRun($0) }
                    ?? remaining.firstIndex { allowsChannel($0, at: slot) }
                if let index { next = remaining.remove(at: index) }
            }
            guard let next else { break }
            perChannel[next.channelKey, default: 0] += 1
            result.append(next)
        }
        return result
    }

    /// The rows of the Discover page. A row with no video is left out.
    public static func rows(
        candidates: [CargoDiscoverCandidate], signals: [CargoDiscoverSignal], excluded: Set<String>,
        channelTitles: [String: String], now: Date, random: (Int) -> Int
    ) -> [CargoYouTubeDiscoverRow] {
        let hidden = hiddenVideoIDs(signals)
        let blocked = excluded.union(hidden)
        let eligible = deduplicated(candidates.filter { isEligible($0, now: now, excluded: blocked) })
        let affinity = affinities(signals, now: now)
        let factors = channelFactors(signals)
        func scored(_ list: [CargoDiscoverCandidate]) -> [CargoDiscoverCandidate] {
            list.map { ($0, score($0, affinity: affinity, factors: factors, now: now)) }
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.trackingID < $1.0.trackingID }.map(\.0)
        }
        let limit = CargoYouTubeDiscoverPlan.rowCount
        var rows: [CargoYouTubeDiscoverRow] = []
        func add(_ id: String, _ title: String, _ list: [CargoDiscoverCandidate]) {
            let items = list.prefix(limit).map(CargoYouTubeDiscoverItem.init)
            if !items.isEmpty { rows.append(CargoYouTubeDiscoverRow(id: id, title: title, items: Array(items))) }
        }
        add(CargoYouTubeDiscoverPlan.forYouRowID, "For You", forYou(
            candidates: candidates, signals: signals, excluded: excluded, now: now, random: random
        ))
        let liveNow = deduplicated(candidates.filter {
            $0.isLive && $0.source == .extensionSource && !blocked.contains($0.trackingID) && !blocked.contains($0.videoID)
        }).sorted { $0.title < $1.title }
        add(CargoYouTubeDiscoverPlan.liveNowRowID, "Live Now", liveNow)
        add("following", "New from Following", eligible.filter { $0.source == .following }
            .sorted { $0.publishedAt > $1.publishedAt })
        let top = affinity.filter { $0.value > 0 && (factors[$0.key] ?? 1) >= 0.5 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(2)
        for (channel, _) in top {
            let related = eligible.filter { $0.viaChannelID == channel || ($0.channelID == channel && $0.source != .trending) }
            let name = channelTitles[channel] ?? candidates.first { $0.channelID == channel }?.channelTitle
            if let name { add("because-\(channel)", "Because you watched \(name)", scored(related)) }
        }
        add("trending", "Trending", eligible.filter { $0.source == .trending })
        add("picked", "Picked for You", scored(eligible.filter { $0.source == .seed }))

        var extensionOrder: [(key: String, extID: String, srcID: String, title: String)] = []
        var seenExtensionKeys = Set<String>()
        for candidate in eligible where candidate.source == .extensionSource {
            guard let extID = candidate.extensionID, let srcID = candidate.videoSourceID else { continue }
            let key = "\(extID):\(srcID)"
            if seenExtensionKeys.insert(key).inserted {
                let title = candidate.videoSourceName ?? candidate.channelTitle ?? srcID
                extensionOrder.append((key: key, extID: extID, srcID: srcID, title: title))
            }
        }
        for entry in extensionOrder {
            let items = eligible.filter { $0.extensionID == entry.extID && $0.videoSourceID == entry.srcID }
            add("ext-\(entry.extID)-\(entry.srcID)", entry.title, scored(items))
        }
        return rows
    }

    /// One entry per video. The source with the higher weight wins.
    static func deduplicated(_ list: [CargoDiscoverCandidate]) -> [CargoDiscoverCandidate] {
        var best: [String: CargoDiscoverCandidate] = [:]
        var order: [String] = []
        for candidate in list {
            if let held = best[candidate.trackingID] {
                let heldWeight = held.source.weight * (held.boosted ? 2 : 1)
                let weight = candidate.source.weight * (candidate.boosted ? 2 : 1)
                if weight > heldWeight { best[candidate.trackingID] = candidate }
            } else {
                best[candidate.trackingID] = candidate
                order.append(candidate.trackingID)
            }
        }
        return order.compactMap { best[$0] }
    }

    public static func ageDays(_ date: Date, now: Date) -> Double { now.timeIntervalSince(date) / 86_400 }
}

// MARK: - Signal log

/// The signals and the video-to-channel map that the resident keeps. Plain JSON.
public struct CargoDiscoverSignalLog: Codable, Equatable, Sendable {
    public var signals: [CargoDiscoverSignal]
    public var videoChannels: [String: String]
    public var channelTitles: [String: String]

    public init(
        signals: [CargoDiscoverSignal] = [], videoChannels: [String: String] = [:], channelTitles: [String: String] = [:]
    ) {
        self.signals = signals
        self.videoChannels = videoChannels
        self.channelTitles = channelTitles
    }

    /// Adds a signal. A signal of the same kind for the same video is kept once, except the feedback kinds,
    /// which count each time (Fewer from This Channel halves again).
    @discardableResult
    public mutating func record(_ signal: CargoDiscoverSignal) -> Bool {
        let repeatable: Set<CargoDiscoverSignalKind> = [.fewerFromChannel, .moreLikeThis, .follow, .unfollow]
        if !repeatable.contains(signal.kind), let video = signal.videoID,
           signals.contains(where: { $0.kind == signal.kind && $0.videoID == video }) {
            return false
        }
        signals.append(signal)
        return true
    }

    public mutating func learn(videoID: String, channelID: String?, channelTitle: String?) {
        guard let channelID else { return }
        videoChannels[videoID] = channelID
        if let channelTitle, !channelTitle.isEmpty { channelTitles[channelID] = channelTitle }
    }

    /// Drops old signals and map entries that no signal uses.
    public mutating func prune(now: Date, keep: Set<String> = []) {
        let limit = CargoYouTubeDiscoverPlan.signalRetentionDays
        signals.removeAll { CargoDiscoverRanker.ageDays($0.at, now: now) > limit && $0.kind != .notInterested }
        if videoChannels.count > 2_000 {
            let used = Set(signals.compactMap(\.videoID)).union(keep)
            videoChannels = videoChannels.filter { used.contains($0.key) }
        }
        let channels = Set(videoChannels.values).union(signals.compactMap(\.channelID))
        channelTitles = channelTitles.filter { channels.contains($0.key) }
    }
}

// MARK: - Channel feed (RSS)

/// One entry of a channel feed: `youtube.com/feeds/videos.xml?channel_id=`. It costs no quota.
public struct CargoYouTubeFeedEntry: Equatable, Sendable {
    public let videoID: String
    public let title: String
    public let channelID: String?
    public let channelTitle: String?
    public let publishedAt: Date
    public let thumbnailURL: String?
    public let viewCount: Int?
}

public enum CargoYouTubeFeed {
    public static func url(channelID: String) -> URL? {
        guard CargoYouTubeChannelRef.isValidID(channelID) else { return nil }
        return URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)")
    }

    /// The uploads playlist of a channel: `UC` becomes `UU`. It saves the `channels.list` call.
    public static func uploadsPlaylistID(channelID: String) -> String? {
        CargoYouTubeChannelRef.isValidID(channelID) ? "UU" + channelID.dropFirst(2) : nil
    }

    /// Reads the entries, newest first as the feed lists them. A bad feed gives an empty list.
    public static func parse(_ data: Data) -> [CargoYouTubeFeedEntry] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return delegate.entries }
        return delegate.entries
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var entries: [CargoYouTubeFeedEntry] = []
        private var inEntry = false
        private var text = ""
        private var videoID: String?
        private var title: String?
        private var channelID: String?
        private var channelTitle: String?
        private var published: String?
        private var thumbnail: String?
        private var views: Int?
        private var inAuthor = false
        private let formatter = ISO8601DateFormatter()

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes attributeDict: [String: String]) {
            text = ""
            switch name {
            case "entry":
                inEntry = true
                videoID = nil; title = nil; channelID = nil; channelTitle = nil
                published = nil; thumbnail = nil; views = nil
            case "author": inAuthor = true
            case "media:thumbnail": if inEntry { thumbnail = attributeDict["url"] }
            case "media:statistics": if inEntry { views = attributeDict["views"].flatMap { Int($0) } }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "author" { inAuthor = false }
            guard inEntry else { return }
            switch name {
            case "yt:videoId": videoID = value
            case "yt:channelId": channelID = value
            case "title": if !inAuthor, title == nil { title = value }
            case "name": if inAuthor { channelTitle = value }
            case "published": published = value
            case "entry":
                inEntry = false
                if let videoID, CargoYouTubeLink.isValidID(videoID), let title, let published,
                   let date = formatter.date(from: published) {
                    entries.append(CargoYouTubeFeedEntry(
                        videoID: videoID, title: title, channelID: channelID, channelTitle: channelTitle,
                        publishedAt: date, thumbnailURL: thumbnail, viewCount: views
                    ))
                }
            default: break
            }
        }
    }
}
