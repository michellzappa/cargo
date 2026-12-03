import CargoRemoteKit
import Foundation

// What the file health rules need from TMDB (#104): the original language, the movie runtime and the runtime
// of each episode in the seasons the library holds.

extension TMDBClient {
    private struct HealthTitleRecord: Decodable {
        let originalLanguage: String?
        let runtime: Int?
        enum CodingKeys: String, CodingKey { case originalLanguage = "original_language", runtime }
    }

    private struct HealthSeasonRecord: Decodable {
        struct Episode: Decodable {
            let episodeNumber: Int
            let runtime: Int?
            enum CodingKeys: String, CodingKey { case episodeNumber = "episode_number", runtime }
        }
        let episodes: [Episode]?
    }

    func healthReference(
        tmdbID: Int, type: TMDBMetadata.MediaType, seasons: [Int], now: Date = Date()
    ) async throws -> CargoFileHealthReference {
        let title: HealthTitleRecord = try await get("\(type.rawValue)/\(tmdbID)", [:])
        var runtimes: [String: Int] = [:]
        var fetched: [Int] = []
        if type == .tv {
            for season in seasons.sorted() {
                // A season that TMDB does not list is not an error. The library may hold specials.
                guard let record: HealthSeasonRecord = try? await get("tv/\(tmdbID)/season/\(season)", [:]) else { continue }
                fetched.append(season)
                for episode in record.episodes ?? [] {
                    if let runtime = episode.runtime, runtime > 0 {
                        runtimes[CargoFileHealth.episodeKey(season: season, episode: episode.episodeNumber)] = runtime
                    }
                }
            }
        }
        return CargoFileHealthReference(
            originalLanguage: title.originalLanguage,
            movieRuntimeMinutes: type == .movie ? title.runtime.flatMap { $0 > 0 ? $0 : nil } : nil,
            episodeRuntimes: runtimes, seasonsFetched: fetched, fetchedAt: now
        )
    }
}
