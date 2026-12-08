import Foundation

/// The digital release of one Watchlist movie, as the resident last read it from TMDB. It lives in the resident's
/// state, keyed by the typed TMDB key (`tmdb:movie:603`).
public struct CargoMovieRelease: Codable, Equatable, Sendable {
    public var title: String
    public var year: Int?
    public var tmdbID: Int
    /// The digital release day, YYYY-MM-DD. Nil when TMDB lists no digital release.
    public var digitalDay: String?
    public var checkedAt: Date
    /// When Cargo posted the release-day notice. A movie gets one notice.
    public var noticedAt: Date?

    public init(title: String, year: Int? = nil, tmdbID: Int, digitalDay: String?, checkedAt: Date, noticedAt: Date? = nil) {
        self.title = title
        self.year = year
        self.tmdbID = tmdbID
        self.digitalDay = digitalDay
        self.checkedAt = checkedAt
        self.noticedAt = noticedAt
    }

    public var key: String { "tmdb:movie:\(tmdbID)" }
    public var displayTitle: String { year.map { "\(title) (\($0))" } ?? title }
}

/// TMDB `movie/{id}/release_dates`.
public struct CargoTMDBReleaseDates: Decodable, Sendable {
    public struct Country: Decodable, Sendable {
        public let region: String
        public let dates: [Entry]

        private enum CodingKeys: String, CodingKey {
            case region = "iso_3166_1"
            case dates = "release_dates"
        }
    }

    public struct Entry: Decodable, Sendable {
        /// 1 premiere, 2 limited theatrical, 3 theatrical, 4 digital, 5 physical, 6 TV.
        public let type: Int
        public let releaseDate: String

        private enum CodingKeys: String, CodingKey {
            case type
            case releaseDate = "release_date"
        }
    }

    public let results: [Country]

    /// TMDB's release type for a digital release (rent or buy).
    public static let digitalType = 4

    /// The digital release day: the region's own, else the US one, else the earliest of any region.
    public func digitalReleaseDay(region: String) -> String? {
        func days(_ country: Country) -> [String] {
            country.dates.filter { $0.type == Self.digitalType }
                .compactMap { CargoCalendarFeed.day(fromTimestamp: $0.releaseDate) }
                .sorted()
        }
        if let own = results.first(where: { $0.region == region }).flatMap({ days($0).first }) { return own }
        if let us = results.first(where: { $0.region == "US" }).flatMap({ days($0).first }) { return us }
        return results.flatMap { days($0) }.min()
    }
}

/// The release-day notice for Watchlist movies. Pure: no network, no state.
public enum CargoMovieReleaseNotice {
    /// A movie whose day passed while the Mac was off still gets its notice this many days later.
    public static let graceDays = 3

    /// The releases that get a notice now: the digital day is between `earliest` and `today` (YYYY-MM-DD), and no
    /// notice went out yet. Sorted by title.
    public static func due(_ releases: [CargoMovieRelease], today: String, earliest: String) -> [CargoMovieRelease] {
        releases.filter { release in
            guard release.noticedAt == nil, let day = release.digitalDay else { return false }
            return day >= earliest && day <= today
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The title and body of one notice for the due releases. Nil when nothing is due.
    public static func notice(for releases: [CargoMovieRelease]) -> (title: String, body: String)? {
        guard let first = releases.first else { return nil }
        if releases.count == 1 {
            return ("Out to rent or buy", "\(first.displayTitle) from your Watchlist is out digitally.")
        }
        let names = releases.map(\.displayTitle).joined(separator: ", ")
        return ("\(releases.count) Watchlist movies are out", "Out digitally: \(names).")
    }
}

/// One all-day event of the calendar feed.
public struct CargoCalendarEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case episode, digitalRelease }

    /// Stable across feeds, so Apple Calendar updates an event in place.
    public let uid: String
    public let kind: Kind
    /// YYYY-MM-DD.
    public let day: String
    public let summary: String
    public let detail: String?
    public let url: String?

    public init(uid: String, kind: Kind, day: String, summary: String, detail: String? = nil, url: String? = nil) {
        self.uid = uid
        self.kind = kind
        self.day = day
        self.summary = summary
        self.detail = detail
        self.url = url
    }
}

/// The iCalendar feed (RFC 5545) of episodes of followed series and digital releases of Watchlist movies.
/// Pure: no network, no state. The resident serves it at `GET /v1/calendar.ics?token=<feed token>`.
public enum CargoCalendarFeed {
    public static let path = "/v1/calendar.ics"
    public static let name = "Cargo"
    private static let uidDomain = "cargo.app"
    /// The longest line in octets, without the line break (RFC 5545 section 3.1).
    static let lineLimit = 75

