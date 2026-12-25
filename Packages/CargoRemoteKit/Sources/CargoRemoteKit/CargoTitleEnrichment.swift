import Foundation

/// Facts about a title that come from outside TMDB and OMDb. The resident reads and caches
/// them, and every app only draws them. Each part is absent when its source has no data.
public struct CargoTitleEnrichment: Codable, Equatable, Sendable {
    /// How the IMDb votes split over the ten scores.
    public let histogram: CargoRatingHistogram?
    /// Representation tests with a known result, from Wikidata, in display order.
    public let assessments: [CargoTitleAssessment]?

    public init(histogram: CargoRatingHistogram? = nil, assessments: [CargoTitleAssessment]? = nil) {
        self.histogram = histogram
        self.assessments = assessments
    }

    public var isEmpty: Bool { histogram == nil && (assessments ?? []).isEmpty }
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
        case makoMori
        case vitoRusso

        public var name: String {
            switch self {
            case .bechdel: "Bechdel"
            case .makoMori: "Mako Mori"
            case .vitoRusso: "Vito Russo"
            }
        }

        /// What the test asks of a film.
        public var rule: String {
            switch self {
            case .bechdel: "Two women talk to each other about something other than a man."
            case .makoMori: "A woman has her own story, and it does not exist to support a man’s."
            case .vitoRusso: "An LGBTQ character matters to the plot and is more than their identity."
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

// MARK: - Source answers

/// The IMDb GraphQL query for the votes by score, and its answer.
public enum CargoIMDbHistogramQuery {
    public static let text = """
    query Histogram($id: ID!) { title(id: $id) {
      ratingsSummary { aggregateRating }
      aggregateRatingsBreakdown { histogram { histogramValues { rating voteCount } } }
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
            let ratingsSummary: Summary?
            let aggregateRatingsBreakdown: Breakdown?
        }
        let title: Title?

        public var histogram: CargoRatingHistogram? {
            guard let values = title?.aggregateRatingsBreakdown?.histogram?.histogramValues else { return nil }
            return CargoRatingHistogram(
                pairs: values.map { (score: $0.rating, votes: $0.voteCount) },
                rating: title?.ratingsSummary?.aggregateRating
            )
        }
    }
}

/// The Wikidata query for the representation tests of one film, and its answer.
public enum CargoWikidataAssessments {
    /// An IMDb title ID is "tt" and digits. Nothing else goes into a query.
    public static func isIMDbTitleID(_ id: String) -> Bool {
        id.wholeMatch(of: /tt[0-9]{5,12}/) != nil
    }

    /// The statements "assessment" (P5021) of the film with this IMDb ID (P345), each with its
    /// "assessment outcome" (P9259).
    public static func query(imdbID: String) -> String? {
        guard isIMDbTitleID(imdbID) else { return nil }
        return """
        SELECT ?assessment ?outcome WHERE { \
        ?item wdt:P345 "\(imdbID)" ; p:P5021 ?statement . \
        ?statement ps:P5021 ?assessment ; pq:P9259 ?outcome . }
        """
    }

    public static func assessments(from data: Data) throws -> [CargoTitleAssessment] {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        return CargoTitleAssessment.resolved(answer.results.bindings.compactMap { binding in
            guard let kind = kinds[entityID(binding.assessment.value)],
                  let outcome = outcomes[entityID(binding.outcome.value)] else { return nil }
            return CargoTitleAssessment(kind: kind, outcome: outcome)
        })
    }

    private static let kinds: [String: CargoTitleAssessment.Kind] = [
        "Q4165246": .bechdel, "Q85783379": .makoMori, "Q93605402": .vitoRusso,
    ]
    private static let outcomes: [String: CargoTitleAssessment.Outcome] = [
        "Q105773168": .passes, "Q105773155": .fails,
    ]

    private static func entityID(_ uri: String) -> String {
        uri.split(separator: "/").last.map(String.init) ?? ""
    }

    private struct Answer: Decodable {
        struct Results: Decodable { let bindings: [Binding] }
        struct Binding: Decodable {
            let assessment: Value
            let outcome: Value
        }
        struct Value: Decodable { let value: String }
        let results: Results
    }
}
