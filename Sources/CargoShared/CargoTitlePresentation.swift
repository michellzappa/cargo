import CargoRemoteKit
import Foundation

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
    /// The rating chips, from `CargoTitleRatings`.
    let ratings: [CargoRating]
    let histogram: CargoRatingHistogram?
    let assessments: [CargoTitleAssessment]
    let majorAwards: [CargoTitleAward]
    let contentAdvisory: CargoContentAdvisory?
    let postCreditsScene: CargoPostCreditsScene?
    let episodeHeatmap: CargoEpisodeHeatmap?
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
        self.ratings = CargoTitleRatings.ratings(for: title)
        self.histogram = title.enrichment?.histogram
        self.assessments = title.enrichment?.assessments ?? []
        self.majorAwards = title.enrichment?.awards ?? []
        self.contentAdvisory = title.enrichment?.contentAdvisory
        self.postCreditsScene = title.enrichment?.postCreditsScene
        self.episodeHeatmap = title.enrichment?.episodeHeatmap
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
        CargoTitleRatings.compactCount(count)
    }

    static func formatSeasons(_ count: Int) -> String {
        let clamped = max(0, count)
        return clamped == 1 ? "1 season" : "\(clamped) seasons"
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
                pills.append(CargoTitleFacts.runtime(minutes: max(0, runtime)))
            }
        } else {
            if let runtime = title.runtimeMinutes, runtime > 0 {
                pills.append(CargoTitleFacts.runtime(minutes: max(0, runtime)))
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
