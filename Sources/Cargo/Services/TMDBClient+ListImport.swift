import CargoRemoteKit
import Foundation

extension TMDBClient {
    /// 0 to 1: how well a TMDB result agrees with the title and year a page gave.
    /// A title match counts most. The year scales it. Zero means no match.
    static func listMatchConfidence(for result: Result, title: String, year: Int?) -> Double {
        let wanted = normalize(title)
        guard !wanted.isEmpty else { return 0 }
        let names = [result.title, result.name, result.originalTitle, result.originalName].compactMap { $0 }.map(normalize)
        let nameScore: Double
        if names.contains(wanted) {
            nameScore = 1
        } else if names.contains(where: { $0.count >= 4 && wanted.count >= 4 && ($0.hasPrefix(wanted) || wanted.hasPrefix($0)) }) {
            nameScore = 0.6
        } else {
            return 0
        }
        guard let year, let found = (result.releaseDate ?? result.firstAirDate).flatMap({ Int($0.prefix(4)) }) else {
            return nameScore * 0.85
        }
        switch abs(found - year) {
        case 0: return nameScore
        case 1: return nameScore * 0.9
        default: return nameScore * 0.5
        }
    }

    /// The best TMDB match for a title a page named, or nil when nothing agrees.
    func listMatch(
        title: String, year: Int?, kind: CargoIMDbLiteMediaType?
    ) async throws -> (hit: CargoIMDbLiteSearchHit, confidence: Double)? {
        struct Envelope: Decodable { let results: [Result] }
        var candidates: [(result: Result, type: CargoIMDbLiteMediaType)] = []
        if let kind, kind == .movie || kind == .tv {
            var query = ["query": title, "include_adult": "false"]
            let yearKey = kind == .movie ? "year" : "first_air_date_year"
            if let year { query[yearKey] = String(year) }
            var envelope: Envelope = try await get("search/\(kind.rawValue)", query)
            if envelope.results.isEmpty, year != nil {
                query.removeValue(forKey: yearKey)
                envelope = try await get("search/\(kind.rawValue)", query)
            }
            candidates = envelope.results.map { ($0, kind) }
        } else {
            let envelope: Envelope = try await get("search/multi", ["query": title, "include_adult": "false"])
            candidates = envelope.results.compactMap { result in
                guard let raw = result.mediaType, let type = CargoIMDbLiteMediaType(rawValue: raw),
                      type == .movie || type == .tv else { return nil }
                return (result, type)
            }
        }
        var best: (hit: CargoIMDbLiteSearchHit, confidence: Double)?
        for (result, type) in candidates {
            let confidence = Self.listMatchConfidence(for: result, title: title, year: year)
            guard confidence >= 0.3, confidence > (best?.confidence ?? 0),
                  let hit = result.searchHit(as: type) else { continue }
            best = (hit, confidence)
        }
        return best
    }
}