    public static func episode(
        showTMDBID: Int, show: String, season: Int, episode: Int, name: String?, airDate: String
    ) -> CargoCalendarEvent? {
        guard isValidDay(airDate) else { return nil }
        let code = CargoEpisodeCode.text(season: season, episode: episode)
        // The UID keeps the old S02E03 key, so a calendar that holds the event does not add it twice.
        let key = String(format: "s%02de%02d", season, episode)
        let episodeName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = ["\(show) \(code)", episodeName?.isEmpty == false ? episodeName : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
        return CargoCalendarEvent(
            uid: "episode-\(showTMDBID)-\(key)@\(uidDomain)", kind: .episode, day: airDate,
            summary: summary, detail: "A new episode of \(show). You follow the series in Cargo.",
            url: "https://www.themoviedb.org/tv/\(showTMDBID)/season/\(season)/episode/\(episode)"
        )
    }

    public static func digitalRelease(_ release: CargoMovieRelease) -> CargoCalendarEvent? {
        guard let day = release.digitalDay, isValidDay(day) else { return nil }
        return CargoCalendarEvent(
            uid: "movie-digital-\(release.tmdbID)@\(uidDomain)", kind: .digitalRelease, day: day,
            summary: "\(release.displayTitle) · digital release",
            detail: "A movie on your Watchlist is out to rent or buy.",
            url: "https://www.themoviedb.org/movie/\(release.tmdbID)"
        )
    }

    /// The whole feed. Events with the same UID appear once. Lines end in CRLF and fold at 75 octets.
    public static func render(_ events: [CargoCalendarEvent], stamp: Date) -> String {
        var seen = Set<String>()
        let unique = events
            .filter { isValidDay($0.day) && seen.insert($0.uid).inserted }
            .sorted { $0.day == $1.day ? $0.uid < $1.uid : $0.day < $1.day }
        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Cargo//Calendar Feed//EN",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
            "X-WR-CALNAME:\(escape(name))",
            "X-WR-CALDESC:\(escape("Episodes of followed series and digital releases of Watchlist movies"))",
            "REFRESH-INTERVAL;VALUE=DURATION:PT6H",
            "X-PUBLISHED-TTL:PT6H"
        ]
        let dtstamp = timestamp(stamp)
        for event in unique {
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(event.uid)")
            lines.append("DTSTAMP:\(dtstamp)")
            lines.append("DTSTART;VALUE=DATE:\(compact(event.day))")
            lines.append("DTEND;VALUE=DATE:\(compact(nextDay(event.day)))")
            lines.append("SUMMARY:\(escape(event.summary))")
            if let detail = event.detail { lines.append("DESCRIPTION:\(escape(detail))") }
            if let url = event.url { lines.append("URL:\(url)") }
            lines.append("TRANSP:TRANSPARENT")
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        return lines.flatMap { fold($0) }.joined(separator: "\r\n") + "\r\n"
    }

    /// TEXT escaping (RFC 5545 section 3.3.11).
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Splits a content line into lines of at most 75 octets. Each continuation line starts with one space.
    /// A UTF-8 character never splits.
    static func fold(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var octets = 0
        for character in line {
            let size = String(character).utf8.count
            if octets + size > lineLimit {
                result.append(current)
                current = " "
                octets = 1
            }
            current.append(character)
            octets += size
        }
        result.append(current)
        return result
    }

    /// The YYYY-MM-DD day of a TMDB timestamp such as `2024-04-16T00:00:00.000Z`.
    public static func day(fromTimestamp value: String) -> String? {
        let day = String(value.prefix(10))
        return isValidDay(day) ? day : nil
    }

    public static func isValidDay(_ value: String) -> Bool {
        value.count == 10 && dayFormatter(TimeZone(secondsFromGMT: 0)!).date(from: value) != nil
    }

    /// The calendar day of a date in a time zone, YYYY-MM-DD.
    public static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        dayFormatter(timeZone).string(from: date)
    }

    private static func dayFormatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func nextDay(_ day: String) -> String {
        let utc = TimeZone(secondsFromGMT: 0)!
        guard let date = dayFormatter(utc).date(from: day) else { return day }
        return dayString(date.addingTimeInterval(86_400), timeZone: utc)
    }

    private static func compact(_ day: String) -> String {
        day.replacingOccurrences(of: "-", with: "")
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}
