import CargoRemoteKit
import Foundation

enum CargoDiscoverRowStatus: Equatable, Sendable {
    case inLibrary
    case savedInCargo
    case imdbWatchlist

    var label: String {
        switch self {
        case .inLibrary: "In Library"
        case .savedInCargo, .imdbWatchlist: "In Watchlist"
        }
    }
}

/// Shared copy and metadata for the compact Discover list on Mac and iPhone.
struct CargoDiscoverRowPresentation: Equatable, Sendable {
    let metadata: String
    let synopsis: String?
    let status: CargoDiscoverRowStatus?

    init(hit: CargoIMDbLiteSearchHit, isSaved: Bool) {
        var metadataParts: [String] = []
        switch hit.mediaType {
        case .movie: metadataParts.append("Movie")
        case .tv: metadataParts.append("TV")
        case .all: metadataParts.append("Title")
        }
        if let year = hit.year, year > 0 {
            metadataParts.append(String(year))
        }
        if let rating = hit.tmdbRating, rating > 0 {
            metadataParts.append(String(format: "TMDB %.1f", locale: Locale(identifier: "en_US_POSIX"), rating))
        }
        if let label = hit.newSeasonLabel { metadataParts.append(label) }
        metadata = metadataParts.joined(separator: " · ")
        synopsis = Self.shortSynopsis(hit.overview)

        status = Self.status(for: hit, isSaved: isSaved)
    }

    static func status(for hit: CargoIMDbLiteSearchHit, isSaved: Bool) -> CargoDiscoverRowStatus? {
        if hit.libraryItemID != nil { return .inLibrary }
        if isSaved { return .savedInCargo }
        if hit.isWatchlisted { return .imdbWatchlist }
        return nil
    }

    static func shortSynopsis(_ overview: String?, maximumLength: Int = 180) -> String? {
        guard maximumLength > 0 else { return nil }
        let words = overview?.split(whereSeparator: \.isWhitespace)
        guard let words, !words.isEmpty else { return nil }
        let synopsis = words.joined(separator: " ")
        guard synopsis.count > maximumLength else { return synopsis }
        guard maximumLength > 1 else { return String(synopsis.prefix(maximumLength)) + "…" }

        let prefix = String(synopsis.prefix(maximumLength))
        let end = prefix.lastIndex(where: \.isWhitespace) ?? prefix.endIndex
        let shortened = String(prefix[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return shortened.isEmpty ? prefix + "…" : shortened + "…"
    }
}
