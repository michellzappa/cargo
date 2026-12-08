import Foundation

/// A library title for the digest.
public struct CargoDigestTitle: Codable, Equatable, Sendable {
    public let libraryItemID: String
    public let title: String
    public let year: Int?
    /// movie, show or video.
    public let kind: String
    public let addedAt: Date

    public init(libraryItemID: String, title: String, year: Int? = nil, kind: String, addedAt: Date) {
        self.libraryItemID = libraryItemID
        self.title = title
        self.year = year
        self.kind = kind
        self.addedAt = addedAt
    }
}

/// An episode of a followed series that Cargo downloaded.
public struct CargoDigestEpisode: Codable, Equatable, Sendable {
    public let show: String
    public let season: Int
    public let episode: Int
    public let at: Date

    public init(show: String, season: Int, episode: Int, at: Date) {
        self.show = show
        self.season = season
        self.episode = episode
        self.at = at
    }

    public var code: String { CargoEpisodeCode.text(season: season, episode: episode) }
}

/// An episode of a followed series with its TMDB air date (YYYY-MM-DD).
public struct CargoDigestAiring: Codable, Equatable, Sendable {
    public let show: String
    public let season: Int
    public let episode: Int
    public let name: String?
    public let airDate: String

    public init(show: String, season: Int, episode: Int, name: String? = nil, airDate: String) {
        self.show = show
        self.season = season
        self.episode = episode
        self.name = name
        self.airDate = airDate
    }

    public var code: String { CargoEpisodeCode.text(season: season, episode: episode) }
}

/// A Watchlist title that streams on one of mz's services.
public struct CargoDigestServiceTitle: Codable, Equatable, Sendable {
    public let key: String
    public let title: String
    public let year: Int?

    public init(key: String, title: String, year: Int? = nil) {
        self.key = key
        self.title = title
        self.year = year
    }
}

/// What happened in the last days, and what waits: the body of `POST /v1/digest`.
public struct CargoDigest: Codable, Equatable, Sendable {
    public let days: Int
    public let from: Date
    public let to: Date
    /// Library titles added in the window, newest first.
    public let landed: [CargoDigestTitle]
    /// Episodes of followed series that Cargo downloaded in the window, newest first.
    public let newEpisodes: [CargoDigestEpisode]
    /// Followed series whose season started in the window: episode 1 aired.
    public let seasonStarts: [CargoDigestAiring]
    /// Episodes of followed series that air in the next days, soonest first.
    public let comingUp: [CargoDigestAiring]
    /// Watchlist titles that stream on mz's services now. Nil when no service is set or TMDB could not check.
    public let onMyServices: [CargoDigestServiceTitle]?
    public let servicesNote: String?
    /// The newest unwatched titles on the SSD.
    public let waiting: [CargoTonightCandidate]
    /// Every unwatched title on the SSD.
    public let waitingCount: Int
    public let summary: String
}

/// The request body of `POST /v1/digest`.
public struct CargoDigestRequest: Codable, Equatable, Sendable {
    public let days: Int

    public init(days: Int) {
        self.days = days
    }
}

/// The digest rules. Pure: no network, no state.
public enum CargoDigestBuilder {
    public static let defaultDays = 7
    public static let days: ClosedRange<Int> = 1...90
    /// How many waiting titles the digest names.
    public static let waitingLimit = 15

    public static func build(
        days: Int, now: Date, library: [CargoDigestTitle], downloadedEpisodes: [CargoDigestEpisode],
        airings: [CargoDigestAiring], waiting: [CargoTonightCandidate],
        onMyServices: [CargoDigestServiceTitle]?, servicesNote: String? = nil
    ) -> CargoDigest {
        let from = now.addingTimeInterval(-Double(days) * 86_400)
        let until = now.addingTimeInterval(Double(days) * 86_400)
        let fromDay = dayString(from)
        let today = dayString(now)
        let untilDay = dayString(until)

        let landed = library.filter { $0.addedAt >= from && $0.addedAt <= now }.sorted { $0.addedAt > $1.addedAt }
        let episodes = downloadedEpisodes.filter { $0.at >= from && $0.at <= now }.sorted { $0.at > $1.at }

        var seen = Set<String>()
        let unique = airings.filter { airing in
            seen.insert("\(airing.show.lowercased())|\(airing.season)|\(airing.episode)").inserted
        }
        let starts = unique
            .filter { $0.episode == 1 && $0.airDate >= fromDay && $0.airDate <= today }
            .sorted { $0.airDate == $1.airDate ? $0.show < $1.show : $0.airDate > $1.airDate }
        let comingUp = unique
            .filter { $0.airDate > today && $0.airDate <= untilDay }
            .sorted { $0.airDate == $1.airDate ? $0.show < $1.show : $0.airDate < $1.airDate }

        let waitingSorted = waiting.sorted { $0.addedAt > $1.addedAt }
        let services = onMyServices?.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        var parts = [
            count(landed.count, "title", "landed"),
            count(episodes.count, "new episode", nil),
            count(starts.count, "season", "started")
        ]
        if let services { parts.append(count(services.count, "Watchlist title", "on your services")) }
        parts.append(count(waiting.count, "unwatched title", "on the SSD"))
        let summary = "Last \(days) day\(days == 1 ? "" : "s"): " + parts.joined(separator: ", ") + "."

        return CargoDigest(
            days: days, from: from, to: now, landed: landed, newEpisodes: episodes, seasonStarts: starts,
            comingUp: comingUp, onMyServices: services, servicesNote: servicesNote,
            waiting: Array(waitingSorted.prefix(waitingLimit)), waitingCount: waiting.count, summary: summary
        )
    }

    /// The UTC calendar day of a date, as TMDB writes air dates.
    public static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func count(_ value: Int, _ noun: String, _ tail: String?) -> String {
        let text = "\(value) \(noun)\(value == 1 ? "" : "s")"
        return tail.map { "\(text) \($0)" } ?? text
    }
}
