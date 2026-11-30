import CargoRemoteKit
import Foundation

/// A single critic or community score badge displayed on a title detail view.
struct CargoTitleRatingBadge: Equatable, Identifiable, Sendable {
    let id: String
    let source: String
    let value: String
    let detail: String?

    var accessibilityLabel: String {
        if let detail, !detail.isEmpty {
            return "\(source) \(value), \(detail)"
        }
        return "\(source) \(value)"
    }
}

/// A named group of cast or crew credits for a title.
struct CargoTitleCreditSection: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let members: [CargoIMDbLiteCastMember]
}

/// Platform-agnostic presentation model and formatters for `CargoIMDbLiteTitle`.
///
/// Shared by Cargo for Mac and Cargo for iPhone so title metadata, ratings,
/// credits, and watch providers render consistently across platforms.
struct CargoTitlePresentation: Equatable, Sendable {
    let tagline: String?
    let displayOriginalTitle: String?
    let factPills: [String]
    let ratings: [CargoTitleRatingBadge]
    let awards: String?
    let genreOptions: [CargoIMDbLiteGenre]
    let creditSections: [CargoTitleCreditSection]
    let streamingProviders: [CargoIMDbLiteWatchProvider]
    let rentOrBuyProviders: [CargoIMDbLiteWatchProvider]

    init(title: CargoIMDbLiteTitle) {
        self.tagline = Self.trimmedNonEmpty(title.tagline)

        let trimmedTitle = title.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let original = Self.trimmedNonEmpty(title.originalTitle),
           original.caseInsensitiveCompare(trimmedTitle) != .orderedSame {
            self.displayOriginalTitle = original
        } else {
            self.displayOriginalTitle = nil
        }

        self.factPills = Self.buildFactPills(for: title)
        self.ratings = Self.buildRatings(for: title)
        self.awards = Self.trimmedNonEmpty(title.awards)
        var genreIDs = Set<Int>()
        self.genreOptions = (title.genreOptions ?? []).filter { genreIDs.insert($0.id).inserted }
        self.creditSections = Self.buildCreditSections(for: title)

        let providers = title.watchProviders ?? []
        self.streamingProviders = providers.filter { $0.category == "stream" }

        var seenRentOrBuyIDs = Set<Int>()
        self.rentOrBuyProviders = providers.filter { provider in
            guard provider.category == "rent" || provider.category == "buy" else {
                return false
            }
            return seenRentOrBuyIDs.insert(provider.providerID).inserted
        }
    }

    static func formatVoteCount(_ count: Int) -> String {
        let clamped = max(0, count)
        if clamped < 1_000 {
            return String(clamped)
        }
        let posix = Locale(identifier: "en_US_POSIX")
        if clamped < 1_000_000 {
            let thousands = ((Double(clamped) / 1_000.0) * 10.0).rounded() / 10.0
            if thousands < 1_000.0 {
                return String(format: "%.1fK", locale: posix, thousands)
            }
        }
        let millions = ((Double(clamped) / 1_000_000.0) * 10.0).rounded() / 10.0
        return String(format: "%.1fM", locale: posix, millions)
    }

    static func formatRuntime(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let hours = clamped / 60
        let remainder = clamped % 60
        if hours == 0 {
            return "\(remainder)m"
        }
        if remainder == 0 {
            return "\(hours)h"
        }
        return "\(hours)h \(remainder)m"
    }

    static func formatSeasons(_ count: Int) -> String {
        let clamped = max(0, count)
        return clamped == 1 ? "1 season" : "\(clamped) seasons"
    }

    static func formatEpisodeCode(season: Int, episode: Int) -> String {
        String(
            format: "S%02dE%02d",
            locale: Locale(identifier: "en_US_POSIX"),
            max(0, season),
            max(0, episode)
        )
    }

