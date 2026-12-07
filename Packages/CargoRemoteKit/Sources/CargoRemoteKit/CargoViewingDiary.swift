import Foundation

// The viewing diary, the year in review and the export (#106). All three read
// `CargoPersonalCatalog.viewingHistory`. The diary has no store of its own: the
// only new data is the one-line note per title (`CargoPersonalCatalog.viewingNotes`).

/// One watch in the diary.
public struct CargoDiaryEntry: Codable, Equatable, Sendable {
    /// The viewing event ID. `cargoctl watched date` and `watched remove` take it.
    public let id: UUID
    public let title: String
    public let year: Int?
    /// movie or tv.
    public let mediaType: String
    public let key: String?
    public let imdbID: String?
    public let tmdbID: Int?
    public let season: Int?
    public let episode: Int?
    public let episodeName: String?
    public let watchedAt: Date
    /// playback or manual.
    public let source: String
    /// True when the same title (and episode) has an earlier watch in the whole history.
    public let rewatch: Bool
    /// The person's one-line note on the title.
    public let note: String?

    public init(
        id: UUID, title: String, year: Int? = nil, mediaType: String, key: String? = nil, imdbID: String? = nil,
        tmdbID: Int? = nil, season: Int? = nil, episode: Int? = nil, episodeName: String? = nil, watchedAt: Date,
        source: String, rewatch: Bool, note: String? = nil
    ) {
        self.id = id
        self.title = title
        self.year = year
        self.mediaType = mediaType
        self.key = key
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.season = season
        self.episode = episode
        self.episodeName = episodeName
        self.watchedAt = watchedAt
        self.source = source
        self.rewatch = rewatch
        self.note = note
    }
}

/// The body of `POST /v1/diary`.
public struct CargoDiaryRequest: Codable, Equatable, Sendable {
    /// Only watches in this calendar year. Without it, the whole history.
    public let year: Int?
    public let limit: Int?

    public init(year: Int? = nil, limit: Int? = nil) {
        self.year = year
        self.limit = limit
    }
}

/// The reply of `POST /v1/diary`: watches newest first.
public struct CargoDiary: Codable, Equatable, Sendable {
    public let year: Int?
    /// Watches that match the year, before the limit.
    public let total: Int
    public let entries: [CargoDiaryEntry]

    public init(year: Int?, total: Int, entries: [CargoDiaryEntry]) {
        self.year = year
        self.total = total
        self.entries = entries
    }
}

/// What the resident knows about the title of one watch. A title that left the SSD has no facts.
public struct CargoDiaryFacts: Equatable, Sendable {
    public let runtimeMinutes: Int?
    public let genreIDs: [Int]?

    public init(runtimeMinutes: Int? = nil, genreIDs: [Int]? = nil) {
        self.runtimeMinutes = runtimeMinutes
        self.genreIDs = genreIDs
    }
}

public struct CargoYearInReviewRequest: Codable, Equatable, Sendable {
    public let year: Int

    public init(year: Int) {
        self.year = year
    }
}

public struct CargoReviewMonth: Codable, Equatable, Sendable {
    /// 1 to 12.
    public let month: Int
    public let watches: Int

    public init(month: Int, watches: Int) {
        self.month = month
        self.watches = watches
    }
}

public struct CargoReviewTitle: Codable, Equatable, Sendable {
    public let title: String
    public let year: Int?
    /// Watches of the title. An episode counts for its series.
    public let watches: Int

    public init(title: String, year: Int? = nil, watches: Int) {
        self.title = title
        self.year = year
        self.watches = watches
    }
}

/// Documentary against other watches. Only watches whose genres Cargo knows count.
public struct CargoDocumentarySplit: Codable, Equatable, Sendable {
    public let documentary: Int
    public let other: Int
    /// Watches with no genre data: the title left the SSD or has no TMDB match.
    public let unknown: Int

    public init(documentary: Int, other: Int, unknown: Int) {
        self.documentary = documentary
        self.other = other
        self.unknown = unknown
    }
}

/// A stat that the data cannot support, with the reason.
public struct CargoReviewGap: Codable, Equatable, Sendable {
    public let stat: String
    public let reason: String

