import Foundation

/// Facts about a title that come from outside TMDB and OMDb. The resident reads and caches
/// them, and every app only draws them. Each part is absent when its source has no data.
public struct CargoTitleEnrichment: Codable, Equatable, Sendable {
    /// How the IMDb votes split over the ten scores.
    public let histogram: CargoRatingHistogram?
    /// Representation tests with a known result, from Wikidata, in display order.
    public let assessments: [CargoTitleAssessment]?
    /// Major awards won, from Wikidata (P166), in display order.
    public let awards: [CargoTitleAward]?
    /// Per-episode IMDb ratings for a TV series, for the season/episode heatmap.
    public let episodeHeatmap: CargoEpisodeHeatmap?
    /// IMDb Parents Guide severity breakdown (Violence, Nudity, Profanity, Alcohol, Intense).
    public let contentAdvisory: CargoContentAdvisory?
    /// Whether the film has a mid-credits or post-credits stinger (from TMDB keywords).
    public let postCreditsScene: CargoPostCreditsScene?

    public init(
        histogram: CargoRatingHistogram? = nil,
        assessments: [CargoTitleAssessment]? = nil,
        awards: [CargoTitleAward]? = nil,
        episodeHeatmap: CargoEpisodeHeatmap? = nil,
        contentAdvisory: CargoContentAdvisory? = nil,
        postCreditsScene: CargoPostCreditsScene? = nil
    ) {
        self.histogram = histogram
        self.assessments = assessments
        self.awards = awards
        self.episodeHeatmap = episodeHeatmap
        self.contentAdvisory = contentAdvisory
        self.postCreditsScene = postCreditsScene
    }

    public var isEmpty: Bool {
        histogram == nil
            && (assessments ?? []).isEmpty
            && (awards ?? []).isEmpty
            && episodeHeatmap == nil
            && contentAdvisory == nil
            && postCreditsScene == nil
    }
}

// MARK: - Rating histogram

/// The IMDb votes for each score from 1 to 10.
public struct CargoRatingHistogram: Codable, Equatable, Sendable {
    public static let scores = 1...10

    /// Ten counts. The first is the votes for score 1.
    public let votes: [Int]
    /// The score that IMDb shows. IMDb weights it, so it is not the mean of `votes`.
    public let rating: Double?

    /// Nil unless `votes` holds ten counts, none negative, with at least one vote.
    public init?(votes: [Int], rating: Double?) {
        guard votes.count == Self.scores.count, votes.allSatisfy({ $0 >= 0 }),
              votes.contains(where: { $0 > 0 }) else { return nil }
        // A sum that overflows is not a vote count.
        var sum = 0
        for count in votes {
            let (next, overflow) = sum.addingReportingOverflow(count)
            guard !overflow else { return nil }
            sum = next
        }
        self.votes = votes
        self.rating = rating.flatMap { (1...10).contains($0) ? $0 : nil }
    }

    /// Reads (score, votes) pairs in any order. A missing score has no votes.
    /// A score out of range or listed twice makes the whole answer invalid.
    public init?(pairs: [(score: Int, votes: Int)], rating: Double?) {
        var counts = [Int](repeating: 0, count: Self.scores.count)
        var seen: Set<Int> = []
        for pair in pairs {
            guard Self.scores.contains(pair.score), seen.insert(pair.score).inserted else { return nil }
            counts[pair.score - 1] = pair.votes
        }
        self.init(votes: counts, rating: rating)
    }

    private enum CodingKeys: String, CodingKey { case votes, rating }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let value = Self(
            votes: try container.decode([Int].self, forKey: .votes),
            rating: try container.decodeIfPresent(Double.self, forKey: .rating)
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .votes, in: container, debugDescription: "Not ten vote counts"
            )
        }
        self = value
    }

    public var totalVotes: Int { votes.reduce(0, +) }

    /// The score with the most votes. The higher score wins a tie.
    public var peakScore: Int {
        let most = votes.max() ?? 0
        return (votes.lastIndex(of: most) ?? 0) + 1
    }

    /// Bar heights from 0 to 1. The tallest bar is 1.
    public var heights: [Double] {
        let most = Double(votes.max() ?? 1)
        return votes.map { Double($0) / most }
    }

    public func share(of score: Int) -> Double {
        guard Self.scores.contains(score) else { return 0 }
        return Double(votes[score - 1]) / Double(totalVotes)
    }

    /// "31%", or "<1%" for a score with a few votes.
    public func shareText(of score: Int) -> String {
        let percent = share(of: score) * 100
        if percent > 0, percent < 1 { return "<1%" }
        return "\(Int(percent.rounded()))%"
    }

    /// One line for each score from 10 to 1: "10: 31% (713K)".
    public var breakdownLines: [String] {
        Self.scores.reversed().map { score in
            "\(score): \(shareText(of: score)) (\(CargoTitleRatings.compactCount(votes[score - 1])))"
        }
    }

    public var helpText: String {
        (["IMDb votes by score"] + breakdownLines).joined(separator: "\n")
    }

    public var accessibilityLabel: String {
        "IMDb votes by score. Most voted \(peakScore), \(shareText(of: peakScore)). "
            + "9 or 10, \(Self.spokenPercent(share(of: 9) + share(of: 10))). "
            + "1 or 2, \(Self.spokenPercent(share(of: 1) + share(of: 2)))."
    }

    private static func spokenPercent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }
}

