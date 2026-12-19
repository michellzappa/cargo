import Foundation

/// The rules of the automatic episode fetch for a followed series (cargo#407).
///
/// The resident runs the fetch in its background cycle and for Check now. This
/// type holds every decision: which aired episodes Cargo wants, when it looks
/// for a release, which release it sends, and when it stops looking. The
/// resident only reads TMDB and Chill and writes the ledger.
public enum CargoEpisodeFetch {
    /// Cargo looks for a release this long after an episode aired.
    public static let postAirWait: TimeInterval = 6 * 3600
    /// Cargo stops looking this long after an episode aired, and sets `noRelease`.
    public static let giveUpAfter: TimeInterval = 7 * 86_400
    /// The waits after the first, second and third search that found no release.
    /// Every later search waits one day.
    public static let retryWaits: [TimeInterval] = [6 * 3600, 12 * 3600, 24 * 3600]
    /// The wait after the fourth and every later search that found no release.
    public static let dailyRetryWait: TimeInterval = 86_400
    /// The most Chill requests in one fetch.
    public static let chillRequestsPerRun = 30
    /// The least time between two Chill requests.
    public static let chillRequestSpacing: TimeInterval = 1
    /// Cargo reads the TMDB episode list of one series at most this often, except for Check now.
    public static let episodeListInterval: TimeInterval = 6 * 3600
    /// A file below this size is a sample, not an episode.
    public static let minimumEpisodeBytes: Int64 = 50_000_000

    /// One episode from the TMDB season list.
    public struct Episode: Equatable, Hashable, Sendable {
        public let season: Int
        public let episode: Int
        /// The TMDB air date, `yyyy-MM-dd`.
        public let airDate: String?

        public init(season: Int, episode: Int, airDate: String?) {
            self.season = season
            self.episode = episode
            self.airDate = airDate
        }
    }

    // MARK: - Air time

    /// The moment Cargo counts an episode as aired. TMDB gives a day with no
    /// time, so Cargo uses the end of that day in UTC, the same rule as the
    /// schedule. Nil for a missing or bad date.
    public static func airedAt(airDate: String?) -> Date? {
        guard let airDate else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let day = formatter.date(from: airDate) else { return nil }
        return day.addingTimeInterval(86_400)
    }

    /// The first moment Cargo looks for a release of an episode.
    public static func firstSearch(airedAt: Date) -> Date {
        airedAt.addingTimeInterval(postAirWait)
    }

    // MARK: - Wanted episodes

    /// The seasons to read from TMDB for a series. `lastSeason` is the season of
    /// the last aired episode, `nextSeason` the season of the next one when it
    /// has aired since the schedule was read. With `all`, every season from 1.
    /// Otherwise the newest season and the one before it, so an episode that
    /// aired at the end of a season after the follow is not lost.
    public static func seasonsToRead(
        lastSeason: Int?, nextSeason: Int?, backfill: CargoRemoteSubscriptionBackfillPolicy
    ) -> [Int] {
        let newest = [lastSeason, nextSeason].compactMap { $0 }.filter { $0 > 0 }.max()
        guard let newest else { return [] }
        switch backfill {
        case .all:
            return Array(1...newest)
        case .newOnly, .currentSeason:
            return Array(Set([max(1, newest - 1), newest])).sorted()
        }
    }

    /// The aired episodes the series wants, oldest first.
    ///
    /// - `newOnly`: episodes that aired after the follow (`followedAt`).
    /// - `currentSeason`: every episode of the newest aired season, and every episode that aired after the follow.
    /// - `all`: every aired episode.
    ///
    /// Specials (season 0), episodes with no air date and episodes that have
    /// not aired at `now` never count. `isKnown` drops episodes that the ledger,
    /// the Library, a job or a Put.io transfer already has.
    public static func wantedEpisodes(
        _ episodes: [Episode],
        backfill: CargoRemoteSubscriptionBackfillPolicy,
        followedAt: Date,
        now: Date,
        isKnown: (Int, Int) -> Bool
    ) -> [Episode] {
        let aired = episodes.filter { episode in
            guard episode.season > 0, episode.episode > 0, let airedAt = airedAt(airDate: episode.airDate) else {
                return false
            }
            return airedAt <= now
        }
        let newestSeason = aired.map(\.season).max()
        let wanted = aired.filter { episode in
            let afterFollow = (airedAt(airDate: episode.airDate) ?? .distantPast) > followedAt
            switch backfill {
            case .all: return true
            case .newOnly: return afterFollow
            case .currentSeason: return afterFollow || episode.season == newestSeason
            }
        }
        var seen = Set<Episode>()
        return wanted
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
            .filter { seen.insert(Episode(season: $0.season, episode: $0.episode, airDate: nil)).inserted }
            .filter { !isKnown($0.season, $0.episode) }
    }

