import Foundation

/// Reads the three sources. Pure: no network, no state.
public enum CargoFilmListParsers {
    public struct ParseError: Error, Equatable, Sendable {
        public let reason: String
        public init(_ reason: String) { self.reason = reason }
    }

    // MARK: IMDb GraphQL

    public static let imdbQuery = """
        query { chartTitles(first: 250, chart: { chartType: TOP_RATED_MOVIES }) { edges { currentRank \
        node { id titleText { text } releaseYear { year } } } } }
        """

    /// The `data` object of the IMDb answer.
    public struct IMDbPayload: Decodable, Sendable {
        struct Chart: Decodable, Sendable { let edges: [Edge] }
        struct Edge: Decodable, Sendable {
            let currentRank: Int
            let node: Node
        }
        struct Node: Decodable, Sendable {
            struct Text: Decodable, Sendable { let text: String }
            struct Year: Decodable, Sendable { let year: Int }
            let id: String
            let titleText: Text?
            let releaseYear: Year?
        }
        let chartTitles: Chart

        public var entries: [CargoFilmListEntry] {
            chartTitles.edges.compactMap { edge in
                guard let imdbID = CargoIMDbLiteKey.normalized(edge.node.id), let title = edge.node.titleText?.text else {
                    return nil
                }
                return CargoFilmListEntry(
                    rank: edge.currentRank, title: title, year: edge.node.releaseYear?.year, imdbID: imdbID
                )
            }
        }
    }

    // MARK: Wikidata (Criterion spine numbers, property P12279)

    public static let criterionQuery = """
        SELECT ?spine ?imdb ?tmdb ?fLabel (YEAR(MIN(?d)) AS ?year) WHERE { ?f wdt:P12279 ?spine. \
        OPTIONAL { ?f wdt:P345 ?imdb } OPTIONAL { ?f wdt:P4947 ?tmdb } OPTIONAL { ?f wdt:P577 ?d } \
        OPTIONAL { ?f rdfs:label ?fLabel FILTER(LANG(?fLabel) = "en") } } GROUP BY ?spine ?imdb ?tmdb ?fLabel
        """

    private struct SPARQLAnswer: Decodable {
        struct Value: Decodable { let value: String }
        struct Results: Decodable { let bindings: [[String: Value]] }
        let results: Results
    }

    /// One entry per spine, in spine order. A spine with two rows keeps the row with the most IDs.
    public static func criterion(_ data: Data) throws -> [CargoFilmListEntry] {
        let answer = try JSONDecoder().decode(SPARQLAnswer.self, from: data)
        var bySpine: [Int: CargoFilmListEntry] = [:]
        func idCount(_ entry: CargoFilmListEntry) -> Int { (entry.tmdbID == nil ? 0 : 1) + (entry.imdbID == nil ? 0 : 1) }
        for row in answer.results.bindings {
            guard let spine = row["spine"].flatMap({ Int($0.value) }), spine > 0 else { continue }
            let entry = CargoFilmListEntry(
                rank: spine,
                title: row["fLabel"]?.value ?? "",
                year: row["year"].flatMap { Int($0.value) },
                tmdbID: row["tmdb"].flatMap { Int($0.value) },
                imdbID: row["imdb"].flatMap { CargoIMDbLiteKey.normalized($0.value) }
            )
            if let old = bySpine[spine], idCount(old) >= idCount(entry) { continue }
            bySpine[spine] = entry
        }
        // A film with no ID can never be matched, looked up or shown.
        return bySpine.values.filter { idCount($0) > 0 }.sorted { $0.rank < $1.rank }
    }

    // MARK: Letterboxd

    public struct LetterboxdItem: Equatable, Sendable {
        public let rank: Int
        public let slug: String
        public let title: String
        public let year: Int?

        public init(rank: Int, slug: String, title: String, year: Int?) {
            self.rank = rank
            self.slug = slug
            self.title = title
            self.year = year
        }
    }

    /// The films of one page of the list, in page order. `firstRank` is the rank of the first film of the page.
    public static func letterboxdPage(_ html: String, firstRank: Int) -> [LetterboxdItem] {
        let pattern = #"data-item-name="([^"]*)"[^>]*?data-item-slug="([a-z0-9-]+)""#
        return matches(pattern, in: html).enumerated().map { offset, groups in
            let (title, year) = splitYear(unescape(groups[0]))
            return LetterboxdItem(rank: firstRank + offset, slug: groups[1], title: title, year: year)
        }
    }

    /// The IDs a Letterboxd film page carries.
    public static func letterboxdFilm(_ html: String) -> (tmdbID: Int?, imdbID: String?, isTV: Bool) {
        let type = matches(#"data-tmdb-type="([a-z]+)""#, in: html).first?[0]
        let tmdb = matches(#"data-tmdb-id="([0-9]+)""#, in: html).first.flatMap { Int($0[0]) }
        let imdb = matches(#"imdb\.com/title/(tt[0-9]+)"#, in: html).first.flatMap { CargoIMDbLiteKey.normalized($0[0]) }
        return (tmdb, imdb, type == "tv")
    }

    private static func splitYear(_ name: String) -> (String, Int?) {
        guard let groups = matches(#"^(.*) \(([0-9]{4})\)$"#, in: name).first else { return (name, nil) }
        return (groups[0], Int(groups[1]))
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
            (1..<match.numberOfRanges).map { source.substring(with: match.range(at: $0)) }
        }
    }

    private static func unescape(_ value: String) -> String {
        var result = value
        for (entity, character) in [("&#039;", "'"), ("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }
}
