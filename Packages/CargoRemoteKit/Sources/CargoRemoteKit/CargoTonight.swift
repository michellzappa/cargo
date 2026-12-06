import Foundation

/// TMDB genre names by ID, for movies and series. TMDB keeps these IDs stable.
public enum CargoTMDBGenres {
    public static let names: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary",
        18: "Drama", 10751: "Family", 14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music",
        9648: "Mystery", 10749: "Romance", 878: "Science Fiction", 10770: "TV Movie", 53: "Thriller",
        10752: "War", 37: "Western", 10759: "Action & Adventure", 10762: "Kids", 10763: "News",
        10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap", 10767: "Talk", 10768: "War & Politics"
    ]

    /// The names of the known IDs, in the order of the IDs.
    public static func names(of ids: [Int]) -> [String] {
        ids.compactMap { names[$0] }
    }
}

/// A mood for the tonight picker. Each mood favours some TMDB genres and works against others.
public enum CargoTonightMood: String, CaseIterable, Codable, Sendable {
    case light, tense, thoughtful, romantic, epic, scary

    public var favouredGenreIDs: Set<Int> {
        switch self {
        case .light: return [35, 16, 10751, 10402, 10762]
        case .tense: return [53, 80, 9648, 28, 10759]
        case .thoughtful: return [18, 99, 36, 10768]
        case .romantic: return [10749]
        case .epic: return [12, 14, 878, 10752, 10765, 37]
        case .scary: return [27]
        }
    }

    public var avoidedGenreIDs: Set<Int> {
        switch self {
        case .light: return [27, 53, 10752]
        case .tense: return [10751, 10762]
        case .thoughtful: return [10762]
        case .romantic: return [27]
        case .epic: return []
        case .scary: return [10751, 10762]
        }
    }

    /// The mood names, for a usage line.
    public static var namesLine: String { allCases.map(\.rawValue).joined(separator: ", ") }
}

/// One unwatched title on the SSD. The resident builds one per library movie or series.
public struct CargoTonightCandidate: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case movie, series }

    public let libraryItemID: String
    public let kind: Kind
    public let title: String
    public let year: Int?
    public let genreIDs: [Int]
    /// TMDB vote average, 0 to 10.
    public let rating: Double?
    /// Minutes of the movie, or of the next episode. Nil when TMDB gave no runtime.
    public let runtimeMinutes: Int?
    /// The next unwatched episode of a series on the SSD. Nil for a movie.
    public let nextEpisode: CargoPersonalEpisode?
    /// Unwatched episodes of a series on the SSD. 0 for a movie.
    public let unwatchedEpisodes: Int
    /// The person watched part of the series, or stopped in the movie.
    public let isInProgress: Bool
    /// A saved position exists for a file of the title.
    public let canResume: Bool
    public let addedAt: Date

    public init(
        libraryItemID: String, kind: Kind, title: String, year: Int? = nil, genreIDs: [Int] = [], rating: Double? = nil,
        runtimeMinutes: Int? = nil, nextEpisode: CargoPersonalEpisode? = nil, unwatchedEpisodes: Int = 0,
        isInProgress: Bool = false, canResume: Bool = false, addedAt: Date
    ) {
        self.libraryItemID = libraryItemID
        self.kind = kind
        self.title = title
        self.year = year
        self.genreIDs = genreIDs
        self.rating = rating
        self.runtimeMinutes = runtimeMinutes
        self.nextEpisode = nextEpisode
        self.unwatchedEpisodes = unwatchedEpisodes
        self.isInProgress = isInProgress
        self.canResume = canResume
        self.addedAt = addedAt
    }

    public var displayTitle: String { year.map { "\(title) (\($0))" } ?? title }
}

/// One title the picker suggests, with the reasons.
public struct CargoTonightPick: Codable, Equatable, Sendable {
    public let libraryItemID: String
    public let kind: CargoTonightCandidate.Kind
    public let title: String
    public let year: Int?
    /// "S01E03 · Name" for a series.
    public let episode: String?
    public let runtimeMinutes: Int?
    /// How many unwatched episodes fit in the time. Nil for a movie.
    public let episodesThatFit: Int?
    public let genres: [String]
    public let rating: Double?
    public let score: Double
    public let reasons: [String]
}

/// What the picker found for the time and mood.
public struct CargoTonightResult: Codable, Equatable, Sendable {
    public let minutes: Int
    public let mood: CargoTonightMood?
    public let picks: [CargoTonightPick]
    /// Unwatched titles on the SSD that the picker looked at.
    public let consideredCount: Int
    /// Titles left out because they run longer than the time.
    public let tooLongCount: Int
    public let summary: String
}