    /// The aired episodes of one season that Cargo does not know, oldest first.
    /// Get season uses it. The backfill policy and the follow date do not
    /// apply: the user asked for this season. The same air rules as
    /// `wantedEpisodes` hold: no specials, no missing air date, nothing that has
    /// not aired at `now`.
    public static func missingEpisodes(
        ofSeason season: Int,
        in episodes: [Episode],
        now: Date,
        isKnown: (Int, Int) -> Bool
    ) -> [Episode] {
        guard season > 0 else { return [] }
        var seen = Set<Int>()
        return episodes
            .filter { episode in
                guard episode.season == season, episode.episode > 0, let airedAt = airedAt(airDate: episode.airDate) else {
                    return false
                }
                return airedAt <= now
            }
            .sorted { $0.episode < $1.episode }
            .filter { seen.insert($0.episode).inserted }
            .filter { !isKnown($0.season, $0.episode) }
    }

    // MARK: - Retries

    /// True when a wanted episode is due for a search at `now`.
    public static func isDue(nextAttemptAt: Date?, airedAt: Date?, now: Date) -> Bool {
        if let nextAttemptAt { return nextAttemptAt <= now }
        guard let airedAt else { return true }
        return firstSearch(airedAt: airedAt) <= now
    }

    /// The wait after a search that found no release. `attempts` counts the
    /// searches so far, this one included: 6 h after the first, 12 h after the
    /// second, 24 h after the third, then one day.
    public static func retryWait(attempts: Int) -> TimeInterval {
        let index = max(attempts, 1) - 1
        return index < retryWaits.count ? retryWaits[index] : dailyRetryWait
    }

    /// True when Cargo stops looking for an episode: 7 days after it aired.
    /// An episode with no known air time never gives up on this rule.
    public static func shouldGiveUp(airedAt: Date?, now: Date) -> Bool {
        guard let airedAt else { return false }
        return now.timeIntervalSince(airedAt) >= giveUpAfter
    }

    // MARK: - Release choice

