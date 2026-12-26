import Foundation

/// What a player does with a skip marker (intro, recap, credits, preview). Stored per device.
public enum CargoSkipMode: String, Codable, CaseIterable, Sendable {
    case off
    case button
    case auto

    public var title: String {
        switch self {
        case .off: "Off"
        case .button: "Button"
        case .auto: "Auto"
        }
    }

    public static let introStorageKey = "cargo.playback.skipIntro"
    public static let creditsStorageKey = "cargo.playback.skipCredits"

    /// A stored value, or the default (Button) when none is stored or it is not a mode.
    public init(storageValue: String?) {
        self = storageValue.flatMap(Self.init(rawValue:)) ?? .button
    }
}

/// The Skip Intro, Skip Recap, Skip Preview, Next Episode or Skip Credits button of a player.
public struct CargoSkipButton: Equatable, Sendable {
    public let segment: CargoSkipSegment
    public let label: String
    /// True when the button plays the next episode instead of seeking to the end of the segment.
    public let playsNextEpisode: Bool

    /// How long a skip button stays visible from the start of its segment, so a mistimed marker
    /// does not linger over the picture.
    public static let displayDuration: Double = 15

    /// The button for this position, or nil. Intro and recap follow the Skip Intro mode; credits
    /// and preview follow the Skip Credits mode. A segment shows its button for up to
    /// `displayDuration` seconds from its start (and never past its end), in Button mode only.
    public static func current(
        at position: Double,
        segments: [CargoSkipSegment],
        introMode: CargoSkipMode,
        creditsMode: CargoSkipMode,
        hasNextEpisode: Bool
    ) -> CargoSkipButton? {
        guard position.isFinite,
              let segment = segments.first(where: {
                  $0.isMarker && CargoIntroMarkers.mode(for: $0.category, intro: introMode, credits: creditsMode) == .button
                      && position >= $0.start
                      && position < min($0.end - 0.5, $0.start + displayDuration)
              }) else { return nil }
        switch segment.category {
        case "recap": return CargoSkipButton(segment: segment, label: "Skip Recap", playsNextEpisode: false)
        case "preview": return CargoSkipButton(segment: segment, label: "Skip Preview", playsNextEpisode: false)
        case "credits":
            return hasNextEpisode
                ? CargoSkipButton(segment: segment, label: "Next Episode", playsNextEpisode: true)
                : CargoSkipButton(segment: segment, label: "Skip Credits", playsNextEpisode: false)
        default: return CargoSkipButton(segment: segment, label: "Skip Intro", playsNextEpisode: false)
        }
    }
}

/// Intro, recap, credits and preview markers (#334). The rules that need no network: the two requests,
/// the two answers, the choice of one source per kind, and embedded chapter names.
public enum CargoIntroMarkers {
    public static let kinds: Set<String> = ["intro", "recap", "credits", "preview"]
    public static let theIntroDBSource = "theintrodb"
    public static let introDBSource = "introdb"
    public static let chaptersSource = "chapters"
    /// Cargo keeps an answer for 30 days, as Infuse does. An empty answer is never kept.
    public static let cacheLifetime: TimeInterval = 30 * 24 * 60 * 60
    /// A segment shorter than this is noise.
    public static let minimumLength: Double = 3

    /// Intro and recap follow Skip Intro. Credits and preview follow Skip Credits. Any other kind plays on.
    public static func mode(for kind: String, intro: CargoSkipMode, credits: CargoSkipMode) -> CargoSkipMode {
        switch kind {
        case "intro", "recap": intro
        case "credits", "preview": credits
        default: .auto
        }
    }

    /// The segments a player skips with no button: every SponsorBlock segment, and each marker whose mode is Auto.
    public static func autoSegments(_ segments: [CargoSkipSegment], intro: CargoSkipMode, credits: CargoSkipMode) -> [CargoSkipSegment] {
        segments.filter { !$0.isMarker || mode(for: $0.category, intro: intro, credits: credits) == .auto }
    }

    // MARK: Requests

    /// The key of one cache entry: a movie or one episode.
    public static func cacheKey(tmdbID: Int?, imdbID: String?, season: Int?, episode: Int?) -> String? {
        let base: String
        if let tmdbID, tmdbID > 0 {
            base = "tmdb:\(tmdbID)"
        } else if let imdbID = validIMDbID(imdbID) {
            base = "imdb:\(imdbID)"
        } else {
            return nil
        }
        if let season, let episode { return "\(base):s\(season)e\(episode)" }
        return base + ":movie"
    }

    public static func validIMDbID(_ value: String?) -> String? {
        guard let value, value.range(of: "^tt[0-9]{7,8}$", options: .regularExpression) != nil else { return nil }
        return value
    }