    public init(stat: String, reason: String) {
        self.stat = stat
        self.reason = reason
    }
}

/// The reply of `POST /v1/diary/year`.
public struct CargoYearInReview: Codable, Equatable, Sendable {
    public let year: Int
    public let watches: Int
    /// Distinct movies and series. A series counts once however many episodes were watched.
    public let titles: Int
    public let rewatches: Int
    /// Watches of a whole title.
    public let movies: Int
    /// Watches of one episode.
    public let episodes: Int
    /// Hours of the watches whose runtime Cargo knows, one decimal. Nil when no runtime is known.
    public let hoursWatched: Double?
    public let watchesWithRuntime: Int
    public let watchesWithoutRuntime: Int
    public let byMonth: [CargoReviewMonth]
    public let topTitles: [CargoReviewTitle]
    /// Nil when no genre is known.
    public let documentaryVsOther: CargoDocumentarySplit?
    /// Stats the data cannot support.
    public let unsupported: [CargoReviewGap]
    public let summary: String

    public init(
        year: Int, watches: Int, titles: Int, rewatches: Int, movies: Int, episodes: Int, hoursWatched: Double?,
        watchesWithRuntime: Int, watchesWithoutRuntime: Int, byMonth: [CargoReviewMonth], topTitles: [CargoReviewTitle],
        documentaryVsOther: CargoDocumentarySplit?, unsupported: [CargoReviewGap], summary: String
    ) {
        self.year = year
        self.watches = watches
        self.titles = titles
        self.rewatches = rewatches
        self.movies = movies
        self.episodes = episodes
        self.hoursWatched = hoursWatched
        self.watchesWithRuntime = watchesWithRuntime
        self.watchesWithoutRuntime = watchesWithoutRuntime
        self.byMonth = byMonth
        self.topTitles = topTitles
        self.documentaryVsOther = documentaryVsOther
        self.unsupported = unsupported
        self.summary = summary
    }
}

public enum CargoDiaryExportFormat: String, Codable, CaseIterable, Sendable {
    case json
    case letterboxd
}

/// The body of `POST /v1/diary/export`.
public struct CargoDiaryExportRequest: Codable, Equatable, Sendable {
    public let format: CargoDiaryExportFormat
    public let year: Int?

    public init(format: CargoDiaryExportFormat, year: Int? = nil) {
        self.format = format
        self.year = year
    }
}

/// The reply of `POST /v1/diary/export`. `content` is the whole file.
public struct CargoDiaryExport: Codable, Equatable, Sendable {
    public let format: CargoDiaryExportFormat
    public let filename: String
    /// Rows in the file.
    public let count: Int
    /// Watches left out. Letterboxd takes movies only: episodes and downloaded videos stay out.
    public let skipped: Int
    public let content: String

    public init(format: CargoDiaryExportFormat, filename: String, count: Int, skipped: Int, content: String) {
        self.format = format
        self.filename = filename
        self.count = count
        self.skipped = skipped
        self.content = content
    }
}

/// The diary rules. Pure: no network, no state.
public enum CargoViewingDiary {
    public static let maxNoteLength = 280
    public static let limits: ClosedRange<Int> = 1...5000
    public static let years: ClosedRange<Int> = 1900...3000
    public static let topTitleLimit = 5

    /// One line, trimmed, at most `maxNoteLength` characters. Nil for empty text.
    public static func normalizedNote(_ note: String?) -> String? {
        guard let note else { return nil }
        let line = note.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return String(line.prefix(maxNoteLength))
    }

    /// Every watch, oldest first, with the rewatch flag from the whole history.
    private static func chronological(_ catalog: CargoPersonalCatalog) -> [(event: CargoViewingEvent, group: Int, rewatch: Bool)] {
        var groups: [String: Int] = [:]
        var seen = Set<String>()
        var next = 0
        return catalog.viewingHistory
            .sorted { $0.watchedAt == $1.watchedAt ? $0.id.uuidString < $1.id.uuidString : $0.watchedAt < $1.watchedAt }
            .map { event in
                let keys = event.title.keys.isEmpty ? ["title:\(event.title.title)"] : event.title.keys
                let group = keys.compactMap { groups[$0] }.first ?? { next += 1; return next }()
                for key in keys { groups[key] = group }
                let episode = event.episode.map { "S\($0.season)E\($0.episode)" } ?? ""
                let rewatch = !seen.insert("\(group)|\(episode)").inserted
                return (event, group, rewatch)
            }
    }