// MARK: - Representation tests

/// The result of one representation test for one film.
public struct CargoTitleAssessment: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// The tests that Cargo shows, in display order.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case bechdel

        public var name: String {
            switch self {
            case .bechdel: "Bechdel"
            }
        }

        /// What the test asks of a film.
        public var rule: String {
            switch self {
            case .bechdel: "Two women talk to each other about something other than a man."
            }
        }
    }

    public enum Outcome: String, Codable, Sendable {
        case passes
        case fails

        public var word: String {
            switch self {
            case .passes: "Passes"
            case .fails: "Fails"
            }
        }

        public var symbol: String {
            switch self {
            case .passes: "checkmark"
            case .fails: "xmark"
            }
        }
    }

    public let kind: Kind
    public let outcome: Outcome

    public init(kind: Kind, outcome: Outcome) {
        self.kind = kind
        self.outcome = outcome
    }

    public var id: String { kind.rawValue }

    public var helpText: String { "\(outcome.word) the \(kind.name) test\n\(kind.rule)" }
    public var accessibilityLabel: String { "\(outcome.word) the \(kind.name) test. \(kind.rule)" }

    /// One result for each test, in display order. A test with both results is left out,
    /// because the source contradicts itself.
    public static func resolved(_ statements: [CargoTitleAssessment]) -> [CargoTitleAssessment] {
        Kind.allCases.compactMap { kind in
            let outcomes = Set(statements.filter { $0.kind == kind }.map(\.outcome))
            guard outcomes.count == 1, let outcome = outcomes.first else { return nil }
            return CargoTitleAssessment(kind: kind, outcome: outcome)
        }
    }
}

// MARK: - Major awards