    /// The season and episodes a release name holds: `S02E05`, `S02E05E06`,
    /// `S02E05-E06`, `2x05`. Nil when the name has no episode number, such as
    /// a season pack (`S02`, `Season 2`, `Complete`).
    public static func episodes(inName name: String) -> (season: Int, first: Int, last: Int)? {
        let patterns = [
            #"(?i)(?<![a-z0-9])s(\d{1,2})[ ._-]?e(\d{1,3})(?:[ ._-]?-?[ ._-]?e?(\d{1,3}))?(?![0-9])"#,
            #"(?i)(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![0-9p])"#
        ]
        let range = NSRange(name.startIndex..., in: name)
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: name, range: range) else { continue }
            func number(_ index: Int) -> Int? {
                guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: name) else { return nil }
                return Int(name[range])
            }
            guard let season = number(1), let first = number(2) else { continue }
            let last = number(3).flatMap { $0 > first && $0 - first < 10 ? $0 : nil } ?? first
            return (season, first, last)
        }
        return nil
    }

    /// True when the release holds this one episode: not a season pack, not a
    /// complete series, not another episode. A double episode that holds it counts.
    public static func isSingleEpisode(_ result: CargoRemoteSearchResult, season: Int, episode: Int) -> Bool {
        if let info = result.releaseInfo, info.season != nil || info.episode != nil {
            guard !info.complete, info.season == season, let first = info.episode else { return false }
            let last = info.episodeEnd.map { max($0, first) } ?? first
            return (first...last).contains(episode)
        }
        guard let parsed = episodes(inName: result.title) else { return false }
        return parsed.season == season && (parsed.first...parsed.last).contains(episode)
    }

    /// The release to send for one episode, or nil when no release fits.
    ///
    /// 1. Keep releases of this one episode (`isSingleEpisode`), with seeders,
    ///    above the sample size, under the profile's size cap (0 means no cap),
    ///    and with no other title's IMDb ID.
    /// 2. Prefer the profile's resolution, then its codec. When no release has
    ///    the resolution, any resolution counts.
    /// 3. Of the `topSeedersPoolSize` releases with the most seeders, take the smallest.
    public static func pick(
        _ results: [CargoRemoteSearchResult],
        season: Int,
        episode: Int,
        imdbID: String?,
        profile: CargoRemoteQualityProfile,
        hardwareProfile: CargoHardwareQualityProfile? = nil
    ) -> CargoRemoteSearchResult? {
        let wantedIMDb = imdbID?.lowercased()
        var candidates = results.filter { result in
            guard isSingleEpisode(result, season: season, episode: episode), result.seeders > 0,
                  !result.link.isEmpty, result.size == 0 || result.size >= minimumEpisodeBytes else { return false }
            if profile.maxSizeBytes > 0, result.size > profile.maxSizeBytes { return false }
            if let wantedIMDb, !wantedIMDb.isEmpty, let other = result.imdbID?.lowercased(), !other.isEmpty, other != wantedIMDb {
                return false
            }
            if let hardwareProfile {
                let signal = CargoReleaseQualitySignal.parse(title: result.title, sizeBytes: result.size)
                guard CargoQualityScorer.isAllowed(signal, profile: hardwareProfile) else { return false }
            }
            return true
        }
        let resolution = profile.preferredResolution.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !resolution.isEmpty {
            let matching = candidates.filter { has(resolution, in: $0) }
            if !matching.isEmpty { candidates = matching }
        }
        if let codec = profile.preferredCodec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !codec.isEmpty {
            let matching = candidates.filter { has(codec, in: $0) }
            if !matching.isEmpty { candidates = matching }
        }
        let pool = candidates.enumerated()
            .sorted { $0.element.seeders != $1.element.seeders ? $0.element.seeders > $1.element.seeders : $0.offset < $1.offset }
            .prefix(max(profile.topSeedersPoolSize, 1))
            .map(\.element)
        if let hardwareProfile {
            return pool.enumerated().max { left, right in
                let ls = CargoQualityScorer.score(
                    CargoReleaseQualitySignal.parse(title: left.element.title, sizeBytes: left.element.size),
                    profile: hardwareProfile
                )
                let rs = CargoQualityScorer.score(
                    CargoReleaseQualitySignal.parse(title: right.element.title, sizeBytes: right.element.size),
                    profile: hardwareProfile
                )
                if ls != rs { return ls < rs }
                return left.element.size != right.element.size ? left.element.size > right.element.size : left.offset > right.offset
            }?.element
        }
        return pool.enumerated().min { left, right in
            left.element.size != right.element.size ? left.element.size < right.element.size : left.offset < right.offset
        }?.element
    }

    private static func has(_ trait: String, in result: CargoRemoteSearchResult) -> Bool {
        let fields = [result.releaseInfo?.resolution, result.releaseInfo?.codec, result.title]
        let text = fields.compactMap { $0?.lowercased() }.joined(separator: " ")
        if text.contains(trait) { return true }
        // x265 and HEVC, x264 and AVC name the same codec.
        let twins: [String: [String]] = [
            "x265": ["hevc", "h265", "h.265"], "hevc": ["x265", "h265", "h.265"],
            "x264": ["avc", "h264", "h.264"], "avc": ["x264", "h264", "h.264"]
        ]
        return twins[trait]?.contains { text.contains($0) } ?? false
    }
}
