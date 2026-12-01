import AppKit
import CargoRemoteKit

/// Watchlist and Watched state for a title, and the menu actions that change it.
extension CargoCoordinator {
    private var importedWatchlistIDs: Set<String> { Set(dashboardState.imdbWatchlistItems.map(\.id)) }

    func isOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        guard !dashboardState.personalCatalog.isWatched(title) else { return false }
        return dashboardState.imdbLiteBookmarks.contains { $0.title.personalTitle.matches(title) }
            || title.imdbID.map(importedWatchlistIDs.contains) == true
    }

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(
            for: title, catalog: dashboardState.personalCatalog,
            onWatchlist: title.map(isOnWatchlist) ?? false, inLibrary: inLibrary
        )
    }

    /// Add or Remove from Watchlist, then Mark Watched or Unwatched. The same on every page.
    func titleStateActions(_ title: CargoPersonalTitle?, hit: CargoIMDbLiteSearchHit? = nil) -> [RowAction] {
        guard let title else { return [] }
        var actions: [RowAction] = []
        let watched = dashboardState.personalCatalog.isWatched(title)
        if let hit = hit ?? title.watchlistHit {
            let saved = isIMDbLiteBookmarked(hit)
            // A title from the imported IMDb list is already on the Watchlist.
            if saved || !isOnWatchlist(title) {
                actions.append(RowAction(title: saved ? "Remove from Watchlist" : "Add to Watchlist") { [weak self] in
                    self?.performTitleChange(leaving: saved ? .leaveToWatch(title.listKey) : nil) {
                        try await $0.setIMDbLiteBookmark(hit, isSaved: !saved)
                    }
                })
            }
        }
        actions.append(RowAction(title: watched ? "Mark Unwatched" : "Mark Watched") { [weak self] in
            let leaving: CargoUndoAction = watched ? .leaveWatched(title.listKey) : .leaveToWatch(title.listKey)
            self?.performTitleChange(leaving: leaving) {
                try await $0.editPersonalCatalog(.setWatched(
                    title: title, episode: nil, watched: !watched, requestID: UUID()
                ))
            }
        })
        return actions
    }

    /// `leaving` hides the title from that list while the change runs.
    private func performTitleChange(
        leaving: CargoUndoAction?, _ change: @escaping @MainActor (CargoCoordinator) async throws -> Void
    ) {
        let operation: @MainActor () async -> Void = { [weak self] in
            guard let self else { return }
            do { try await change(self) } catch { NSAlert(error: error).runModal() }
        }
        if let leaving {
            undoQueue.runNow(leaving, perform: operation)
        } else {
            Task { await operation() }
        }
    }
}

extension IMDbWatchlistItem {
    func personalTitle(metadata: TMDBMetadata?) -> CargoPersonalTitle {
        let type = titleType?.lowercased() ?? ""
        let isSeries = metadata.map { $0.mediaType.rawValue == "tv" } ?? (type.contains("series") || type.contains("tv"))
            && type != "tvmovie"
        return CargoPersonalTitle(
            mediaType: isSeries ? .tv : .movie, tmdbID: metadata?.tmdbID, imdbID: id, title: title, year: year,
            posterURL: metadata?.posterURL?.absoluteString
        )
    }
}

extension LibraryItem {
    func personalTitle(metadata: TMDBMetadata?) -> CargoPersonalTitle? {
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType.rawValue) else { return nil }
        return CargoPersonalTitle(
            mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, title: title, year: year,
            posterURL: metadata.posterURL?.absoluteString
        )
    }
}
