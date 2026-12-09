import Foundation

/// Fix Match (#496): the person picks the TMDB title of a Library movie or series when Cargo matched the
/// wrong one or none. The resident stores the pick (`setLibraryMatch`) and never runs the title search for
/// that item again. Mac and iPhone show the same sheet; `cargoctl library match` does the same. Apple TV
/// has none (`PLAN.md`, Deliberate differences). The words and the rules live here.
public enum CargoFixMatch {
    public static let title = CargoTitleMenu.fixMatch.title
    public static let resetTitle = "Reset Match"
    public static let useTitle = "Use This Match"
    public static let prompt = "Title, IMDb ID or link"
    public static let noResults = "No match. Try another title or paste an IMDb link."
    public static let manualNote = "You picked this match. A rescan keeps it."
    public static let unmatched = "Not matched"

    /// The TMDB media type a Library kind takes. A video never has a match.
    public static func mediaType(for kind: CargoRemoteLibraryKind) -> CargoIMDbLiteMediaType? {
        switch kind {
        case .movie: .movie
        case .show: .tv
        case .video: nil
        }
    }

    /// Whether the Library item can get Fix Match at all.
    public static func applies(to item: CargoRemoteLibraryItem) -> Bool {
        mediaType(for: item.kind) != nil
    }

    /// The first query of the sheet: the title Cargo read from the file name.
    public static func initialQuery(for item: CargoRemoteLibraryItem) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        let file = item.relativePath.split(separator: "/").last.map(String.init) ?? ""
        return CargoRemoteMediaTitle.clean(file)
    }

    /// The rows the sheet lists: titles of the item's kind only, one row per title, no episode rows.
    public static func candidates(
        _ hits: [CargoIMDbLiteSearchHit], for kind: CargoRemoteLibraryKind
    ) -> [CargoIMDbLiteSearchHit] {
        guard let wanted = mediaType(for: kind) else { return [] }
        var seen = Set<String>()
        return hits.filter { hit in
            hit.mediaType == wanted && hit.episode == nil && seen.insert(hit.id).inserted
        }
    }

    /// The reason the resident refuses a pick, or nil when the pick fits the item.
    public static func refusal(pick: CargoIMDbLiteMediaType, kind: CargoRemoteLibraryKind) -> String? {
        guard let wanted = mediaType(for: kind) else { return "A video has no TMDB match." }
        guard pick == wanted else {
            return wanted == .movie ? "This title is a movie. Pick a movie." : "This title is a TV show. Pick a TV show."
        }
        return nil
    }

    /// The line under the sheet heading: what the item is matched to now.
    public static func currentLine(for item: CargoRemoteLibraryItem, matchedTitle: String?) -> String {
        guard let metadata = item.metadata else { return unmatched }
        let name = matchedTitle ?? item.title
        let year = metadata.year.map { " (\($0))" } ?? ""
        return "Matched to \(name)\(year)"
    }

    /// What `cargoctl library match` was given.
    public enum Reference: Equatable, Sendable {
        /// A bare TMDB ID: the item kind gives the media type.
        case tmdbID(Int)
        /// A TMDB link, which names the media type.
        case tmdb(CargoIMDbLiteMediaType, Int)
        case imdb(String)
    }

    /// Reads a TMDB ID, an IMDb ID, a TMDB link or an IMDb link. Nil for anything else.
    public static func reference(_ text: String) -> Reference? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int(value), id > 0 { return .tmdbID(id) }
        if let key = CargoIMDbLiteKey.normalized(value) {
            if key.hasPrefix("tt") { return .imdb(key) }
            let parts = key.split(separator: ":")
            if parts.count == 3, let type = CargoIMDbLiteMediaType(rawValue: String(parts[1])), let id = Int(parts[2]) {
                return .tmdb(type, id)
            }
        }
        guard let url = URLComponents(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        let host = url.host?.lowercased() ?? ""
        let segments = url.path.split(separator: "/").map(String.init)
        if ["imdb.com", "www.imdb.com", "m.imdb.com"].contains(host), segments.count >= 2, segments[0] == "title",
           let key = CargoIMDbLiteKey.normalized(segments[1]), key.hasPrefix("tt") {
            return .imdb(key)
        }
        if ["themoviedb.org", "www.themoviedb.org"].contains(host), segments.count >= 2,
           let type = CargoIMDbLiteMediaType(rawValue: segments[0]), type != .all {
            // `/movie/603-the-matrix`: the ID is the digits before the first dash.
            let digits = segments[1].prefix { $0.isNumber }
            if let id = Int(digits), id > 0 { return .tmdb(type, id) }
        }
        return nil
    }
}
