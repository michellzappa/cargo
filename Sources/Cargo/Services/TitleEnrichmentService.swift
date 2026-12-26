import CargoRemoteKit
import Foundation

/// Reads the IMDb rating histogram and the Wikidata test results of a title.
/// Each source has its own cache file. A source that fails gives nothing and is tried again on the
/// next read, so it never blocks a title page.
@MainActor
final class TitleEnrichmentService {
    private struct WikidataSignals: Codable, Sendable {
        let assessments: [CargoTitleAssessment]
        let awards: [CargoTitleAward]
    }

    private let histograms = TitleEnrichmentCache<CargoRatingHistogram?>(
        fileName: "imdb-histograms.json", lifetime: 7 * 86_400
    )
    private let wikidata = TitleEnrichmentCache<WikidataSignals>(
        fileName: "wikidata-signals-v2.json", lifetime: 30 * 86_400
    )
    private let episodeHeatmaps = TitleEnrichmentCache<CargoEpisodeHeatmap?>(
        fileName: "imdb-episode-heatmaps.json", lifetime: 7 * 86_400
    )

    func cachedEnrichment(imdbID: String) -> CargoTitleEnrichment? {
        guard CargoWikidataAssessments.isIMDbTitleID(imdbID) else { return nil }
        let cachedHistogram = histograms.value(for: imdbID) ?? nil
        let cachedWikidata = wikidata.value(for: imdbID)
        // Strip titles and vote counts so the snapshot stays lightweight while still driving the micro-heatmap.
        let compactHeatmap: CargoEpisodeHeatmap? = (episodeHeatmaps.value(for: imdbID) ?? nil).flatMap { full in
            CargoEpisodeHeatmap(episodes: full.episodes.map {
                CargoEpisodeHeatmap.Episode(season: $0.season, episode: $0.episode, rating: $0.rating)
            })
        }
        let enrichment = CargoTitleEnrichment(
            histogram: cachedHistogram,
            assessments: cachedWikidata?.assessments,
            awards: cachedWikidata?.awards,
            episodeHeatmap: compactHeatmap
        )
        return enrichment.isEmpty ? nil : enrichment
    }

    func enrichment(imdbID: String, isSeries: Bool = false, timeout: TimeInterval) async -> CargoTitleEnrichment? {
        guard CargoWikidataAssessments.isIMDbTitleID(imdbID) else { return nil }
        async let histogram = histogram(imdbID: imdbID, timeout: timeout)
        async let signals = wikidataSignals(imdbID: imdbID, timeout: timeout)
        async let heatmap: CargoEpisodeHeatmap? = isSeries ? episodeHeatmap(imdbID: imdbID, timeout: timeout) : nil
        let fetched = await signals
        let enrichment = CargoTitleEnrichment(
            histogram: await histogram,
            assessments: fetched?.assessments,
            awards: fetched?.awards,
            episodeHeatmap: await heatmap
        )
        return enrichment.isEmpty ? nil : enrichment
    }

    private func episodeHeatmap(imdbID: String, timeout: TimeInterval) async -> CargoEpisodeHeatmap? {
        if let cached = episodeHeatmaps.value(for: imdbID) { return cached }
        var allEpisodes: [CargoEpisodeHeatmap.Episode] = []
        var cursor: String?
        do {
            for _ in 0..<4 {
                var variables: [String: String] = ["id": imdbID]
                if let cursor { variables["after"] = cursor }
                let answer: CargoIMDbEpisodesQuery.Answer = try await IMDbGraphQLClient.request(
                    query: CargoIMDbEpisodesQuery.text,
                    variables: variables,
                    timeout: timeout
                )
                allEpisodes.append(contentsOf: answer.episodes)
                guard let next = answer.nextCursor, next != cursor else { break }
                cursor = next
            }
            let heatmap = CargoEpisodeHeatmap(episodes: allEpisodes)
            episodeHeatmaps.store(heatmap, for: imdbID)
            return heatmap
        } catch {
            return nil
        }
    }

    private func histogram(imdbID: String, timeout: TimeInterval) async -> CargoRatingHistogram? {
        if let cached = histograms.value(for: imdbID) { return cached }
        do {
            let answer: CargoIMDbHistogramQuery.Answer = try await IMDbGraphQLClient.request(
                query: CargoIMDbHistogramQuery.text,
                variables: ["id": imdbID],
                timeout: timeout
            )
            histograms.store(answer.histogram, for: imdbID)
            return answer.histogram
        } catch {
            return nil
        }
    }

    private func wikidataSignals(imdbID: String, timeout: TimeInterval) async -> WikidataSignals? {
        if let cached = wikidata.value(for: imdbID) { return cached }
        guard let query = CargoWikidataAssessments.query(imdbID: imdbID),
              var components = URLComponents(string: "https://query.wikidata.org/sparql") else { return nil }
        components.queryItems = [URLQueryItem(name: "query", value: query)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        request.setValue("MediaLibrary/1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let parsed = try CargoWikidataAssessments.signals(from: data)
            let result = WikidataSignals(assessments: parsed.assessments, awards: parsed.awards)
            wikidata.store(result, for: imdbID)
            return result
        } catch {
            return nil
        }
    }
}

/// One JSON file in Caches/Cargo, keyed by IMDb ID. An entry that is too old is read again.
@MainActor
private final class TitleEnrichmentCache<Value: Codable & Sendable> {
    private struct Entry: Codable {
        let value: Value
        let fetchedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let fileURL: URL
    private let lifetime: TimeInterval

    init(fileName: String, lifetime: TimeInterval) {
        self.lifetime = lifetime
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cargo", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent(fileName)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? decoder.decode([String: Entry].self, from: data) {
            entries = saved.filter { isFresh($0.value) }
        }
    }

    func value(for key: String) -> Value? {
        guard let entry = entries[key], isFresh(entry) else { return nil }
        return entry.value
    }

    func store(_ value: Value, for key: String) {
        entries[key] = Entry(value: value, fetchedAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func isFresh(_ entry: Entry) -> Bool {
        Date().timeIntervalSince(entry.fetchedAt) < lifetime
    }
}