/// One major award won by a film, from Wikidata (P166).
public struct CargoTitleAward: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case oscarBestPicture
        case oscarBestDirector
        case oscarBestActor
        case oscarBestActress
        case oscarBestSupportingActor
        case oscarBestSupportingActress
        case oscarBestOriginalScreenplay
        case oscarBestAdaptedScreenplay
        case oscarBestInternationalFeature
        case oscarBestAnimatedFeature
        case oscarBestDocumentaryFeature
        case oscarBestCinematography
        case oscarBestOriginalScore
        case oscarBestOriginalSong
        case oscarBestVisualEffects
        case oscarBestFilmEditing
        case oscarBestProductionDesign
        case oscarBestCostumeDesign
        case oscarBestSound
        case palmeDor
        case goldenLion
        case goldenBear
        case baftaBestFilm

        public var isOscar: Bool {
            rawValue.hasPrefix("oscar")
        }

        public var name: String {
            switch self {
            case .oscarBestPicture: "Best Picture"
            case .oscarBestDirector: "Best Director"
            case .oscarBestActor: "Best Actor"
            case .oscarBestActress: "Best Actress"
            case .oscarBestSupportingActor: "Best Supporting Actor"
            case .oscarBestSupportingActress: "Best Supporting Actress"
            case .oscarBestOriginalScreenplay: "Best Original Screenplay"
            case .oscarBestAdaptedScreenplay: "Best Adapted Screenplay"
            case .oscarBestInternationalFeature: "Best International Feature"
            case .oscarBestAnimatedFeature: "Best Animated Feature"
            case .oscarBestDocumentaryFeature: "Best Documentary Feature"
            case .oscarBestCinematography: "Best Cinematography"
            case .oscarBestOriginalScore: "Best Original Score"
            case .oscarBestOriginalSong: "Best Original Song"
            case .oscarBestVisualEffects: "Best Visual Effects"
            case .oscarBestFilmEditing: "Best Film Editing"
            case .oscarBestProductionDesign: "Best Production Design"
            case .oscarBestCostumeDesign: "Best Costume Design"
            case .oscarBestSound: "Best Sound"
            case .palmeDor: "Palme d'Or"
            case .goldenLion: "Golden Lion"
            case .goldenBear: "Golden Bear"
            case .baftaBestFilm: "BAFTA Best Film"
            }
        }

        public var fullName: String {
            isOscar ? "Oscar: \(name)" : name
        }
    }

    public struct Summary: Equatable, Sendable {
        public let label: String
        public let helpText: String
        public let accessibilityLabel: String
    }

    public let kind: Kind
    public var id: String { kind.rawValue }

    public init(kind: Kind) {
        self.kind = kind
    }

    /// Deduplicates and orders awards in display order.
    public static func resolved(_ awards: [CargoTitleAward]) -> [CargoTitleAward] {
        let present = Set(awards.map(\.kind))
        return Kind.allCases.filter { present.contains($0) }.map(CargoTitleAward.init)
    }

    /// Collapses a film's major awards into one short pill label and a full breakdown tooltip.
    public static func summary(_ awards: [CargoTitleAward]) -> Summary? {
        let ordered = resolved(awards)
        guard !ordered.isEmpty else { return nil }
        let oscars = ordered.filter(\.kind.isOscar)
        let others = ordered.filter { !$0.kind.isOscar }

        var parts: [String] = []
        if oscars.count == 1, let only = oscars.first {
            parts.append(only.kind == .oscarBestPicture ? "Best Picture" : "1 Oscar")
        } else if oscars.count > 1 {
            parts.append("\(oscars.count) Oscars")
        }
        for award in others {
            parts.append(award.kind.name)
        }
        let label = parts.joined(separator: " · ")
        let lines = ordered.map(\.kind.fullName)
        let helpText = (["Major awards"] + lines).joined(separator: "\n")
        let spoken = "Awards: " + lines.joined(separator: ", ")
        return Summary(label: label, helpText: helpText, accessibilityLabel: spoken)
    }
}

// MARK: - Episode ratings heatmap

/// Per-episode IMDb ratings for a TV series, displayed as a season-by-episode heatmap.
public struct CargoEpisodeHeatmap: Codable, Equatable, Sendable {
    public enum Band: String, Sendable {
        case awesome, great, good, mixed, poor

        public static func from(rating: Double) -> Band {
            if rating >= 9.0 { return .awesome }
            if rating >= 8.0 { return .great }
            if rating >= 7.0 { return .good }
            if rating >= 6.0 { return .mixed }
            return .poor
        }
    }

    public struct Episode: Codable, Equatable, Hashable, Identifiable, Sendable {
        public let season: Int
        public let episode: Int
        public let title: String?
        public let rating: Double
        public let votes: Int?

        public var id: String { "\(season)-\(episode)" }
        public var band: Band { Band.from(rating: rating) }

        public var ratingText: String {
            String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rating)
        }

        public var helpText: String {
            var parts = ["S\(season)E\(episode)"]
            if let title, !title.isEmpty { parts.append(title) }
            parts.append("IMDb \(ratingText)")
            if let votes, votes > 0 { parts.append("\(CargoTitleRatings.compactCount(votes)) votes") }
            return parts.joined(separator: " · ")
        }

        public init(season: Int, episode: Int, title: String? = nil, rating: Double, votes: Int? = nil) {
            self.season = season
            self.episode = episode
            self.title = title
            self.rating = rating
            self.votes = votes
        }
    }

    public let episodes: [Episode]

    public init?(episodes: [Episode]) {
        let valid = episodes.filter {
            $0.season > 0 && $0.episode > 0 && $0.rating > 0 && $0.rating <= 10
        }
        guard !valid.isEmpty else { return nil }
        self.episodes = valid.sorted {
            $0.season == $1.season ? $0.episode < $1.episode : $0.season < $1.season
        }
    }

    /// Sorted positive season numbers.
    public var seasons: [Int] {
        Array(Set(episodes.map(\.season))).sorted()
    }

    /// The highest episode number across all seasons.
    public var maxEpisodeNumber: Int {
        episodes.map(\.episode).max() ?? 0
    }

    /// Lookup map keyed by `"season-episode"`.
    public var byCoordinate: [String: Episode] {
        Dictionary(episodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Mean IMDb rating of one season, or nil if no episodes have ratings.
    public func seasonAverage(_ season: Int) -> Double? {
        let seasonEpisodes = episodes.filter { $0.season == season }
        guard !seasonEpisodes.isEmpty else { return nil }
        return seasonEpisodes.map(\.rating).reduce(0, +) / Double(seasonEpisodes.count)
    }

    public func seasonAverageText(_ season: Int) -> String? {
        seasonAverage(season).map { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), $0) }
    }
}

