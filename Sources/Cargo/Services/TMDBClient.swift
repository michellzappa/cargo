import AppKit
import CryptoKit
import CargoRemoteKit
import Foundation

/// The bits of TMDB Cargo uses: resolve an IMDb id, search a title, and read
/// how many episodes a season has. Free v3 API key,
/// so titles and years line up with the Apple TV.
struct TMDBMetadata: Codable, Sendable, Equatable {
    enum MediaType: String, Codable, Sendable { case movie, tv }
    let tmdbID: Int
    let mediaType: MediaType
    var title: String
    var year: Int?
    var posterPath: String?
    var overview: String?
    var voteAverage: Double?
    var voteCount: Int?
    var imdbID: String?
    /// Season number → episode count, for shows.
    var episodeCounts: [Int: Int]
    /// TMDB's lifecycle label, such as "Returning Series" or "Ended".
    var showStatus: String? = nil
    /// The next episode TMDB has scheduled, when one is known.
    var nextEpisodeToAir: TMDBEpisodeSchedule? = nil
    /// The latest episode that has aired, used when no next episode is scheduled.
    var lastEpisodeToAir: TMDBEpisodeSchedule? = nil
    /// TMDB genre IDs. Nil on copies saved before Cargo read them.
    var genreIDs: [Int]? = nil
    /// ISO 639-1 original language code from TMDB (e.g. "en", "ja"). Nil on older cached copies.
    var originalLanguage: String? = nil
    /// The episodes of the season of `nextEpisodeToAir`, from that episode on, for a followed series. The schedule
    /// refresh fills it; the Following calendar and the calendar feed read it. Nil when nothing is scheduled.
    var upcomingEpisodes: [TMDBEpisodeSchedule]? = nil
    var fetchedAt: Date

    var posterURL: URL? { posterPath.map { URL(string: "https://image.tmdb.org/t/p/w185\($0)")! } }
    var largePosterURL: URL? { posterPath.map { URL(string: "https://image.tmdb.org/t/p/w500\($0)")! } }
    var pageURL: URL { URL(string: "https://www.themoviedb.org/\(mediaType.rawValue)/\(tmdbID)")! }
    var isStale: Bool { Date().timeIntervalSince(fetchedAt) > 7 * 86_400 }
}

struct TMDBEpisodeSchedule: Codable, Sendable, Equatable {
    let seasonNumber: Int?
    let episodeNumber: Int?
    let name: String?
    /// TMDB returns calendar dates in YYYY-MM-DD form.
    let airDate: String?

    private enum CodingKeys: String, CodingKey {
        case seasonNumber = "season_number"
        case episodeNumber = "episode_number"
        case name
        case airDate = "air_date"
    }
}

enum CargoIMDbLiteTitleKey: Equatable, Sendable {
    case imdb(String)
    case tmdb(TMDBMetadata.MediaType, Int)

    init?(_ value: String) {
        guard let key = CargoIMDbLiteKey.normalized(value) else { return nil }
        if key.hasPrefix("tt") {
            self = .imdb(key)
            return
        }
        let parts = key.split(separator: ":")
        guard let type = TMDBMetadata.MediaType(rawValue: String(parts[1])),
              let id = Int(parts[2]) else { return nil }
        self = .tmdb(type, id)
    }
}

struct TMDBClient: Sendable {
    enum ClientError: LocalizedError {
        case missingKey, requestFailed(String), notFound
        var errorDescription: String? {
            switch self {
            case .missingKey: "No TMDB API key. Add one in Settings → Library."
            case .requestFailed(let message): "TMDB: \(message)"
            case .notFound: "TMDB has no match."
            }
        }
    }

    let apiKey: String
    private let session: URLSession
    private let base = URL(string: "https://api.themoviedb.org/3/")!

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    func find(imdbID: String) async throws -> TMDBMetadata {
        let envelope: FindEnvelope = try await get("find/\(imdbID)", ["external_source": "imdb_id"])
        if let movie = envelope.movieResults.first { return try await metadata(for: movie, type: .movie) }
        if let show = envelope.tvResults.first { return try await metadata(for: show, type: .tv) }
        throw ClientError.notFound
    }

    func imdbLiteTitle(for key: CargoIMDbLiteTitleKey) async throws -> IMDbLiteDetails {
        let type: TMDBMetadata.MediaType
        let id: Int
        let requestedIMDbID: String?
        switch key {
        case .imdb(let imdbID):
            let matches: FindEnvelope = try await get("find/\(imdbID)", ["external_source": "imdb_id"])
            if let movie = matches.movieResults.first {
                (type, id) = (.movie, movie.id)
            } else if let show = matches.tvResults.first {
                (type, id) = (.tv, show.id)
            } else {
                throw ClientError.notFound
            }
            requestedIMDbID = imdbID
        case .tmdb(let mediaType, let tmdbID):
            (type, id) = (mediaType, tmdbID)
            requestedIMDbID = nil
        }
        var details: IMDbLiteDetails = try await get(
            "\(type.rawValue)/\(id)",
            ["append_to_response": type == .tv
                ? "aggregate_credits,external_ids,content_ratings,videos,watch/providers,recommendations,images,keywords"
                : "credits,external_ids,release_dates,videos,watch/providers,recommendations,images,keywords",
             "include_image_language": CargoTitleLogo.imageLanguages()]
        )
        guard id == details.id, details.title != nil || details.name != nil else {
            throw ClientError.notFound
        }
        details.type = type
        if let candidate = details.externalIDs?.imdbID ?? details.movieIMDbID,
           case .imdb(let imdbID) = CargoIMDbLiteTitleKey(candidate) {
            guard requestedIMDbID == nil || requestedIMDbID == imdbID else { throw ClientError.notFound }
            details.imdbID = imdbID
        } else {
            details.imdbID = requestedIMDbID
        }
        return details
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        guard tmdbID > 0, season > 0 else { throw ClientError.notFound }
        let record: IMDbLiteSeasonRecord = try await get("tv/\(tmdbID)/season/\(season)", [:])
        let resolvedSeason = record.seasonNumber ?? season
        let today = Date()
        let episodes = (record.episodes ?? [])
            .sorted { $0.episodeNumber < $1.episodeNumber }
            .map { episode in
                let epSeason = episode.seasonNumber ?? resolvedSeason
                let airDate = IMDbLiteDetails.nonEmpty(episode.airDate)
                return CargoIMDbLiteEpisode(
                    seasonNumber: epSeason,
                    episodeNumber: episode.episodeNumber,
                    title: IMDbLiteDetails.nonEmpty(episode.name) ?? "Episode \(episode.episodeNumber)",
                    overview: IMDbLiteDetails.nonEmpty(episode.overview),
                    airDate: airDate,
                    runtimeMinutes: episode.runtime,
                    stillURL: IMDbLiteDetails.nonEmpty(episode.stillPath).map { "https://image.tmdb.org/t/p/w300\($0)" },
                    tmdbRating: episode.voteAverage,
                    libraryItemID: nil,
                    ledgerState: nil,
                    isAired: Self.isEpisodeAired(airDate, today: today)
                )
            }
        return CargoIMDbLiteSeason(
            tmdbID: tmdbID,
            seasonNumber: resolvedSeason,
            name: IMDbLiteDetails.nonEmpty(record.name) ?? "Season \(resolvedSeason)",
            overview: IMDbLiteDetails.nonEmpty(record.overview),
            airDate: IMDbLiteDetails.nonEmpty(record.airDate),
            posterURL: IMDbLiteDetails.nonEmpty(record.posterPath).map { "https://image.tmdb.org/t/p/w500\($0)" },
            episodes: episodes
        )
    }