    // MARK: - Helpers

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func buildFactPills(for title: CargoIMDbLiteTitle) -> [String] {
        var pills: [String] = []

        if let certification = trimmedNonEmpty(title.certification) {
            pills.append(certification)
        }
        if let year = title.year, year > 0 {
            pills.append(String(year))
        }

        let isTV = title.mediaType.caseInsensitiveCompare("tv") == .orderedSame
        if isTV {
            if let seasons = title.seasons, seasons > 0 {
                pills.append(formatSeasons(seasons))
            } else if let runtime = title.runtimeMinutes, runtime > 0 {
                pills.append(formatRuntime(runtime))
            }
        } else {
            if let runtime = title.runtimeMinutes, runtime > 0 {
                pills.append(formatRuntime(runtime))
            } else if let seasons = title.seasons, seasons > 0 {
                pills.append(formatSeasons(seasons))
            }
        }

        if let status = trimmedNonEmpty(title.status) {
            pills.append(status)
        }

        let language = trimmedNonEmpty(title.originalLanguage)?.uppercased()
        let countries = (title.originCountries ?? [])
            .compactMap(trimmedNonEmpty)
            .map { $0.uppercased() }
        let countryText = countries.isEmpty ? nil : countries.joined(separator: ", ")
        let originPill = [language, countryText]
            .compactMap { $0 }
            .joined(separator: " · ")
        if !originPill.isEmpty {
            pills.append(originPill)
        }

        return pills
    }

    private static func buildRatings(for title: CargoIMDbLiteTitle) -> [CargoTitleRatingBadge] {
        let posix = Locale(identifier: "en_US_POSIX")
        var badges: [CargoTitleRatingBadge] = []

        if let tmdbRating = title.tmdbRating, tmdbRating > 0 {
            let detail: String?
            if let voteCount = title.voteCount, voteCount > 0 {
                let countText = formatVoteCount(voteCount)
                detail = voteCount == 1 ? "\(countText) vote" : "\(countText) votes"
            } else {
                detail = nil
            }
            badges.append(
                CargoTitleRatingBadge(
                    id: "tmdb",
                    source: "TMDB",
                    value: String(format: "%.1f", locale: posix, tmdbRating),
                    detail: detail
                )
            )
        }

        if let imdbRating = title.imdbRating, imdbRating > 0 {
            badges.append(
                CargoTitleRatingBadge(
                    id: "imdb",
                    source: "IMDb",
                    value: String(format: "%.1f", locale: posix, imdbRating),
                    detail: nil
                )
            )
        }

        if let rottenTomatoes = title.rottenTomatoes, rottenTomatoes >= 0 {
            badges.append(
                CargoTitleRatingBadge(
                    id: "rotten-tomatoes",
                    source: "Rotten Tomatoes",
                    value: "\(rottenTomatoes)%",
                    detail: nil
                )
            )
        }

        if let metacritic = title.metacritic, metacritic >= 0 {
            badges.append(
                CargoTitleRatingBadge(
                    id: "metacritic",
                    source: "Metacritic",
                    value: "\(metacritic)/100",
                    detail: nil
                )
            )
        }

        return badges
    }

    private static func buildCreditSections(for title: CargoIMDbLiteTitle) -> [CargoTitleCreditSection] {
        var sections: [CargoTitleCreditSection] = []

        if !title.cast.isEmpty {
            sections.append(
                CargoTitleCreditSection(
                    id: "cast",
                    title: "Cast",
                    members: title.cast
                )
            )
        }

        if let directors = title.directorOrCreatorCredits, !directors.isEmpty {
            sections.append(
                CargoTitleCreditSection(
                    id: "director-or-creator",
                    title: "Director / Creator",
                    members: directors
                )
            )
        }

        if let crew = title.crew, !crew.isEmpty {
            sections.append(
                CargoTitleCreditSection(
                    id: "crew",
                    title: "Crew",
                    members: crew
                )
            )
        }

        return sections
    }
}