/// The IMDb GraphQL query for per-episode ratings of a TV series, and its paginated answer.
public enum CargoIMDbEpisodesQuery {
    public static let text = """
    query EpisodeRatings($id: ID!, $after: ID) {
      title(id: $id) {
        episodes {
          episodes(first: 250, after: $after) {
            edges {
              node {
                titleText { text }
                series { episodeNumber { seasonNumber episodeNumber } }
                ratingsSummary { aggregateRating voteCount }
              }
            }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    }
    """

    public struct Answer: Decodable, Sendable {
        struct Title: Decodable, Sendable {
            struct EpisodesContainer: Decodable, Sendable {
                struct Connection: Decodable, Sendable {
                    struct Edge: Decodable, Sendable {
                        struct Node: Decodable, Sendable {
                            struct TitleText: Decodable, Sendable { let text: String? }
                            struct Series: Decodable, Sendable {
                                struct EpNum: Decodable, Sendable {
                                    let seasonNumber: Int?
                                    let episodeNumber: Int?
                                }
                                let episodeNumber: EpNum?
                            }
                            struct Ratings: Decodable, Sendable {
                                let aggregateRating: Double?
                                let voteCount: Int?
                            }
                            let titleText: TitleText?
                            let series: Series?
                            let ratingsSummary: Ratings?
                        }
                        let node: Node?
                    }
                    struct PageInfo: Decodable, Sendable {
                        let hasNextPage: Bool?
                        let endCursor: String?
                    }
                    let edges: [Edge]?
                    let pageInfo: PageInfo?
                }
                let episodes: Connection?
            }
            let episodes: EpisodesContainer?
        }
        let title: Title?

        public var episodes: [CargoEpisodeHeatmap.Episode] {
            (title?.episodes?.episodes?.edges ?? []).compactMap { edge in
                guard let node = edge.node,
                      let season = node.series?.episodeNumber?.seasonNumber, season > 0,
                      let number = node.series?.episodeNumber?.episodeNumber, number > 0,
                      let rating = node.ratingsSummary?.aggregateRating, rating > 0, rating <= 10 else {
                    return nil
                }
                return CargoEpisodeHeatmap.Episode(
                    season: season,
                    episode: number,
                    title: node.titleText?.text,
                    rating: rating,
                    votes: node.ratingsSummary?.voteCount
                )
            }
        }

        public var nextCursor: String? {
            guard title?.episodes?.episodes?.pageInfo?.hasNextPage == true else { return nil }
            return title?.episodes?.episodes?.pageInfo?.endCursor
        }
    }
}

// MARK: - Content advisory & post-credits