/// The request body of `POST /v1/tonight`.
public struct CargoTonightRequest: Codable, Equatable, Sendable {
    public let minutes: Int
    public let mood: CargoTonightMood?
    public let limit: Int?

    public init(minutes: Int, mood: CargoTonightMood? = nil, limit: Int? = nil) {
        self.minutes = minutes
        self.mood = mood
        self.limit = limit
    }
}

/// The tonight picker. Pure: no network, no state. It picks from unwatched titles on the SSD that fit the time,
/// and ranks them by mood, rating, a series in progress, a saved position, how well the time is used, and
/// how new the title is on the SSD.
public enum CargoTonight {
    public static let defaultLimit = 5
    public static let minutes: ClosedRange<Int> = 10...600
    public static let limits: ClosedRange<Int> = 1...25
    /// A title added in this many days counts as new on the SSD.
    public static let newDays: Double = 14

    public static func pick(
        _ candidates: [CargoTonightCandidate], minutes: Int, mood: CargoTonightMood?, limit: Int = defaultLimit,
        now: Date
    ) -> CargoTonightResult {
        var tooLong = 0
        var picks: [CargoTonightPick] = []
        for candidate in candidates {
            guard let pick = score(candidate, minutes: minutes, mood: mood, now: now) else {
                tooLong += 1
                continue
            }
            picks.append(pick)
        }
        picks.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        let kept = Array(picks.prefix(max(0, limit)))
        let summary: String
        if candidates.isEmpty {
            summary = "Nothing unwatched waits on the SSD."
        } else if kept.isEmpty {
            summary = "Nothing unwatched on the SSD fits in \(minutes) minutes."
        } else {
            let moodText = mood.map { " for a \($0.rawValue) mood" } ?? ""
            summary = "\(kept.count) pick\(kept.count == 1 ? "" : "s") for \(minutes) minutes\(moodText), from \(candidates.count) unwatched title\(candidates.count == 1 ? "" : "s") on the SSD."
        }
        return CargoTonightResult(
            minutes: minutes, mood: mood, picks: kept, consideredCount: candidates.count, tooLongCount: tooLong,
            summary: summary
        )
    }

    /// The pick for one candidate, or nil when it runs longer than the time.
    public static func score(
        _ candidate: CargoTonightCandidate, minutes: Int, mood: CargoTonightMood?, now: Date
    ) -> CargoTonightPick? {
        var score = 0.0
        var reasons: [String] = []
        var episodesThatFit: Int?
        if let runtime = candidate.runtimeMinutes, runtime > 0 {
            guard runtime <= minutes else { return nil }
            switch candidate.kind {
            case .movie:
                score += 2 * Double(runtime) / Double(minutes)
                reasons.append("Runs \(runtime) min of your \(minutes)")
            case .series:
                let fit = min(max(candidate.unwatchedEpisodes, 1), minutes / runtime)
                episodesThatFit = fit
                score += 2 * Double(fit * runtime) / Double(minutes)
                reasons.append(fit == 1 ? "One \(runtime)-min episode fits" : "\(fit) episodes of \(runtime) min fit")
            }
        } else {
            score += 0.5
            reasons.append("Runtime unknown")
        }
        if let mood {
            let genres = Set(candidate.genreIDs)
            let matched = genres.intersection(mood.favouredGenreIDs)
            if !matched.isEmpty {
                score += 3
                let names = CargoTMDBGenres.names(of: candidate.genreIDs.filter(matched.contains))
                reasons.append("Fits a \(mood.rawValue) mood: \(names.joined(separator: ", "))")
            }
            if !genres.isDisjoint(with: mood.avoidedGenreIDs) {
                score -= 3
            }
        }
        if let rating = candidate.rating, rating > 0 {
            score += (rating - 5) / 2
            reasons.append(String(format: "Rated %.1f", rating))
        }
        if candidate.canResume {
            score += 1
            reasons.append("Resume where you stopped")
        } else if candidate.isInProgress {
            score += 1.5
            reasons.append("Continues a series you watch")
        }
        if now.timeIntervalSince(candidate.addedAt) <= newDays * 86_400 {
            score += 0.5
            reasons.append("New on the SSD")
        }
        return CargoTonightPick(
            libraryItemID: candidate.libraryItemID, kind: candidate.kind, title: candidate.title, year: candidate.year,
            episode: candidate.nextEpisode?.label, runtimeMinutes: candidate.runtimeMinutes,
            episodesThatFit: episodesThatFit, genres: CargoTMDBGenres.names(of: candidate.genreIDs),
            rating: candidate.rating, score: (score * 100).rounded() / 100, reasons: reasons
        )
    }
}
