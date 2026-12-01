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

/// Watchlist state from a resident snapshot. iPhone, iPad and Apple TV read it here.
extension CargoRemoteKit.CargoRemoteSnapshot {
    /// On the Watchlist: a Cargo save or an imported IMDb watchlist row. A watched title is never on it.
    func isOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        guard !personalCatalog.isWatched(title) else { return false }
        return imdbLiteBookmarks.contains { $0.title.personalTitle.matches(title) }
            || title.imdbID.map { id in watchlist.contains { $0.id == id } } == true
    }

    /// True when Cargo saved the title itself, so Cargo can also remove it.
    func isBookmarked(_ hit: CargoIMDbLiteSearchHit) -> Bool {
        imdbLiteBookmarks.contains { $0.id == hit.id }
    }

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(
            for: title, catalog: personalCatalog, onWatchlist: title.map(isOnWatchlist) ?? false, inLibrary: inLibrary
        )
    }
}