/// IMDb Parents Guide severity levels for a title.
public struct CargoContentAdvisory: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case violence, nudity, profanity, frightening, alcohol

        public var shortName: String {
            switch self {
            case .violence: "Violence"
            case .nudity: "Nudity"
            case .profanity: "Profanity"
            case .frightening: "Intense"
            case .alcohol: "Alcohol"
            }
        }

        public var fullName: String {
            switch self {
            case .violence: "Violence & Gore"
            case .nudity: "Sex & Nudity"
            case .profanity: "Profanity"
            case .frightening: "Frightening & Intense"
            case .alcohol: "Alcohol, Drugs & Smoking"
            }
        }
    }

    public enum Severity: Int, Codable, Comparable, Sendable {
        case none = 0
        case mild = 1
        case moderate = 2
        case severe = 3

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        public var label: String {
            switch self {
            case .none: "None"
            case .mild: "Mild"
            case .moderate: "Moderate"
            case .severe: "Severe"
            }
        }
    }

    public struct Item: Codable, Equatable, Hashable, Identifiable, Sendable {
        public let kind: Kind
        public let severity: Severity
        public var id: String { kind.rawValue }

        public init(kind: Kind, severity: Severity) {
            self.kind = kind
            self.severity = severity
        }
    }

    public let items: [Item]

    public init?(items: [Item]) {
        let map = Dictionary(items.map { ($0.kind, $0.severity) }, uniquingKeysWith: { max($0, $1) })
        let ordered = Kind.allCases.compactMap { kind in map[kind].map { Item(kind: kind, severity: $0) } }
        guard !ordered.isEmpty else { return nil }
        self.items = ordered
    }

    /// Categories rated Moderate or Severe, ordered severest first.
    public var notable: [Item] {
        items
            .filter { $0.severity >= .moderate }
            .sorted { $0.severity == $1.severity ? false : $0.severity > $1.severity }
    }

    public var highestSeverity: Severity {
        items.map(\.severity).max() ?? .none
    }

    /// Compact pill label listing up to two Moderate/Severe categories, or nil when mild/none.
    public var pillLabel: String? {
        let top = notable.prefix(2).map(\.kind.shortName)
        return top.isEmpty ? nil : top.joined(separator: " · ")
    }

    public var helpText: String {
        (["Parents Guide (IMDb)"] + items.map { "\($0.kind.fullName): \($0.severity.label)" }).joined(separator: "\n")
    }

    public var accessibilityLabel: String {
        "Content advisory: " + items.map { "\($0.kind.fullName), \($0.severity.label)" }.joined(separator: ", ")
    }
}

/// Whether a movie includes a mid-credits or post-credits scene (from TMDB keywords).
public enum CargoPostCreditsScene: String, Codable, Equatable, Sendable {
    case during, after, both

    public var label: String {
        switch self {
        case .during: "Mid-credits scene"
        case .after: "Post-credits scene"
        case .both: "Mid & post-credits"
        }
    }

    public var helpText: String {
        switch self {
        case .during: "Includes a scene during the credits."
        case .after: "Includes a scene after the credits."
        case .both: "Includes scenes both during and after the credits."
        }
    }

    public static func from(keywords: [String]) -> CargoPostCreditsScene? {
        let lower = Set(keywords.map { $0.lowercased() })
        let hasDuring = lower.contains("duringcreditsstinger")
        let hasAfter = lower.contains("aftercreditsstinger")
        switch (hasDuring, hasAfter) {
        case (true, true): return .both
        case (true, false): return .during
        case (false, true): return .after
        case (false, false): return nil
        }
    }
}

// MARK: - Source answers

/// The IMDb GraphQL query for the votes by score and Parents Guide, and its answer.
public enum CargoIMDbHistogramQuery {
    public static let text = """
    query Histogram($id: ID!) { title(id: $id) {
      ratingsSummary { aggregateRating }
      aggregateRatingsBreakdown { histogram { histogramValues { rating voteCount } } }
      parentsGuide { categories { category { id } severity { id } } }
    } }
    """

    /// The `data` object of the answer. Every level is null for a title with no votes.
    public struct Answer: Decodable, Sendable {
        struct Title: Decodable, Sendable {
            struct Summary: Decodable, Sendable { let aggregateRating: Double? }
            struct Breakdown: Decodable, Sendable {
                struct Histogram: Decodable, Sendable {
                    struct Value: Decodable, Sendable {
                        let rating: Int
                        let voteCount: Int
                    }
                    let histogramValues: [Value]?
                }
                let histogram: Histogram?
            }
            struct ParentsGuide: Decodable, Sendable {
                struct CategoryEntry: Decodable, Sendable {
                    struct Ref: Decodable, Sendable { let id: String? }
                    let category: Ref?
                    let severity: Ref?
                }
                let categories: [CategoryEntry]?
            }
            let ratingsSummary: Summary?
            let aggregateRatingsBreakdown: Breakdown?
            let parentsGuide: ParentsGuide?
        }
        let title: Title?

        public var histogram: CargoRatingHistogram? {
            guard let values = title?.aggregateRatingsBreakdown?.histogram?.histogramValues else { return nil }
            return CargoRatingHistogram(
                pairs: values.map { (score: $0.rating, votes: $0.voteCount) },
                rating: title?.ratingsSummary?.aggregateRating
            )
        }

        public var contentAdvisory: CargoContentAdvisory? {
            guard let entries = title?.parentsGuide?.categories else { return nil }
            let items: [CargoContentAdvisory.Item] = entries.compactMap { entry in
                guard let catID = entry.category?.id,
                      let sevID = entry.severity?.id,
                      let kind = Self.categoryMap[catID],
                      let severity = Self.severityMap[sevID] else { return nil }
                return CargoContentAdvisory.Item(kind: kind, severity: severity)
            }
            return CargoContentAdvisory(items: items)
        }