    public static func year(of date: Date, calendar: Calendar) -> Int { calendar.component(.year, from: date) }

    /// The diary, newest first. `year` keeps one calendar year. The rewatch flag always looks at the whole history.
    public static func entries(
        _ catalog: CargoPersonalCatalog, year: Int? = nil, calendar: Calendar = .current
    ) -> [CargoDiaryEntry] {
        chronological(catalog)
            .filter { row in year.map { Self.year(of: row.event.watchedAt, calendar: calendar) == $0 } ?? true }
            .map { row in
                let event = row.event
                return CargoDiaryEntry(
                    id: event.id, title: event.title.title, year: event.title.year, mediaType: event.title.mediaType.rawValue,
                    key: event.title.key, imdbID: event.title.imdbID, tmdbID: event.title.tmdbID,
                    season: event.episode?.season, episode: event.episode?.episode, episodeName: event.episode?.name,
                    watchedAt: event.watchedAt, source: event.source.rawValue, rewatch: row.rewatch,
                    note: catalog.viewingNote(for: event.title)
                )
            }
            .reversed()
    }

    public static func diary(
        _ catalog: CargoPersonalCatalog, year: Int? = nil, limit: Int? = nil, calendar: Calendar = .current
    ) -> CargoDiary {
        let all = entries(catalog, year: year, calendar: calendar)
        return CargoDiary(year: year, total: all.count, entries: limit.map { Array(all.prefix($0)) } ?? all)
    }

    // MARK: Year in review

    public static func yearInReview(
        _ catalog: CargoPersonalCatalog, year: Int, facts: [UUID: CargoDiaryFacts], calendar: Calendar = .current
    ) -> CargoYearInReview {
        let rows = chronological(catalog).filter { Self.year(of: $0.event.watchedAt, calendar: calendar) == year }
        var months = [Int](repeating: 0, count: 12)
        var minutes = 0
        var withRuntime = 0
        var documentary = 0
        var other = 0
        var unknown = 0
        var perGroup: [Int: (title: String, year: Int?, watches: Int)] = [:]
        for row in rows {
            let event = row.event
            months[calendar.component(.month, from: event.watchedAt) - 1] += 1
            let fact = facts[event.id]
            if let runtime = fact?.runtimeMinutes, runtime > 0 {
                minutes += runtime
                withRuntime += 1
            }
            if let genres = fact?.genreIDs, !genres.isEmpty {
                if genres.contains(CargoShelf.documentaryGenreID) { documentary += 1 } else { other += 1 }
            } else {
                unknown += 1
            }
            var entry = perGroup[row.group] ?? (event.title.title, event.title.year, 0)
            entry.watches += 1
            perGroup[row.group] = entry
        }
        let hours = withRuntime > 0 ? (Double(minutes) / 6).rounded() / 10 : nil
        let top = perGroup.values
            .sorted { $0.watches == $1.watches ? $0.title < $1.title : $0.watches > $1.watches }
            .prefix(topTitleLimit)
            .map { CargoReviewTitle(title: $0.title, year: $0.year, watches: $0.watches) }
        let rewatches = rows.filter(\.rewatch).count
        let wholeTitles = rows.filter { $0.event.episode == nil }.count
        let split = documentary + other > 0 ? CargoDocumentarySplit(documentary: documentary, other: other, unknown: unknown) : nil

        var gaps = [
            CargoReviewGap(stat: "topDirectors", reason: "Cargo keeps no credits for watched titles, only the title, IDs and date."),
            CargoReviewGap(stat: "togetherVsSolo", reason: "Cargo has no solo or together mode, so a watch records no audience.")
        ]
        if hours == nil && !rows.isEmpty {
            gaps.append(CargoReviewGap(stat: "hoursWatched", reason: "No watched title has a known runtime. Runtimes come from titles on the SSD."))
        }
        if split == nil && !rows.isEmpty {
            gaps.append(CargoReviewGap(stat: "documentaryVsOther", reason: "No watched title has known genres. Genres come from titles on the SSD."))
        }
        let summary: String
        if rows.isEmpty {
            summary = "No watches in \(year)."
        } else {
            var parts = ["\(rows.count) watch\(rows.count == 1 ? "" : "es") in \(year)"]
            if let hours { parts.append("\(hours) hours with a known runtime") }
            if rewatches > 0 { parts.append("\(rewatches) rewatch\(rewatches == 1 ? "" : "es")") }
            summary = parts.joined(separator: ", ") + "."
        }
        return CargoYearInReview(
            year: year, watches: rows.count, titles: Set(rows.map(\.group)).count, rewatches: rewatches,
            movies: wholeTitles, episodes: rows.count - wholeTitles, hoursWatched: hours,
            watchesWithRuntime: withRuntime, watchesWithoutRuntime: rows.count - withRuntime,
            byMonth: months.enumerated().map { CargoReviewMonth(month: $0.offset + 1, watches: $0.element) },
            topTitles: top, documentaryVsOther: split, unsupported: gaps, summary: summary
        )
    }

