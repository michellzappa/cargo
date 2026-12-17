import CargoRemoteKit
import Foundation

/// The marks of a title. One registry for Mac, iPhone, iPad and Apple TV. Posters draw no icons for them: VoiceOver
/// says them, and they show as icons only on video thumbnails, watched episode stills, the Add Series picker and the
/// Mac filmography table.
/// Every platform builds them from `CargoTitleState`, so the same title shows the same marks everywhere.
/// Watched, Not Interested and On Watchlist exclude each other, in that order.
enum CargoTitleMark: String, Equatable, Sendable, CaseIterable, Identifiable {
    case watched
    case notInterested
    case watchlist
    case inLibrary
    /// A followed series. Only the Add Series picker (#27) passes it, so a title in the Library and one you
    /// follow read as two facts.
    case following

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .watched: "checkmark.circle.fill"
        case .notInterested: "eye.slash.fill"
        case .watchlist: "bookmark.fill"
        case .inLibrary: "film.stack"
        case .following: "bell.fill"
        }
    }

    /// The words come from the status registry in CargoRemoteKit.
    var label: String {
        switch self {
        case .watched: CargoStatusLabel.watched.text
        case .notInterested: CargoStatusLabel.notInterested.text
        case .watchlist: CargoStatusLabel.onWatchlist.text
        case .inLibrary: CargoPipelineStep.inLibrary.label.text
        case .following: CargoStatusLabel.following.text
        }
    }

    /// The marks of a title. `inLibrary` adds the Library mark for a caller that knows a file the state does not.
    static func marks(for state: CargoTitleState?, inLibrary: Bool = false, following: Bool = false) -> [CargoTitleMark] {
        var marks: [CargoTitleMark] = []
        if state?.isWatched == true {
            marks.append(.watched)
        } else if state?.isNotInterested == true {
            marks.append(.notInterested)
        } else if state?.onWatchlist == true {
            marks.append(.watchlist)
        }
        if inLibrary || state?.isInLibrary == true { marks.append(.inLibrary) }
        if following { marks.append(.following) }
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

/// Title state from a resident snapshot. iPhone, iPad and Apple TV read it here.
extension CargoRemoteKit.CargoRemoteSnapshot {
    func titleState(for title: CargoPersonalTitle?) -> CargoTitleState? {
        title?.ref.map { titleState(for: $0) }
    }

    /// On the Watchlist: a Cargo save or an imported IMDb watchlist row. A watched title is never on it.
    func isOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        titleState(for: title)?.onWatchlist == true
    }

    /// True when Cargo saved the title itself, so Cargo can also remove it.
    func isBookmarked(_ hit: CargoIMDbLiteSearchHit) -> Bool {
        imdbLiteBookmarks.contains { $0.id == hit.id }
    }

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(for: titleState(for: title), inLibrary: inLibrary)
    }
}