        private static let categoryMap: [String: CargoContentAdvisory.Kind] = [
            "VIOLENCE": .violence,
            "NUDITY": .nudity,
            "PROFANITY": .profanity,
            "FRIGHTENING": .frightening,
            "ALCOHOL": .alcohol,
        ]

        private static let severityMap: [String: CargoContentAdvisory.Severity] = [
            "noneVotes": .none,
            "mildVotes": .mild,
            "moderateVotes": .moderate,
            "severeVotes": .severe,
        ]
    }
}

/// The Wikidata query for the representation tests of one film, and its answer.
public enum CargoWikidataAssessments {
    /// An IMDb title ID is "tt" and digits. Nothing else goes into a query.
    public static func isIMDbTitleID(_ id: String) -> Bool {
        id.wholeMatch(of: /tt[0-9]{5,12}/) != nil
    }

    /// The Bechdel assessment (P5021 + P9259) and major awards (P166) of the film with this IMDb ID (P345).
    public static func query(imdbID: String) -> String? {
        guard isIMDbTitleID(imdbID) else { return nil }
        return """
        SELECT ?assessment ?outcome ?award WHERE { \
        ?item wdt:P345 "\(imdbID)" . \
        { ?item p:P5021 ?statement . ?statement ps:P5021 ?assessment ; pq:P9259 ?outcome . } \
        UNION { ?item wdt:P166 ?award . } }
        """
    }

    public static func assessments(from data: Data) throws -> [CargoTitleAssessment] {
        try signals(from: data).assessments
    }

    public static func signals(from data: Data) throws -> (assessments: [CargoTitleAssessment], awards: [CargoTitleAward]) {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        let assessments = CargoTitleAssessment.resolved(answer.results.bindings.compactMap { binding in
            guard let assessmentURI = binding.assessment?.value,
                  let outcomeURI = binding.outcome?.value,
                  let kind = kinds[entityID(assessmentURI)],
                  let outcome = outcomes[entityID(outcomeURI)] else { return nil }
            return CargoTitleAssessment(kind: kind, outcome: outcome)
        })
        let awards = CargoTitleAward.resolved(answer.results.bindings.compactMap { binding in
            guard let awardURI = binding.award?.value,
                  let kind = awardKinds[entityID(awardURI)] else { return nil }
            return CargoTitleAward(kind: kind)
        })
        return (assessments, awards)
    }

    private static let kinds: [String: CargoTitleAssessment.Kind] = [
        "Q4165246": .bechdel,
    ]
    private static let outcomes: [String: CargoTitleAssessment.Outcome] = [
        "Q105773168": .passes, "Q105773155": .fails,
    ]
    private static let awardKinds: [String: CargoTitleAward.Kind] = [
        "Q102427": .oscarBestPicture,
        "Q103360": .oscarBestDirector,
        "Q103916": .oscarBestActor,
        "Q103618": .oscarBestActress,
        "Q106291": .oscarBestSupportingActor,
        "Q106301": .oscarBestSupportingActress,
        "Q41417": .oscarBestOriginalScreenplay,
        "Q107258": .oscarBestAdaptedScreenplay,
        "Q105304": .oscarBestInternationalFeature,
        "Q106800": .oscarBestAnimatedFeature,
        "Q111332": .oscarBestDocumentaryFeature,
        "Q131520": .oscarBestCinematography,
        "Q488651": .oscarBestOriginalScore,
        "Q112243": .oscarBestOriginalSong,
        "Q393686": .oscarBestVisualEffects,
        "Q281939": .oscarBestFilmEditing,
        "Q277751": .oscarBestProductionDesign,
        "Q277536": .oscarBestCostumeDesign,
        "Q488645": .oscarBestSound,
        "Q179808": .palmeDor,
        "Q209459": .goldenLion,
        "Q154590": .goldenBear,
        "Q139184": .baftaBestFilm,
    ]

    private static func entityID(_ uri: String) -> String {
        uri.split(separator: "/").last.map(String.init) ?? ""
    }

    private struct Answer: Decodable {
        struct Results: Decodable { let bindings: [Binding] }
        struct Binding: Decodable {
            let assessment: Value?
            let outcome: Value?
            let award: Value?
        }
        struct Value: Decodable { let value: String }
        let results: Results
    }
}
