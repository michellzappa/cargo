import CargoRemoteKit
import SwiftUI

/// Watchlist and Watched state for a title, and the menu buttons that change it.
extension CargoClientModel {
    func isOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        guard let snapshot, !snapshot.personalCatalog.isWatched(title) else { return false }
        return snapshot.imdbLiteBookmarks.contains { $0.title.personalTitle.matches(title) }
            || title.imdbID.map { id in snapshot.watchlist.contains { $0.id == id } } == true
    }

    func isWatched(_ title: CargoPersonalTitle) -> Bool {
        snapshot?.personalCatalog.isWatched(title) == true
    }

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(
            for: title, catalog: snapshot?.personalCatalog,
            onWatchlist: title.map(isOnWatchlist) ?? false, inLibrary: inLibrary
        )
    }

    func setWatched(_ title: CargoPersonalTitle, _ watched: Bool) async {
        await execute(.editPersonalCatalog(.setWatched(title: title, episode: nil, watched: watched, requestID: UUID())))
    }
}

/// Add or Remove from Watchlist, then Mark Watched or Unwatched. The same on every screen.
struct CargoTitleStateMenu: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoPersonalTitle?
    var hit: CargoIMDbLiteSearchHit?

    var body: some View {
        if let title {
            if let hit = hit ?? title.watchlistHit {
                let saved = model.isIMDbLiteBookmarked(hit)
                if saved || !model.isOnWatchlist(title) {
                    Button(saved ? "Remove from Watchlist" : "Add to Watchlist",
                           systemImage: saved ? "bookmark.slash" : "bookmark") {
                        if saved {
                            model.undoQueue.runNow(.leaveToWatch(title.listKey)) { [model] in
                                await model.setIMDbLiteBookmark(hit, isSaved: false)
                            }
                        } else {
                            Task { await model.setIMDbLiteBookmark(hit, isSaved: true) }
                        }
                    }
                    .disabled(!model.isConnected)
                }
            }
            let watched = model.isWatched(title)
            Button(watched ? "Mark Unwatched" : "Mark Watched",
                   systemImage: watched ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                model.undoQueue.runNow(watched ? .leaveWatched(title.listKey) : .leaveToWatch(title.listKey)) { [model] in
                    await model.setWatched(title, !watched)
                }
            }
            .disabled(!model.isConnected)
        }
    }
}

extension CargoRemoteWatchlistItem {
    var personalTitle: CargoPersonalTitle {
        let type = titleType?.lowercased() ?? ""
        let isSeries = metadata.map { $0.mediaType == "tv" }
            ?? (type != "tvmovie" && (type.contains("series") || type.contains("tv")))
        return CargoPersonalTitle(
            mediaType: isSeries ? .tv : .movie, tmdbID: metadata?.tmdbID, imdbID: id, title: title, year: year,
            posterURL: metadata?.posterURL
        )
    }
}