    private struct IMDbLiteSeasonRecord: Decodable {
        let seasonNumber: Int?
        let name: String?
        let overview: String?
        let airDate: String?
        let posterPath: String?
        let episodes: [EpisodeRecord]?

        enum CodingKeys: String, CodingKey {
            case name, overview, episodes
            case seasonNumber = "season_number"
            case airDate = "air_date"
            case posterPath = "poster_path"
        }

        struct EpisodeRecord: Decodable {
            let episodeNumber: Int
            let seasonNumber: Int?
            let name: String?
            let overview: String?
            let airDate: String?
            let runtime: Int?
            let stillPath: String?
            let voteAverage: Double?

            enum CodingKeys: String, CodingKey {
                case name, overview, runtime
                case episodeNumber = "episode_number"
                case seasonNumber = "season_number"
                case airDate = "air_date"
                case stillPath = "still_path"
                case voteAverage = "vote_average"
            }
        }
    }

    static func isEpisodeAired(_ airDate: String?, today: Date) -> Bool {
        guard let airDate, let parsedDate = airDateFormatter.date(from: airDate) else { return false }
        return parsedDate <= today
    }

    private static let airDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest) async throws -> CargoIMDbLiteSearchPage {
        if let id = request.genreID ?? request.companyID {
            let filter = request.genreID == nil ? "with_companies" : "with_genres"
            let filters = [filter: String(id), "page": String(request.page), "include_adult": "false"]
            if request.mediaType == .all {
                async let movie: IMDbLiteSearchEnvelope = get("discover/movie", filters)
                async let tv: IMDbLiteSearchEnvelope = get("discover/tv", filters)
                let (movies, shows) = try await (movie, tv)
                let movieHits = movies.hits(as: .movie)
                let tvHits = shows.hits(as: .tv)
                // Alternate the provider's ranking so one media type cannot bury the other.
                var results: [CargoIMDbLiteSearchHit] = []
                for index in 0..<max(movieHits.count, tvHits.count) {
                    if movieHits.indices.contains(index) { results.append(movieHits[index]) }
                    if tvHits.indices.contains(index) { results.append(tvHits[index]) }
                }
                return CargoIMDbLiteSearchPage(
                    results: results,
                    nextPage: Self.nextIMDbLitePage(after: request.page, total: max(movies.totalPages, shows.totalPages))
                )
            }
            let envelope: IMDbLiteSearchEnvelope = try await get("discover/\(request.mediaType.rawValue)", filters)
            return envelope.page(as: request.mediaType, number: request.page)
        }

        if let key = Self.imdbLiteKey(fromSearch: request.query) {
            return try await imdbLiteSearch(key: key, request: request)
        }
        let path = request.mediaType == .all ? "search/multi" : "search/\(request.mediaType.rawValue)"
        let envelope: IMDbLiteSearchEnvelope = try await get(path, [
            "query": request.query, "page": String(request.page), "include_adult": "false"
        ])
        return envelope.page(as: request.mediaType, number: request.page)
    }

    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        async let movie: IMDbLiteGenreEnvelope = get("genre/movie/list", ["language": "en"])
        async let tv: IMDbLiteGenreEnvelope = get("genre/tv/list", ["language": "en"])
        let (movies, shows) = try await (movie, tv)
        var genres: [Int: CargoIMDbLiteGenre] = [:]
        for (type, envelope) in [(CargoIMDbLiteMediaType.movie, movies), (.tv, shows)] {
            for genre in envelope.genres where genre.id > 0 && !genre.name.isEmpty {
                let existing = genres[genre.id]
                var types = existing?.mediaTypes ?? []
                if !types.contains(type) { types.append(type) }
                genres[genre.id] = CargoIMDbLiteGenre(id: genre.id, name: genre.name, mediaTypes: types)
            }
        }
        return genres.values.sorted {
            $0.name == $1.name ? $0.id < $1.id : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private struct IMDbLiteGenreEnvelope: Decodable {
        struct Genre: Decodable {
            let id: Int
            let name: String
        }

        let genres: [Genre]
    }

    /// The Recent window: the last 90 days (or `days`) up to `now`, as UTC `yyyy-MM-dd` dates.
    static func recentWindow(now: Date = Date(), days: Int = 90) -> (start: String, end: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return (formatter.string(from: calendar.date(byAdding: .day, value: -days, to: now) ?? now), formatter.string(from: now))
    }

    /// The TMDB watch region: the resident's region, else US.
    static var watchRegion: String { Locale.current.region?.identifier ?? "US" }

    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest, now: Date = Date()) async throws -> CargoIMDbLiteSearchPage {
        let (start, end) = Self.recentWindow(now: now)
        let dateField = request.mediaType == .movie ? "primary_release_date" : "first_air_date"
        let envelope: IMDbLiteSearchEnvelope = try await get("discover/\(request.mediaType.rawValue)", [
            "\(dateField).gte": start, "\(dateField).lte": end, "sort_by": "\(dateField).desc",
            "page": String(request.page), "include_adult": "false"
        ])
        let datedResults = envelope.results.compactMap { result -> (date: String, hit: CargoIMDbLiteSearchHit)? in
            let date = request.mediaType == .movie ? result.releaseDate : result.firstAirDate
            guard let date, (start...end).contains(date), let hit = result.searchHit(as: request.mediaType) else {
                return nil
            }
            return (date, hit)
        }
        return CargoIMDbLiteSearchPage(
            results: datedResults.sorted { $0.date > $1.date }.map(\.hit),
            nextPage: Self.nextIMDbLitePage(after: request.page, total: envelope.totalPages)
        )
    }

    func imdbLiteTrending(page: Int) async throws -> CargoIMDbLiteSearchPage {
        let envelope: IMDbLiteSearchEnvelope = try await get("trending/movie/week", ["page": String(page)])
        return envelope.page(as: .movie, number: page)
    }

    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage {
        let envelope: IMDbLitePeopleEnvelope = try await get("search/person", [
            "query": query, "page": String(page), "include_adult": "false"
        ])
        return CargoIMDbLitePeoplePage(
            results: envelope.results.compactMap(\.summary),
            nextPage: Self.nextIMDbLitePage(after: page, total: envelope.totalPages)
        )
    }

    func imdbLitePerson(id: Int) async throws -> CargoIMDbLitePerson {
        let person: IMDbLitePersonRecord = try await get("person/\(id)", ["append_to_response": "combined_credits"])
        guard person.id == id, let summary = person.summary else { throw ClientError.notFound }
        guard let combined = person.combinedCredits else { throw ClientError.requestFailed("Credits unavailable") }
        var credits: [String: IMDbLiteFilmographyEntry] = [:]
        for result in combined.cast ?? [] {
            guard let title = result.filmographyTitle else { continue }
            var entry = credits[title.id] ?? IMDbLiteFilmographyEntry(title: title)
            entry.isActing = true
            entry.addActingRole(result.character)
            credits[title.id] = entry
        }
        for result in combined.crew ?? [] {
            guard let title = result.filmographyTitle else { continue }
            var entry = credits[title.id] ?? IMDbLiteFilmographyEntry(title: title)
            entry.isCrew = true
            entry.addCrewJob(result.job)
            credits[title.id] = entry
        }
        let filmography = credits.values.sorted { left, right in
            if left.title.year != right.title.year { return (left.title.year ?? 0) > (right.title.year ?? 0) }
            let nameOrder = left.title.title.localizedStandardCompare(right.title.title)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return left.title.id < right.title.id
        }
        return CargoIMDbLitePerson(
            id: summary.id, name: summary.name, profileURL: summary.profileURL,
            biography: person.biography, credits: filmography.map(\.remoteCredit)
        )
    }

    private struct IMDbLiteFilmographyEntry {
        let title: CargoIMDbLiteSearchHit
        var isActing = false
        var isCrew = false
        var actingRoles: [String] = []
        var crewJobs: [String] = []

        mutating func addActingRole(_ role: String?) {
            guard let role = role?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !role.isEmpty, !actingRoles.contains(role) else { return }
            actingRoles.append(role)
        }

        mutating func addCrewJob(_ job: String?) {
            guard let job = job?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !job.isEmpty, !crewJobs.contains(job) else { return }
            crewJobs.append(job)
        }

        var remoteCredit: CargoIMDbLitePersonCredit {
            CargoIMDbLitePersonCredit(
                title: title, actingRoles: actingRoles, crewJobs: crewJobs, isActing: isActing, isCrew: isCrew
            )
        }
    }

    private struct IMDbLitePeopleEnvelope: Decodable {
        let results: [IMDbLitePersonRecord]
        let totalPages: Int

        enum CodingKeys: String, CodingKey {
            case results
            case totalPages = "total_pages"
        }
    }

    private struct IMDbLitePersonRecord: Decodable {
        let id: Int
        let name: String
        let profilePath: String?
        let biography: String?
        let knownForDepartment: String?
        let adult: Bool?
        let combinedCredits: CombinedCredits?

        enum CodingKeys: String, CodingKey {
            case id, name, biography, adult
            case profilePath = "profile_path"
            case knownForDepartment = "known_for_department"
            case combinedCredits = "combined_credits"
        }

        struct CombinedCredits: Decodable {
            let cast: [Result]?
            let crew: [Result]?
        }

        var summary: CargoIMDbLitePersonSummary? {
            guard id > 0, adult != true, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return CargoIMDbLitePersonSummary(
                id: id, name: name, profileURL: profilePath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                knownForDepartment: knownForDepartment
            )
        }
    }

    static func imdbLiteKey(fromSearch query: String) -> CargoIMDbLiteTitleKey? {
        if let key = CargoIMDbLiteTitleKey(query) { return key }
        // A TMDB link (`themoviedb.org/movie/603-the-matrix`) finds that one title.
        if case .tmdb(let type, let id) = CargoFixMatch.reference(query),
           let mediaType = TMDBMetadata.MediaType(rawValue: type.rawValue) {
            return .tmdb(mediaType, id)
        }
        guard let url = URLComponents(string: query), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              ["imdb.com", "www.imdb.com", "m.imdb.com"].contains(url.host?.lowercased() ?? "") else { return nil }
        let segments = url.path.split(separator: "/")
        guard segments.count >= 2, segments[0] == "title",
              let key = CargoIMDbLiteTitleKey(String(segments[1])), case .imdb = key else { return nil }
        return key
    }

    private func imdbLiteSearch(
        key: CargoIMDbLiteTitleKey,
        request: CargoIMDbLiteSearchRequest
    ) async throws -> CargoIMDbLiteSearchPage {
        let emptyPage = CargoIMDbLiteSearchPage(results: [], nextPage: nil)
        guard request.page == 1 else { return emptyPage }
        let hits: [CargoIMDbLiteSearchHit]
        switch key {
        case .imdb(let id):
            let envelope: FindEnvelope = try await get("find/\(id)", ["external_source": "imdb_id"])
            hits = envelope.movieResults.compactMap { $0.searchHit(as: .movie, imdbID: id) }
                + envelope.tvResults.compactMap { $0.searchHit(as: .tv, imdbID: id) }
        case .tmdb:
            do {
                let details = try await imdbLiteTitle(for: key)
                hits = [details.searchHit]
            } catch ClientError.notFound {
                return emptyPage
            }
        }
        return CargoIMDbLiteSearchPage(
            results: hits.filter { request.mediaType == .all || request.mediaType == $0.mediaType },
            nextPage: nil
        )
    }

    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        let envelope: IMDbLiteCompanyEnvelope = try await get("search/company", ["query": query])
        var seen = Set<Int>()
        return envelope.results.compactMap(\.remoteCompany).filter { seen.insert($0.id).inserted }
    }

    static func nextIMDbLitePage(after page: Int, total: Int) -> Int? {
        page < min(500, total) ? page + 1 : nil
    }

    private struct IMDbLiteCompanyEnvelope: Decodable {
        let results: [IMDbLiteCompany]
    }

    struct IMDbLiteCompany: Decodable, Sendable {
        let id: Int
        let name: String
        let logoPath: String?
        let originCountry: String?

        enum CodingKeys: String, CodingKey {
            case id, name
            case logoPath = "logo_path"
            case originCountry = "origin_country"
        }

        var remoteCompany: CargoIMDbLiteCompany? {
            guard id > 0, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return CargoIMDbLiteCompany(
                id: id, name: name, logoURL: logoPath.map { "https://image.tmdb.org/t/p/w185\($0)" },
                originCountry: originCountry
            )
        }
    }

    struct IMDbLiteSearchEnvelope: Decodable, Sendable {
        let results: [Result]
        let totalPages: Int

        enum CodingKeys: String, CodingKey {
            case results
            case totalPages = "total_pages"
        }

        func hits(as mediaType: CargoIMDbLiteMediaType) -> [CargoIMDbLiteSearchHit] {
            results.compactMap { result in
                guard let type = mediaType == .all
                        ? result.mediaType.flatMap(CargoIMDbLiteMediaType.init(rawValue:))
                        : mediaType else { return nil }
                return result.searchHit(as: type)
            }
        }

        func page(as type: CargoIMDbLiteMediaType, number: Int) -> CargoIMDbLiteSearchPage {
            CargoIMDbLiteSearchPage(
                results: hits(as: type),
                nextPage: TMDBClient.nextIMDbLitePage(after: number, total: totalPages)
            )
        }
    }

    struct IMDbLiteDetails: Decodable, Sendable {
        let id: Int
        let title: String?
        let name: String?
        let overview: String?
        let tagline: String?
        let status: String?
        let runtime: Int?
        let episodeRunTime: [Int]?
        let numberOfSeasons: Int?
        let releaseDate: String?
        let firstAirDate: String?
        let originalTitle: String?
        let originalName: String?
        let originalLanguage: String?
        let originCountry: [String]?
        let posterPath: String?
        let backdropPath: String?
        let voteAverage: Double?
        let voteCount: Int?
        let externalIDs: ExternalIDs?
        let movieIMDbID: String?
        let credits: Credits?
        let aggregateCredits: Credits?
        let createdBy: [Credit]?
        let productionCompanies: [IMDbLiteCompany]?
        let genres: [Genre]?
        let networks: [NamedItem]?
        let seasons: [SeasonItem]?
        let nextEpisodeToAir: EpisodeStubItem?
        let lastEpisodeToAir: EpisodeStubItem?
        let releaseDates: ReleaseDatesEnvelope?
        let contentRatings: ContentRatingsEnvelope?
        let videos: VideosEnvelope?
        let watchProviders: WatchProvidersEnvelope?
        let recommendations: IMDbLiteSearchEnvelope?
        let images: ImagesEnvelope?
        let keywords: KeywordEnvelope?
        var type: TMDBMetadata.MediaType = .movie
        var imdbID: String?

        enum CodingKeys: String, CodingKey {
            case id, title, name, overview, tagline, status, runtime, credits, genres, networks, seasons, videos, recommendations, images, keywords
            case episodeRunTime = "episode_run_time"
            case numberOfSeasons = "number_of_seasons"
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
            case originalTitle = "original_title"
            case originalName = "original_name"
            case originalLanguage = "original_language"
            case originCountry = "origin_country"
            case posterPath = "poster_path"
            case backdropPath = "backdrop_path"
            case voteAverage = "vote_average"
            case voteCount = "vote_count"
            case externalIDs = "external_ids"
            case movieIMDbID = "imdb_id"
            case createdBy = "created_by"
            case productionCompanies = "production_companies"
            case aggregateCredits = "aggregate_credits"
            case nextEpisodeToAir = "next_episode_to_air"
            case lastEpisodeToAir = "last_episode_to_air"
            case releaseDates = "release_dates"
            case contentRatings = "content_ratings"
            case watchProviders = "watch/providers"
        }

        struct Genre: Decodable, Sendable {
            let id: Int?
            let name: String
        }
        struct NamedItem: Decodable, Sendable { let name: String }

        struct SeasonItem: Decodable, Sendable {
            let seasonNumber: Int
            let name: String?
            let episodeCount: Int?
            let airDate: String?
            let posterPath: String?
            let overview: String?

            enum CodingKeys: String, CodingKey {
                case name, overview
                case seasonNumber = "season_number"
                case episodeCount = "episode_count"
                case airDate = "air_date"
                case posterPath = "poster_path"
            }

            var remoteSummary: CargoIMDbLiteSeasonSummary {
                CargoIMDbLiteSeasonSummary(
                    seasonNumber: seasonNumber,
                    name: IMDbLiteDetails.nonEmpty(name) ?? "Season \(seasonNumber)",
                    episodeCount: episodeCount ?? 0,
                    airDate: IMDbLiteDetails.nonEmpty(airDate),
                    posterURL: IMDbLiteDetails.nonEmpty(posterPath).map { "https://image.tmdb.org/t/p/w500\($0)" },
                    overview: IMDbLiteDetails.nonEmpty(overview)
                )
            }
        }

        struct EpisodeStubItem: Decodable, Sendable {
            let seasonNumber: Int?
            let episodeNumber: Int?
            let name: String?
            let airDate: String?

            enum CodingKeys: String, CodingKey {
                case name
                case seasonNumber = "season_number"
                case episodeNumber = "episode_number"
                case airDate = "air_date"
            }

            var remoteStub: CargoIMDbLiteEpisodeStub? {
                guard let seasonNumber, seasonNumber > 0,
                      let episodeNumber, episodeNumber > 0 else { return nil }
                return CargoIMDbLiteEpisodeStub(
                    seasonNumber: seasonNumber,
                    episodeNumber: episodeNumber,
                    name: IMDbLiteDetails.nonEmpty(name),
                    airDate: IMDbLiteDetails.nonEmpty(airDate)
                )
            }
        }

        struct ReleaseDatesEnvelope: Decodable, Sendable {
            let results: [Region]?

            struct Region: Decodable, Sendable {
                let iso3166_1: String?
                let releaseDates: [Entry]?

                enum CodingKeys: String, CodingKey {
                    case iso3166_1 = "iso_3166_1"
                    case releaseDates = "release_dates"
                }
            }

            struct Entry: Decodable, Sendable {
                let certification: String?
            }
        }

        struct ContentRatingsEnvelope: Decodable, Sendable {
            let results: [Entry]?

            struct Entry: Decodable, Sendable {
                let iso3166_1: String?
                let rating: String?

                enum CodingKeys: String, CodingKey {
                    case iso3166_1 = "iso_3166_1"
                    case rating
                }
            }
        }

        /// `append_to_response=images`: only the logos are read (cargo#499).
        struct ImagesEnvelope: Decodable, Sendable {
            let logos: [Logo]?

            struct Logo: Decodable, Sendable {
                let filePath: String?
                let iso639_1: String?
                let voteAverage: Double?
                let width: Int?

                enum CodingKeys: String, CodingKey {
                    case width
                    case filePath = "file_path"
                    case iso639_1 = "iso_639_1"
                    case voteAverage = "vote_average"
                }
            }

            var logoURL: String? {
                CargoTitleLogo.pick((logos ?? []).compactMap { logo in
                    logo.filePath.map {
                        CargoTitleLogo.Candidate(filePath: $0, language: logo.iso639_1, voteAverage: logo.voteAverage, width: logo.width)
                    }
                })
            }
        }

        struct VideosEnvelope: Decodable, Sendable {
            let results: [Video]?

            struct Video: Decodable, Sendable {
                let key: String?
                let site: String?
                let type: String?
                let official: Bool?
            }
        }

        struct WatchProvidersEnvelope: Decodable, Sendable {
            let results: [String: Region]?

            struct Region: Decodable, Sendable {
                let flatrate: [Provider]?
                let rent: [Provider]?
                let buy: [Provider]?
            }

            struct Provider: Decodable, Sendable {
                let providerID: Int
                let providerName: String
                let logoPath: String?

                enum CodingKeys: String, CodingKey {
                    case providerID = "provider_id"
                    case providerName = "provider_name"
                    case logoPath = "logo_path"
                }
            }
        }

        struct Credits: Decodable, Sendable {
            let cast: [Credit]?
            let crew: [Credit]?
        }

        struct Credit: Decodable, Sendable {
            let id: Int
            let name: String
            let character: String?
            let job: String?
            let profilePath: String?
            let roles: [Role]?
            let jobs: [CrewJob]?

            enum CodingKeys: String, CodingKey {
                case id, name, character, job, roles, jobs
                case profilePath = "profile_path"
            }

            struct Role: Decodable, Sendable { let character: String? }
            struct CrewJob: Decodable, Sendable { let job: String? }

            var characters: [String] {
                ([character] + (roles ?? []).map(\.character)).compactMap(IMDbLiteDetails.nonEmpty)
            }

            var crewJobs: [String] {
                ([job] + (jobs ?? []).map(\.job)).compactMap(IMDbLiteDetails.nonEmpty)
            }
        }

        var searchHit: CargoIMDbLiteSearchHit {
            CargoIMDbLiteSearchHit(
                tmdbID: id, imdbID: imdbID, mediaType: type == .movie ? .movie : .tv,
                title: title ?? name ?? "", year: (releaseDate ?? firstAirDate).flatMap { Int($0.prefix(4)) },
                overview: overview, posterURL: posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                tmdbRating: voteAverage, libraryItemID: nil, isWatchlisted: false
            )
        }

        func remoteTitle(imdbRating: Double?) -> CargoIMDbLiteTitle {
            let ratings = imdbRating.map {
                OMDBRatings(imdbRating: $0, rottenTomatoes: nil, metacritic: nil, awards: nil)
            }
            return remoteTitle(ratings: ratings)
        }

        func remoteTitle(
            ratings: OMDBRatings?,
            recommendations overrideRecommendations: [CargoIMDbLiteSearchHit]? = nil,
            enrichment: CargoTitleEnrichment? = nil
        ) -> CargoIMDbLiteTitle {
            let cast = Self.remoteCredits(aggregateCredits?.cast ?? credits?.cast ?? [])
            let creators = type == .tv ? createdBy ?? [] : credits?.crew?.filter { $0.job == "Director" } ?? []
            let imdbURL = imdbID.map { "https://www.imdb.com/title/\($0)" }
            let rawCrew = (aggregateCredits?.crew ?? credits?.crew ?? []).filter { credit in
                credit.crewJobs.contains { Self.keyCrewJobs.contains($0) }
            }
            let crewMembers = Self.remoteCredits(rawCrew) { credit in
                credit.crewJobs.filter { Self.keyCrewJobs.contains($0) }
            }
            let originCountries = originCountry?.compactMap(Self.nonEmpty)
            let networkNames = networks?.compactMap { Self.nonEmpty($0.name) }
            let recommendationHits = overrideRecommendations
                ?? recommendations.map { Array($0.hits(as: type == .movie ? .movie : .tv).prefix(12)) }
            return CargoIMDbLiteTitle(
                tmdbID: id,
                imdbID: imdbID,
                mediaType: type.rawValue,
                title: title ?? name ?? "",
                year: (releaseDate ?? firstAirDate).flatMap { Int($0.prefix(4)) },
                overview: overview,
                posterURL: posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                runtimeMinutes: runtime ?? episodeRunTime?.first,
                seasons: numberOfSeasons,
                tmdbRating: voteAverage,
                imdbRating: ratings?.imdbRating ?? enrichment?.histogram?.rating,
                cast: cast,
                directorOrCreator: creators.map(\.name),
                triviaURL: imdbURL.flatMap { URL(string: "\($0)/trivia/") },
                connectionsURL: imdbURL.flatMap { URL(string: "\($0)/movieconnections/") },
                productionCompanies: productionCompanies?.compactMap(\.remoteCompany),
                genres: genres?.map(\.name),
                genreOptions: genres?.compactMap { genre in
                    guard let id = genre.id, id > 0, let mediaType = CargoIMDbLiteMediaType(rawValue: type.rawValue) else {
                        return nil
                    }
                    return CargoIMDbLiteGenre(id: id, name: genre.name, mediaTypes: [mediaType])
                },
                directorOrCreatorCredits: Self.remoteCredits(creators),
                tagline: Self.nonEmpty(tagline),
                backdropURL: Self.nonEmpty(backdropPath).map { "https://image.tmdb.org/t/p/w1280\($0)" },
                status: Self.nonEmpty(status),
                releaseDate: Self.nonEmpty(releaseDate) ?? Self.nonEmpty(firstAirDate),
                originalTitle: Self.nonEmpty(originalTitle) ?? Self.nonEmpty(originalName),
                originalLanguage: Self.nonEmpty(originalLanguage),
                originCountries: originCountries?.isEmpty == false ? originCountries : nil,
                certification: extractedCertification,
                voteCount: voteCount,
                rottenTomatoes: ratings?.rottenTomatoes,
                metacritic: ratings?.metacritic,
                awards: ratings?.awards,
                networks: networkNames?.isEmpty == false ? networkNames : nil,
                crew: crewMembers.isEmpty ? nil : crewMembers,
                trailerURL: extractedTrailerURL,
                watchProviders: extractedWatchProviders,
                recommendations: recommendationHits?.isEmpty == false ? recommendationHits : nil,
                seasonSummaries: extractedSeasonSummaries,
                nextEpisodeToAir: type == .tv ? nextEpisodeToAir?.remoteStub : nil,
                lastEpisodeToAir: type == .tv ? lastEpisodeToAir?.remoteStub : nil,
                logoURL: images?.logoURL,
                enrichment: mergedEnrichment(enrichment)
            )
        }

        private func mergedEnrichment(_ base: CargoTitleEnrichment?) -> CargoTitleEnrichment? {
            let keywordNames = (keywords?.keywords ?? keywords?.results ?? []).map(\.name)
            let postCredits = CargoPostCreditsScene.from(keywords: keywordNames)
            guard postCredits != nil else { return base }
            let merged = CargoTitleEnrichment(
                histogram: base?.histogram,
                assessments: base?.assessments,
                awards: base?.awards,
                episodeHeatmap: base?.episodeHeatmap,
                contentAdvisory: base?.contentAdvisory,
                postCreditsScene: postCredits
            )
            return merged.isEmpty ? nil : merged
        }

        private var extractedCertification: String? {
            if type == .movie {
                let regions = releaseDates?.results ?? []
                let usCert = regions
                    .first { $0.iso3166_1?.caseInsensitiveCompare("US") == .orderedSame }?
                    .releaseDates?
                    .compactMap { Self.nonEmpty($0.certification) }
                    .first
                return usCert ?? regions
                    .flatMap { $0.releaseDates ?? [] }
                    .compactMap { Self.nonEmpty($0.certification) }
                    .first
            }
            let ratings = contentRatings?.results ?? []
            let usRating = ratings
                .first {
                    $0.iso3166_1?.caseInsensitiveCompare("US") == .orderedSame
                        && Self.nonEmpty($0.rating) != nil
                }
                .flatMap { Self.nonEmpty($0.rating) }
            return usRating ?? ratings.compactMap { Self.nonEmpty($0.rating) }.first
        }

        private var extractedTrailerURL: URL? {
            let candidates = (videos?.results ?? []).filter { video in
                guard let site = video.site,
                      let videoType = video.type,
                      let key = video.key,
                      site.caseInsensitiveCompare("YouTube") == .orderedSame,
                      videoType.caseInsensitiveCompare("Trailer") == .orderedSame,
                      !key.contains("\n"),
                      key.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                    return false
                }
                return true
            }
            guard let chosen = candidates.first(where: { $0.official == true }) ?? candidates.first,
                  let key = chosen.key else {
                return nil
            }
            return URL(string: "https://www.youtube.com/watch?v=\(key)")
        }

        private var extractedWatchProviders: [CargoIMDbLiteWatchProvider]? {
            let results = watchProviders?.results ?? [:]
            let region = results[TMDBClient.watchRegion] ?? results["US"]
            let groups: [(String, [WatchProvidersEnvelope.Provider]?)] = [
                ("stream", region?.flatrate),
                ("rent", region?.rent),
                ("buy", region?.buy)
            ]
            var providers: [CargoIMDbLiteWatchProvider] = []
            var seen = Set<String>()
            for (category, list) in groups {
                for item in list ?? [] {
                    guard item.providerID > 0,
                          let name = Self.nonEmpty(item.providerName) else { continue }
                    let key = "\(category)-\(item.providerID)"
                    guard seen.insert(key).inserted else { continue }
                    providers.append(CargoIMDbLiteWatchProvider(
                        providerID: item.providerID,
                        name: name,
                        logoURL: Self.nonEmpty(item.logoPath).map { "https://image.tmdb.org/t/p/w92\($0)" },
                        category: category
                    ))
                    if providers.count == 12 { return providers }
                }
            }
            return providers.isEmpty ? nil : providers
        }

        private var extractedSeasonSummaries: [CargoIMDbLiteSeasonSummary]? {
            guard type == .tv else { return nil }
            let summaries = (seasons ?? [])
                .filter { $0.seasonNumber > 0 }
                .sorted { $0.seasonNumber < $1.seasonNumber }
                .map(\.remoteSummary)
            return summaries.isEmpty ? nil : summaries
        }

        private static let keyCrewJobs: Set<String> = [
            "Writer",
            "Screenplay",
            "Story",
            "Director of Photography",
            "Original Music Composer"
        ]

        static func nonEmpty(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            return trimmed
        }

        private static func remoteCredits(
            _ credits: [Credit],
            rolesForCredit: (Credit) -> [String] = \.characters
        ) -> [CargoIMDbLiteCastMember] {
            let grouped = Dictionary(grouping: credits, by: \.id)
            var seenIDs = Set<Int>()
            return credits.compactMap { credit in
                guard credit.id > 0, seenIDs.insert(credit.id).inserted else { return nil }
                let entries = grouped[credit.id, default: []]
                var seenRoles = Set<String>()
                let roles = entries.flatMap(rolesForCredit).filter { seenRoles.insert($0).inserted }
                let profile = entries.compactMap(\.profilePath).first
                return CargoIMDbLiteCastMember(
                    id: credit.id, name: credit.name, role: roles.isEmpty ? nil : roles.joined(separator: " / "),
                    profileURL: profile.map { "https://image.tmdb.org/t/p/w185\($0)" }
                )
            }
        }
    }

    /// Reads one TV record by its canonical TMDB ID. This also exposes the
    /// next and last episode fields used by the resident's read-only schedule.
    func tv(tmdbID: Int) async throws -> TMDBMetadata {
        guard tmdbID > 0 else { throw ClientError.notFound }
        let show: ShowDetails = try await get("tv/\(tmdbID)", [:])
        let externalIDs: ExternalIDs? = try? await get("tv/\(tmdbID)/external_ids", [:])
        return TMDBMetadata(
            tmdbID: tmdbID,
            mediaType: .tv,
            title: show.name ?? "",
            year: show.firstAirDate.flatMap { Int($0.prefix(4)) },
            posterPath: show.posterPath,
            overview: show.overview,
            voteAverage: show.voteAverage,
            voteCount: show.voteCount,
            imdbID: externalIDs?.imdbID,
            episodeCounts: Dictionary(uniqueKeysWithValues: show.seasons.compactMap { season in
                guard season.seasonNumber > 0 else { return nil }
                return (season.seasonNumber, season.episodeCount)
            }),
            showStatus: show.status,
            nextEpisodeToAir: show.nextEpisodeToAir,
            lastEpisodeToAir: show.lastEpisodeToAir,
            originalLanguage: show.originalLanguage,
            fetchedAt: Date()
        )
    }

    /// Reads one movie by its TMDB ID, in the same shape as a search answer. Fix Match uses it (#496).
    func movie(tmdbID: Int) async throws -> TMDBMetadata {
        guard tmdbID > 0 else { throw ClientError.notFound }
        let movie: Result = try await get("movie/\(tmdbID)", [:])
        return try await metadata(for: movie, type: .movie)
    }

    /// The metadata of a Fix Match pick: a movie or a series by its TMDB ID.
    func metadata(tmdbID: Int, type: TMDBMetadata.MediaType) async throws -> TMDBMetadata {
        switch type {
        case .movie: try await movie(tmdbID: tmdbID)
        case .tv: try await tv(tmdbID: tmdbID)
        }
    }

    /// Search with the year first; if that finds nothing, without it. Among the
    /// results, prefer an exact normalized title, then a year within one.
    func search(title: String, year: Int?, type: TMDBMetadata.MediaType) async throws -> TMDBMetadata {
        var results = try await searchResults(title: title, year: year, type: type)
        if results.isEmpty, year != nil { results = try await searchResults(title: title, year: nil, type: type) }
        guard !results.isEmpty else { throw ClientError.notFound }
        let wanted = Self.normalize(title)
        func score(_ result: Result) -> Int {
            var score = 0
            let names = [result.title, result.name, result.originalTitle, result.originalName].compactMap { $0 }.map(Self.normalize)
            if names.contains(wanted) { score += 4 }
            else if names.contains(where: { $0.hasPrefix(wanted) || wanted.hasPrefix($0) }) { score += 2 }
            if let year, let date = result.releaseDate ?? result.firstAirDate, let found = Int(date.prefix(4)) {
                if found == year { score += 3 } else if abs(found - year) == 1 { score += 1 } else { score -= 2 }
            }
            return score
        }
        let best = results.enumerated().max { a, b in
            let sa = score(a.element), sb = score(b.element)
            return sa == sb ? a.offset > b.offset : sa < sb
        }!.element
        return try await metadata(for: best, type: type)
    }

    private func searchResults(title: String, year: Int?, type: TMDBMetadata.MediaType) async throws -> [Result] {
        var query = ["query": title]
        if let year { query[type == .movie ? "year" : "first_air_date_year"] = String(year) }
        let envelope: SearchEnvelope = try await get("search/\(type.rawValue)", query)
        return envelope.results
    }

    /// Case, punctuation and articles out: "Titan: The OceanGate Disaster" ≈ "Titan the Oceangate Disaster".
    static func normalize(_ value: String) -> String {
        value.lowercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private func metadata(for result: Result, type: TMDBMetadata.MediaType) async throws -> TMDBMetadata {
        var show: ShowDetails?
        if type == .tv {
            show = try await get("tv/\(result.id)", [:])
        }
        let externalIDs: ExternalIDs? = try? await get("\(type.rawValue)/\(result.id)/external_ids", [:])
        let date = result.releaseDate ?? result.firstAirDate
        return TMDBMetadata(
            tmdbID: result.id,
            mediaType: type,
            title: result.title ?? result.name ?? "",
            year: date.flatMap { Int($0.prefix(4)) },
            posterPath: result.posterPath,
            overview: result.overview,
            voteAverage: result.voteAverage,
            voteCount: result.voteCount,
            imdbID: externalIDs?.imdbID,
            episodeCounts: Dictionary(uniqueKeysWithValues: (show?.seasons ?? []).compactMap { season in
                guard season.seasonNumber > 0 else { return nil }
                return (season.seasonNumber, season.episodeCount)
            }),
            showStatus: show?.status,
            nextEpisodeToAir: show?.nextEpisodeToAir,
            lastEpisodeToAir: show?.lastEpisodeToAir,
            genreIDs: result.genreIDs,
            originalLanguage: result.originalLanguage ?? show?.originalLanguage,
            fetchedAt: Date()
        )
    }

    struct KeywordEnvelope: Decodable, Sendable {
        struct Keyword: Decodable, Sendable { let name: String }
        let keywords: [Keyword]?
        let results: [Keyword]?
    }

    /// The TMDB keyword names of one title. Movies list them under `keywords`, shows under `results`.
    func keywordNames(tmdbID: Int, type: TMDBMetadata.MediaType) async throws -> [String] {
        let envelope: KeywordEnvelope = try await get("\(type.rawValue)/\(tmdbID)/keywords", [:])
        return (envelope.keywords ?? envelope.results ?? []).map(\.name)
    }

    func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        guard !apiKey.isEmpty else { throw ClientError.missingKey }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "api_key", value: apiKey)] + query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { throw ClientError.notFound }
            let message = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.statusMessage
            throw ClientError.requestFailed(message ?? "HTTP \(status)")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    struct FindEnvelope: Decodable {
        let movieResults: [Result]
        let tvResults: [Result]
        enum CodingKeys: String, CodingKey { case movieResults = "movie_results", tvResults = "tv_results" }
    }
    private struct SearchEnvelope: Decodable { let results: [Result] }
    struct Result: Decodable, Sendable {
        let id: Int
        let title: String?
        let name: String?
        let originalTitle: String?
        let originalName: String?
        let posterPath: String?
        let overview: String?
        let voteAverage: Double?
        let voteCount: Int?
        let releaseDate: String?
        let firstAirDate: String?
        let mediaType: String?
        let adult: Bool?
        let character: String?
        let job: String?
        let genreIDs: [Int]?
        let originalLanguage: String?
        enum CodingKeys: String, CodingKey {
            case id, title, name, overview, adult, character, job
            case genreIDs = "genre_ids"
            case originalLanguage = "original_language"
            case mediaType = "media_type"
            case originalTitle = "original_title"
            case originalName = "original_name"
            case posterPath = "poster_path"
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
            case voteAverage = "vote_average"
            case voteCount = "vote_count"
        }

        func searchHit(as type: CargoIMDbLiteMediaType, imdbID: String? = nil) -> CargoIMDbLiteSearchHit? {
            guard id > 0, adult != true, type != .all, let title = title ?? name, !title.isEmpty else { return nil }
            return CargoIMDbLiteSearchHit(
                tmdbID: id, imdbID: imdbID, mediaType: type, title: title,
                year: (releaseDate ?? firstAirDate).flatMap { Int($0.prefix(4)) },
                overview: overview, posterURL: posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                tmdbRating: voteAverage, libraryItemID: nil, isWatchlisted: false
            )
        }

        var filmographyTitle: CargoIMDbLiteSearchHit? {
            guard let mediaType, let type = CargoIMDbLiteMediaType(rawValue: mediaType) else { return nil }
            return searchHit(as: type)
        }
    }
    struct ExternalIDs: Decodable, Sendable {
        let imdbID: String?
        enum CodingKeys: String, CodingKey { case imdbID = "imdb_id" }
    }
    private struct ShowDetails: Decodable {
        let name: String?
        let firstAirDate: String?
        let posterPath: String?
        let overview: String?
        let voteAverage: Double?
        let voteCount: Int?
        let status: String?
        let originalLanguage: String?
        let seasons: [Season]
        let nextEpisodeToAir: TMDBEpisodeSchedule?
        let lastEpisodeToAir: TMDBEpisodeSchedule?
        enum CodingKeys: String, CodingKey {
            case name, overview, status, seasons
            case originalLanguage = "original_language"
            case firstAirDate = "first_air_date"
            case posterPath = "poster_path"
            case voteAverage = "vote_average"
            case voteCount = "vote_count"
            case nextEpisodeToAir = "next_episode_to_air"
            case lastEpisodeToAir = "last_episode_to_air"
        }
        struct Season: Decodable {
            let seasonNumber: Int
            let episodeCount: Int
            enum CodingKeys: String, CodingKey { case seasonNumber = "season_number", episodeCount = "episode_count" }
        }
    }
    private struct ErrorEnvelope: Decodable {
        let statusMessage: String?
        enum CodingKeys: String, CodingKey { case statusMessage = "status_message" }
    }
}

