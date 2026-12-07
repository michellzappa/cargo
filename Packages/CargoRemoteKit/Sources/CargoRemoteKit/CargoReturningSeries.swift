import Foundation

/// The rules for series that come back (#408). Pure: no network, no state. The resident feeds it the TMDB
/// facts it already holds in the metadata cache.
///
/// Two surfaces use it: the Returning from your library list in Discover, and the new-season notice for
/// followed series.
public enum CargoReturningSeries {
    /// TMDB's `status` for a series that is still making episodes.
    public static let returningStatus = "Returning Series"

    /// What TMDB says about one series, as far as a new season goes.
    public struct Facts: Equatable, Sendable {
        /// TMDB `status`, such as "Returning Series" or "Ended".
        public let showStatus: String?
        /// Season number to episode count, from TMDB.
        public let episodeCounts: [Int: Int]
        /// The season of TMDB `next_episode_to_air`.
        public let nextEpisodeSeason: Int?
        /// The season of TMDB `last_episode_to_air`.
        public let lastEpisodeSeason: Int?

        public init(
            showStatus: String?, episodeCounts: [Int: Int] = [:], nextEpisodeSeason: Int? = nil,
            lastEpisodeSeason: Int? = nil
        ) {
            self.showStatus = showStatus
            self.episodeCounts = episodeCounts
            self.nextEpisodeSeason = nextEpisodeSeason
            self.lastEpisodeSeason = lastEpisodeSeason
        }

        /// True when TMDB lists the series as returning.
        public var isReturning: Bool {
            showStatus?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(CargoReturningSeries.returningStatus)
                == .orderedSame
        }
    }

    /// The newest season TMDB knows: the larger of the next and last episode seasons and the highest season with
    /// episodes. Specials (season 0) never count. Nil when TMDB lists no regular season.
    public static func newestSeason(_ facts: Facts) -> Int? {
        let listed = facts.episodeCounts.filter { $0.value > 0 }.keys
        return (listed.map { $0 } + [facts.nextEpisodeSeason, facts.lastEpisodeSeason].compactMap { $0 })
            .filter { $0 > 0 }
            .max()
    }

    /// The season to offer for a series in the Library, or nil when the Library is up to date. A series
    /// qualifies when TMDB lists it as returning and its newest season is newer than the newest season with an
    /// episode in the Library. A series with no episode in the Library never qualifies.
    public static func newSeasonBeyondLibrary(_ facts: Facts, librarySeasons: some Collection<Int>) -> Int? {
        guard facts.isReturning, let held = librarySeasons.filter({ $0 > 0 }).max(),
              let newest = newestSeason(facts), newest > held else { return nil }
        return newest
    }
}

/// The new-season notice for followed series (#408). Pure: the resident keeps the `seen` map in its state.
public enum CargoSeasonNotice {
    /// A followed series with the newest season TMDB knows.
    public struct Followed: Equatable, Sendable {
        public let tmdbID: Int
        public let title: String
        public let newestSeason: Int?

        public init(tmdbID: Int, title: String, newestSeason: Int?) {
            self.tmdbID = tmdbID
            self.title = title
            self.newestSeason = newestSeason
        }
    }

    /// A followed series that has a new season to tell about.
    public struct Due: Equatable, Sendable {
        public let tmdbID: Int
        public let title: String
        public let season: Int
    }

    public struct Outcome: Equatable, Sendable {
        public let due: [Due]
        /// The map to store: TMDB ID (as text) to the newest season Cargo has seen.
        public let seen: [String: Int]
    }

    /// Compares each followed series with the newest season Cargo saw before.
    ///
    /// - A series Cargo sees for the first time gets no notice. Its season is the baseline, so following an old
    ///   series never announces its old seasons.
    /// - A newer season gets one notice, then it is the new baseline.
    /// - A series that is no longer followed leaves the map, so following it again starts from a new baseline.
    /// - A series with no known season keeps what the map holds.
    public static func evaluate(followed: [Followed], seen: [String: Int]) -> Outcome {
        var next: [String: Int] = [:]
        var due: [Due] = []
        for series in followed {
            let key = String(series.tmdbID)
            let previous = seen[key]
            guard let newest = series.newestSeason else {
                if let previous { next[key] = previous }
                continue
            }
            if let previous, newest > previous {
                due.append(Due(tmdbID: series.tmdbID, title: series.title, season: newest))
            }
            next[key] = max(previous ?? newest, newest)
        }
        due.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return Outcome(due: due, seen: next)
    }

    /// The title and body of one notice for the due series. Nil when nothing is due.
    public static func notice(for due: [Due]) -> (title: String, body: String)? {
        guard let first = due.first else { return nil }
        if due.count == 1 {
            return ("New season", "\(first.title) has season \(first.season). Cargo gets each episode after it airs.")
        }
        let names = due.map { "\($0.title) season \($0.season)" }.joined(separator: ", ")
        return ("\(due.count) followed series have a new season", names + ".")
    }
}
