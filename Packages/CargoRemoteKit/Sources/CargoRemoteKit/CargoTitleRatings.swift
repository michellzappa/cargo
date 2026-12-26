import Foundation

// Ratings for a title page: one chip per source, the same on Mac, iPhone and Apple TV.
// The thresholds live here once. No surface formats or bands a rating itself.
// There is no combined "Cargo score": a mean hides the disagreement between
// critics and audiences that the separate chips show.

/// A rating source, in the order the chips show.
public enum CargoRatingSource: String, CaseIterable, Codable, Sendable {
    case imdb, rottenTomatoes, metacritic, tmdb

    /// The full name, for VoiceOver and tooltips.
    public var name: String {
        switch self {
        case .imdb: "IMDb"
        case .rottenTomatoes: "Rotten Tomatoes"
        case .metacritic: "Metacritic"
        case .tmdb: "TMDB"
        }
    }

    /// The neutral text mark on the chip. Cargo draws no brand logo.
    public var mark: String {
        switch self {
        case .imdb: "IMDb"
        case .rottenTomatoes: "RT"
        case .metacritic: "MC"
        case .tmdb: "TMDB"
        }
    }
}

/// How good a score is on its source's own scale.
public enum CargoRatingBand: String, Codable, Sendable {
    case good, mixed, poor

    /// An SF Symbol, so the band never shows by colour alone.
    public var symbol: String {
        switch self {
        case .good: "arrow.up.circle.fill"
        case .mixed: "minus.circle.fill"
        case .poor: "arrow.down.circle.fill"
        }
    }
}

/// One score from one source.
public struct CargoRating: Equatable, Identifiable, Sendable {
    public let source: CargoRatingSource
    /// The value on the source's own scale: "6.7", "92%", "71".
    public let value: String
    /// The value on a 0 to 1 scale.
    public let normalized: Double
    public let band: CargoRatingBand
    /// The vote count, when the source gives one.
    public let votes: Int?
    /// Few votes: the chip draws lighter and shows the count.
    public let isLowConfidence: Bool

    public var id: String { source.rawValue }

    /// "Fresh" or "Rotten" for Rotten Tomatoes, else "Good", "Mixed" or "Poor".
    public var bandLabel: String {
        if source == .rottenTomatoes { return band == .good ? "Fresh" : "Rotten" }
        switch band {
        case .good: return "Good"
        case .mixed: return "Mixed"
        case .poor: return "Poor"
        }
    }

    /// "322 votes", "41K votes", or nil.
    public var votesText: String? {
        votes.map { "\(CargoTitleRatings.compactCount($0)) \($0 == 1 ? "vote" : "votes")" }
    }

    /// The tooltip: "IMDb 6.7 out of 10 · Mixed · 41K votes".
    public var helpText: String {
        ["\(source.name) \(value)\(scaleSuffix)", bandLabel, votesText].compactMap { $0 }.joined(separator: " · ")
    }

    /// What VoiceOver reads: "IMDb 6.7 out of 10, 41 thousand votes".
    public var accessibilityLabel: String {
        var text = "\(source.name) \(spokenValue)"
        if let votes { text += ", \(CargoTitleRatings.spokenCount(votes)) \(votes == 1 ? "vote" : "votes")" }
        return text
    }

    private var scaleSuffix: String {
        switch source {
        case .imdb, .tmdb: " out of 10"
        case .metacritic: " out of 100"
        case .rottenTomatoes: ""
        }
    }

    private var spokenValue: String {
        switch source {
        case .rottenTomatoes: "\(value.dropLast()) percent"
        default: value + scaleSuffix
        }
    }
}

/// Turns raw scores into ordered chips.
public enum CargoTitleRatings {
    /// A score with fewer votes than this shows as low confidence.
    public static let lowConfidenceVotes = 50

    /// Chips in source order: IMDb, Rotten Tomatoes, Metacritic, TMDB. A missing or
    /// out-of-range score has no chip.
    public static func ratings(
        imdb: Double?, imdbVotes: Int? = nil, rottenTomatoes: Int?, metacritic: Int?,
        tmdb: Double?, tmdbVotes: Int?
    ) -> [CargoRating] {
        var result: [CargoRating] = []
        if let imdb, imdb > 0, imdb <= 10 {
            result.append(tenPoint(.imdb, imdb, votes: imdbVotes))
        }
        if let rottenTomatoes, (0...100).contains(rottenTomatoes) {
            result.append(CargoRating(
                source: .rottenTomatoes, value: "\(rottenTomatoes)%", normalized: Double(rottenTomatoes) / 100,
                band: rottenTomatoes >= 60 ? .good : .poor, votes: nil, isLowConfidence: false
            ))
        }
        if let metacritic, (0...100).contains(metacritic) {
            let band: CargoRatingBand = metacritic >= 61 ? .good : (metacritic >= 40 ? .mixed : .poor)
            result.append(CargoRating(
                source: .metacritic, value: "\(metacritic)", normalized: Double(metacritic) / 100,
                band: band, votes: nil, isLowConfidence: false
            ))
        }
        if let tmdb, tmdb > 0, tmdb <= 10 {
            result.append(tenPoint(.tmdb, tmdb, votes: tmdbVotes))
        }
        return result
    }

    /// The chips for a loaded title. `voteCount` is the TMDB vote count.
    public static func ratings(for title: CargoIMDbLiteTitle) -> [CargoRating] {
        ratings(
            imdb: title.imdbRating, imdbVotes: title.enrichment?.histogram?.totalVotes,
            rottenTomatoes: title.rottenTomatoes, metacritic: title.metacritic,
            tmdb: title.tmdbRating, tmdbVotes: title.voteCount
        )
    }

    /// The one chip a list row shows: the first source with a confident score, else the first.
    public static func best(_ ratings: [CargoRating]) -> CargoRating? {
        ratings.first { !$0.isLowConfidence } ?? ratings.first
    }

    /// "850", "14.2K", "41K", "1.3M".
    public static func compactCount(_ count: Int) -> String {
        let clamped = max(0, count)
        if clamped < 1_000 { return String(clamped) }
        let thousands = (Double(clamped) / 100).rounded() / 10
        if thousands < 1_000 { return trimmed(thousands) + "K" }
        return trimmed((Double(clamped) / 100_000).rounded() / 10) + "M"
    }

    /// "850", "14.2 thousand", "41 thousand", "1.3 million".
    public static func spokenCount(_ count: Int) -> String {
        let text = compactCount(count)
        if text.hasSuffix("K") { return String(text.dropLast()) + " thousand" }
        if text.hasSuffix("M") { return String(text.dropLast()) + " million" }
        return text
    }

    private static func tenPoint(_ source: CargoRatingSource, _ score: Double, votes: Int?) -> CargoRating {
        let rounded = (score * 10).rounded() / 10
        let band: CargoRatingBand = rounded >= 7 ? .good : (rounded >= 5.5 ? .mixed : .poor)
        let validVotes = votes.flatMap { $0 > 0 ? $0 : nil }
        return CargoRating(
            source: source, value: String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded),
            normalized: rounded / 10, band: band, votes: validVotes,
            isLowConfidence: validVotes.map { $0 < lowConfidenceVotes } ?? false
        )
    }

    private static func trimmed(_ value: Double) -> String {
        let text = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