/// Posters, once. Memory + `~/Library/Caches/Cargo/posters`.
@MainActor
final class PosterCache {
    static let shared = PosterCache()
    private var memory: [URL: NSImage] = [:]
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]
    private let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = caches.appendingPathComponent("Cargo/posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func cachedImage(for url: URL) -> NSImage? {
        CargoNeutralizer.isOn ? Self.blob : memory[url]
    }

    /// The neutral poster of the title neutralizer (cargo#240): a soft blob on flat grey.
    private static let blob: NSImage = {
        let size = NSSize(width: 200, height: 300)
        return NSImage(size: size, flipped: false) { rect in
            NSColor(white: 0.18, alpha: 1).setFill()
            rect.fill()
            NSColor(white: 0.30, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 40, y: 90, width: 120, height: 120)).fill()
            return true
        }
    }()

    nonisolated static func fileName(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let ext = url.pathExtension.isEmpty ? "img" : url.pathExtension
        return "\(digest).\(ext)"
    }

    func image(for url: URL) async -> NSImage? {
        if CargoNeutralizer.isOn { return Self.blob }
        if let cached = memory[url] { return cached }
        // The file name is a hash of the whole URL. Every YouTube thumbnail ends in hqdefault.jpg, so
        // the last path component made every video show the first image that was saved.
        let file = directory.appendingPathComponent(Self.fileName(for: url))
        if let image = NSImage(contentsOf: file) {
            memory[url] = image
            return image
        }
        if let task = inFlight[url] { return await task.value }
        let task = Task<NSImage?, Never> {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return nil }
            try? data.write(to: file)
            return image
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { memory[url] = image }
        return image
    }
}
