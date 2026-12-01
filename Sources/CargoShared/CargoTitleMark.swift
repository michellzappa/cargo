import CargoRemoteKit
import Foundation

/// The icons in the top right corner of a poster. One registry for Mac, iPhone, iPad and Apple TV.
/// Watched and On Watchlist exclude each other, and watched wins.
enum CargoTitleMark: String, Equatable, Sendable, CaseIterable, Identifiable {
    case watched
    case watchlist
    case inLibrary

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .watched: "checkmark.circle.fill"
        case .watchlist: "bookmark.fill"
        case .inLibrary: "film.stack"
        }
    }

    var label: String {
        switch self {
        case .watched: "Watched"
        case .watchlist: "On Watchlist"
        case .inLibrary: "In Library"
        }
    }

    static func marks(
        for title: CargoPersonalTitle?, catalog: CargoPersonalCatalog?, onWatchlist: Bool, inLibrary: Bool = false
    ) -> [CargoTitleMark] {
        var marks: [CargoTitleMark] = []
        if let title, catalog?.isWatched(title) == true {
            marks.append(.watched)
        } else if onWatchlist {
            marks.append(.watchlist)
        }
        if inLibrary { marks.append(.inLibrary) }
        return marks
    }
}

extension CargoPersonalTitle {
    /// The Watchlist stores TMDB titles. Nil when Cargo does not know the TMDB ID.
    var watchlistHit: CargoIMDbLiteSearchHit? {
        guard let tmdbID, tmdbID > 0, mediaType != .all else { return nil }
        return CargoIMDbLiteSearchHit(
            tmdbID: tmdbID, imdbID: imdbID, mediaType: mediaType, title: title, year: year, overview: nil,
            posterURL: posterURL, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )
    }
}