    /// TheIntroDB v4 `/media`. TMDB ID first, else IMDb ID. `durationSeconds` picks the release version.
    public static func theIntroDBURL(tmdbID: Int?, imdbID: String?, season: Int?, episode: Int?, durationSeconds: Double?) -> URL? {
        var items: [URLQueryItem] = []
        if let tmdbID, tmdbID > 0 {
            items.append(URLQueryItem(name: "tmdb_id", value: String(tmdbID)))
        } else if let imdbID = validIMDbID(imdbID) {
            items.append(URLQueryItem(name: "imdb_id", value: imdbID))
        } else {
            return nil
        }
        if let season, let episode {
            items.append(URLQueryItem(name: "season", value: String(season)))
            items.append(URLQueryItem(name: "episode", value: String(episode)))
        }
        if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration_ms", value: String(Int(durationSeconds * 1000))))
        }
        var components = URLComponents(string: "https://api.theintrodb.org/v4/media")
        components?.queryItems = items
        return components?.url
    }

    /// IntroDB `/segments`. It takes an IMDb ID only.
    public static func introDBURL(imdbID: String?, season: Int?, episode: Int?) -> URL? {
        guard let imdbID = validIMDbID(imdbID) else { return nil }
        var items = [URLQueryItem(name: "imdb_id", value: imdbID)]
        if let season, let episode {
            items.append(URLQueryItem(name: "season", value: String(season)))
            items.append(URLQueryItem(name: "episode", value: String(episode)))
        } else {
            items.append(URLQueryItem(name: "is_movie", value: "true"))
        }
        var components = URLComponents(string: "https://api.introdb.app/segments")
        components?.queryItems = items
        return components?.url
    }

    // MARK: Answers

    /// TheIntroDB: `{"intro":[{"start_ms":null,"end_ms":23000}],"credits":[{"start_ms":5801777,"end_ms":null}]}`.
    /// A null start means the start of the file. A null end means the end of the file.
    public static func parseTheIntroDB(_ data: Data, duration: Double?) -> [CargoSkipSegment] {
        guard let answer = try? JSONDecoder().decode(TheIntroDBAnswer.self, from: data) else { return [] }
        var rows: [(String, Double?, Double?)] = []
        for (kind, list) in [("intro", answer.intro), ("recap", answer.recap), ("credits", answer.credits), ("preview", answer.preview)] {
            for row in list ?? [] {
                rows.append((kind, row.start_ms.map { $0 / 1000 }, row.end_ms.map { $0 / 1000 }))
            }
        }
        return resolve(rows, duration: duration, source: theIntroDBSource)
    }

    /// IntroDB: `intro`, `recap` and `outro` (end credits) with `start_sec` and `end_sec`. A null segment is absent.
    public static func parseIntroDB(_ data: Data, duration: Double?) -> [CargoSkipSegment] {
        guard let answer = try? JSONDecoder().decode(IntroDBAnswer.self, from: data) else { return [] }
        var rows: [(String, Double?, Double?)] = []
        for (kind, row) in [("intro", answer.intro), ("recap", answer.recap), ("credits", answer.outro)] {
            if let row { rows.append((kind, row.start_sec, row.end_sec)) }
        }
        return resolve(rows, duration: duration, source: introDBSource)
    }

    /// Fills a null start with 0 and a null end with the file length. Drops a segment that is too short, runs
    /// backward, or ends after the file length (the times belong to another cut). Sorted by start.
    static func resolve(_ rows: [(String, Double?, Double?)], duration: Double?, source: String) -> [CargoSkipSegment] {
        let length = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return rows.compactMap { kind, rawStart, rawEnd -> CargoSkipSegment? in
            let start = rawStart ?? 0
            guard let end = rawEnd ?? length, start.isFinite, end.isFinite, start >= 0,
                  end - start >= minimumLength else { return nil }
            if let length, end > length + 1 || start >= length { return nil }
            return CargoSkipSegment(start: start, end: min(end, length ?? end), category: kind, source: source)
        }
        .sorted { $0.start < $1.start }
    }

    /// The segments of `first`, plus those of `second` for each kind that `first` lacks. One source per kind,
    /// so two sources with different times never give two buttons.
    public static func preferring(_ first: [CargoSkipSegment], over second: [CargoSkipSegment]) -> [CargoSkipSegment] {
        let taken = Set(first.map(\.category))
        return (first + second.filter { !taken.contains($0.category) }).sorted { $0.start < $1.start }
    }

    // MARK: Chapters

    public struct Chapter: Equatable, Sendable {
        public let title: String
        public let start: Double
        public let end: Double

        public init(title: String, start: Double, end: Double) {
            self.title = title
            self.start = start
            self.end = end
        }
    }

    /// The marker kind that a chapter title names, or nil. Only whole words count: Intro, Opening, OP, Recap,
    /// Previously, Credits, Ending, ED, Outro, Preview. "Chapter 3" and "Introduction" do not count.
    public static func kind(ofChapterTitle title: String) -> String? {
        let words = Set(title.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["intro", "opening", "op"]) { return "intro" }
        if !words.isDisjoint(with: ["recap", "previously"]) { return "recap" }
        if !words.isDisjoint(with: ["credits", "ending", "ed", "outro"]) { return "credits" }
        if words.contains("preview") { return "preview" }
        return nil
    }

    public static func chapterSegments(_ chapters: [Chapter], duration: Double?) -> [CargoSkipSegment] {
        resolve(chapters.compactMap { chapter in
            kind(ofChapterTitle: chapter.title).map { ($0, chapter.start, chapter.end) }
        }, duration: duration, source: chaptersSource)
    }

    /// The chapters from `ffprobe -show_chapters -print_format json`.
    public static func chapters(fromFFProbe data: Data) -> [Chapter] {
        guard let answer = try? JSONDecoder().decode(ChapterAnswer.self, from: data) else { return [] }
        return (answer.chapters ?? []).compactMap { row in
            guard let start = row.start_time.flatMap(Double.init), let end = row.end_time.flatMap(Double.init) else { return nil }
            return Chapter(title: row.tags?["title"] ?? "", start: start, end: end)
        }
    }

    private struct Span: Decodable { let start_ms: Double?; let end_ms: Double? }
    private struct TheIntroDBAnswer: Decodable {
        let intro: [Span]?
        let recap: [Span]?
        let credits: [Span]?
        let preview: [Span]?
    }
    private struct Timed: Decodable { let start_sec: Double?; let end_sec: Double? }
    private struct IntroDBAnswer: Decodable {
        let intro: Timed?
        let recap: Timed?
        let outro: Timed?
    }
    private struct ChapterAnswer: Decodable {
        struct Row: Decodable { let start_time: String?; let end_time: String?; let tags: [String: String]? }
        let chapters: [Row]?
    }
}