    // MARK: Export

    public static let letterboxdHeader = "Title,Year,imdbID,tmdbID,WatchedDate,Rewatch,Review"

    /// `YYYY-MM-DD` in the calendar's time zone.
    public static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// A CSV field. It is quoted when it holds a comma, a quote or a line break.
    public static func csvField(_ text: String) -> String {
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The Letterboxd import file: one row per movie watch, oldest first. Letterboxd takes movies only, so
    /// episodes, series and downloaded videos are counted in `skipped`.
    public static func letterboxdCSV(
        _ entries: [CargoDiaryEntry], calendar: Calendar = .current
    ) -> (csv: String, count: Int, skipped: Int) {
        let movies = entries.filter { $0.mediaType == "movie" && $0.episode == nil && !($0.key?.hasPrefix("youtube:") ?? false) }
            .sorted { $0.watchedAt < $1.watchedAt }
        var lines = [letterboxdHeader]
        for entry in movies {
            let fields = [
                entry.title, entry.year.map(String.init) ?? "", entry.imdbID ?? "", entry.tmdbID.map(String.init) ?? "",
                dayString(entry.watchedAt, calendar: calendar), entry.rewatch ? "true" : "false", entry.note ?? ""
            ]
            lines.append(fields.map(csvField).joined(separator: ","))
        }
        return (lines.joined(separator: "\n") + "\n", movies.count, entries.count - movies.count)
    }

    /// The plain JSON export: the diary entries with the export date.
    public static func jsonExport(_ entries: [CargoDiaryEntry], exportedAt: Date) throws -> String {
        struct File: Encodable {
            let app = "Cargo"
            let kind = "viewing-diary"
            let version = 1
            let exportedAt: Date
            let entries: [CargoDiaryEntry]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(File(exportedAt: exportedAt, entries: entries)), as: UTF8.self)
    }

    public static func export(
        _ catalog: CargoPersonalCatalog, format: CargoDiaryExportFormat, year: Int? = nil,
        now: Date = Date(), calendar: Calendar = .current
    ) throws -> CargoDiaryExport {
        let all = entries(catalog, year: year, calendar: calendar)
        let suffix = year.map { "-\($0)" } ?? ""
        switch format {
        case .json:
            return CargoDiaryExport(
                format: .json, filename: "cargo-diary\(suffix).json", count: all.count, skipped: 0,
                content: try jsonExport(all, exportedAt: now)
            )
        case .letterboxd:
            let file = letterboxdCSV(all, calendar: calendar)
            return CargoDiaryExport(
                format: .letterboxd, filename: "cargo-letterboxd\(suffix).csv", count: file.count, skipped: file.skipped,
                content: file.csv
            )
        }
    }
}
