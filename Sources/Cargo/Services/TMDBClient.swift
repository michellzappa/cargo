import AppKit
import CargoRemoteKit
import Foundation

/// The bits of TMDB Cargo uses: resolve an IMDb id, search a title, and read
/// how many episodes a season has. Free v3 API key; Infuse uses the same data,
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
    private let session = URLSession.shared
    private let base = URL(string: "https://api.themoviedb.org/3/")!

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
            "\(type.rawValue)/\(id)", ["append_to_response": "credits,external_ids"]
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

    struct IMDbLiteDetails: Decodable, Sendable {
        let id: Int
        let title: String?
        let name: String?
        let overview: String?
        let runtime: Int?
        let episodeRunTime: [Int]?
        let numberOfSeasons: Int?
        let releaseDate: String?
        let firstAirDate: String?
        let posterPath: String?
        let voteAverage: Double?
        let externalIDs: ExternalIDs?
        let movieIMDbID: String?
        let credits: Credits?
        let createdBy: [Credit]?
        var type: TMDBMetadata.MediaType = .movie
        var imdbID: String?

        enum CodingKeys: String, CodingKey {
            case id, title, name, overview, runtime, credits
            case episodeRunTime = "episode_run_time"
            case numberOfSeasons = "number_of_seasons"
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
            case posterPath = "poster_path"
            case voteAverage = "vote_average"
            case externalIDs = "external_ids"
            case movieIMDbID = "imdb_id"
            case createdBy = "created_by"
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

            enum CodingKeys: String, CodingKey {
                case id, name, character, job
                case profilePath = "profile_path"
            }
        }

        func remoteTitle(imdbRating: Double?) -> CargoIMDbLiteTitle {
            var seenCast = Set<Int>()
            let cast = (credits?.cast ?? [])
                .filter { seenCast.insert($0.id).inserted }
                .prefix(12)
                .map {
                    CargoIMDbLiteCastMember(
                        id: $0.id, name: $0.name, role: $0.character,
                        profileURL: $0.profilePath.map { "https://image.tmdb.org/t/p/w185\($0)" }
                    )
                }
            let creators = type == .tv ? createdBy ?? [] : credits?.crew?.filter { $0.job == "Director" } ?? []
            let imdbURL = imdbID.map { "https://www.imdb.com/title/\($0)" }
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
                imdbRating: imdbRating,
                cast: cast,
                directorOrCreator: creators.map(\.name),
                triviaURL: imdbURL.flatMap { URL(string: "\($0)/trivia/") },
                connectionsURL: imdbURL.flatMap { URL(string: "\($0)/movieconnections/") }
            )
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
            fetchedAt: Date()
        )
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
            fetchedAt: Date()
        )
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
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

    private struct FindEnvelope: Decodable {
        let movieResults: [Result]
        let tvResults: [Result]
        enum CodingKeys: String, CodingKey { case movieResults = "movie_results", tvResults = "tv_results" }
    }
    private struct SearchEnvelope: Decodable { let results: [Result] }
    private struct Result: Decodable {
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
        enum CodingKeys: String, CodingKey {
            case id, title, name, overview
            case originalTitle = "original_title"
            case originalName = "original_name"
            case posterPath = "poster_path"
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
            case voteAverage = "vote_average"
            case voteCount = "vote_count"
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
        let seasons: [Season]
        let nextEpisodeToAir: TMDBEpisodeSchedule?
        let lastEpisodeToAir: TMDBEpisodeSchedule?
        enum CodingKeys: String, CodingKey {
            case name, overview, status, seasons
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
        memory[url]
    }

    func image(for url: URL) async -> NSImage? {
        if let cached = memory[url] { return cached }
        let file = directory.appendingPathComponent(url.lastPathComponent)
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