/// One cache entry: the answers of the two services for a movie or an episode, kept 30 days. The entry keeps
/// the answer text, and a play reads it again with the length of that file, so a file of another cut still
/// drops a segment that ends after its length.
public struct CargoMarkerCacheEntry: Codable, Equatable, Sendable {
    public var key: String
    public var fetchedAt: Date
    public var theIntroDB: String?
    public var introDB: String?

    public init(key: String, fetchedAt: Date, theIntroDB: String? = nil, introDB: String? = nil) {
        self.key = key
        self.fetchedAt = fetchedAt
        self.theIntroDB = theIntroDB
        self.introDB = introDB
    }

    public func isFresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age >= 0 && age < CargoIntroMarkers.cacheLifetime
    }

    /// True when an answer holds at least one marker. An entry with none is never kept, so the next play asks again.
    public var hasMarkers: Bool { !segments(duration: Self.anyLength).isEmpty }

    /// TheIntroDB first. IntroDB fills each kind that TheIntroDB lacks.
    public func segments(duration: Double?) -> [CargoSkipSegment] {
        CargoIntroMarkers.preferring(
            theIntroDB.map { CargoIntroMarkers.parseTheIntroDB(Data($0.utf8), duration: duration) } ?? [],
            over: introDB.map { CargoIntroMarkers.parseIntroDB(Data($0.utf8), duration: duration) } ?? []
        )
    }

    private static let anyLength: Double = 1_000_000
}

/// The answer of `/v1/playback/markers` (`cargoctl markers`): what each source gives for one movie or episode,
/// and what a player gets. Times are seconds, resolved against the length of the file.
public struct CargoMarkersReport: Codable, Equatable, Sendable {
    public var libraryItemID: String
    public var season: Int?
    public var episode: Int?
    public var tmdbID: Int?
    public var imdbID: String?
    public var durationSeconds: Double?
    /// The cache key, or nil when the title has no TMDB or IMDb ID.
    public var cacheKey: String?
    /// True when the answers came from the 30-day cache.
    public var fromCache: Bool
    public var chapters: [CargoSkipSegment]
    public var theIntroDB: [CargoSkipSegment]
    public var introDB: [CargoSkipSegment]
    /// What a screen gets in `skipSegments`: one source per kind, chapters first.
    public var served: [CargoSkipSegment]
    public var note: String?

    public init(
        libraryItemID: String, season: Int? = nil, episode: Int? = nil, tmdbID: Int? = nil, imdbID: String? = nil,
        durationSeconds: Double? = nil, cacheKey: String? = nil, fromCache: Bool = false,
        chapters: [CargoSkipSegment] = [], theIntroDB: [CargoSkipSegment] = [], introDB: [CargoSkipSegment] = [],
        served: [CargoSkipSegment] = [], note: String? = nil
    ) {
        self.libraryItemID = libraryItemID
        self.season = season
        self.episode = episode
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.durationSeconds = durationSeconds
        self.cacheKey = cacheKey
        self.fromCache = fromCache
        self.chapters = chapters
        self.theIntroDB = theIntroDB
        self.introDB = introDB
        self.served = served
        self.note = note
    }
}

/// The body of `/v1/playback/markers`. `fresh` skips the 30-day cache.
public struct CargoMarkersRequest: Codable, Equatable, Sendable {
    public let libraryItemID: String
    public let season: Int?
    public let episode: Int?
    public let fresh: Bool?

    public init(libraryItemID: String, season: Int? = nil, episode: Int? = nil, fresh: Bool? = nil) {
        self.libraryItemID = libraryItemID
        self.season = season
        self.episode = episode
        self.fresh = fresh
    }
}
