import AppKit
import CargoRemoteKit

/// The stamp of the state a title index was built from.
struct CargoTitleIndexStamp: Equatable {
    let lastUpdated: Date
    let catalogEntries: Int
    let saved: Int
    let imported: Int
    let library: Int
    let pendingTrash: Int
    let trashed: Int
}

/// Title state for the Mac. The rules live in `CargoRemoteKit`; this feeds them the Mac's own state and runs
/// the actions the one title menu offers.
extension CargoCoordinator {
    /// The index of the current state. It is cached until the state changes.
    private var titleIndex: CargoTitleStateIndex {
        let state = dashboardState
        let stamp = CargoTitleIndexStamp(
            lastUpdated: state.lastUpdated, catalogEntries: state.personalCatalog.entries.count,
            saved: state.imdbLiteBookmarks.count, imported: state.imdbWatchlistItems.count,
            library: state.libraryItems.count, pendingTrash: dashboardPendingLibraryTrash.count,
            trashed: state.personalCatalog.entries.filter { $0.trashedAt != nil }.count
        )
        if let cache = titleIndexCache, cache.stamp == stamp { return cache.index }
        let index = state.titleStateIndex(pendingLibraryTrash: dashboardPendingLibraryTrash)
        titleIndexCache = (stamp, index)
        return index
    }

    func titleState(for title: CargoPersonalTitle?) -> CargoTitleState? {
        title?.ref.map { titleIndex.state(for: $0) }
    }

    func isOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        titleState(for: title)?.onWatchlist == true
    }

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(for: titleState(for: title), inLibrary: inLibrary)
    }

    /// The Watchlist hides what the shared visibility rule hides: titles in the trash queue and trashed titles.
    func isVisibleOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        guard let state = titleState(for: title) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .watchlist)
    }

    /// Discover hides what the shared visibility rule hides. The state is live, so a title leaves at once.
    func isVisibleInDiscover(_ hit: CargoIMDbLiteSearchHit, showWatched: Bool) -> Bool {
        guard let state = titleState(for: hit.personalTitle) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .discover, showWatched: showWatched)
    }

    /// The one title menu as row actions. Names, order and eligibility come from `CargoTitleMenu`. The page
    /// supplies the actions only it can run (Open, Play, Get, Share, Follow, Trash). Watchlist, Watched,
    /// Not Interested, Log Another Watch and Keep Forever run here. Watch Status is a submenu. `libraryItemID` tells the menu about a file the state does not know.
    func titleMenu(
        for title: CargoPersonalTitle?, hit: CargoIMDbLiteSearchHit? = nil, libraryItemID: String? = nil,
        cleanup: CargoCleanupReport? = nil,
        supplied: [CargoTitleAction: [RowAction]] = [:]
    ) -> [RowAction] {
        guard let title, var state = titleState(for: title) else {
            return CargoTitleAction.allCases.flatMap { supplied[$0] ?? [] }
        }
        if state.libraryItemIDs.isEmpty, let libraryItemID { state.libraryItemIDs = [libraryItemID] }
        let sections = CargoTitleMenu.sections(for: state, cleanup: cleanup ?? dashboardLibraryCleanup)
        return rowActions(sections, title: title, state: state, hit: hit, supplied: supplied)
    }

    /// The action row of a title page on the Mac, from `CargoTitleMenu.pageActions`: the primary item
    /// for the page's main button and the More menu as row actions. `handlers` are the actions only the
    /// page can run. An action with no handler is not offered. The menu item names come from the package.
    func titlePageActions(
        for title: CargoPersonalTitle?, hit: CargoIMDbLiteSearchHit? = nil, libraryItemID: String? = nil,
        handlers: [CargoTitleAction: @MainActor () -> Void]
    ) -> (primary: CargoTitleMenuItem?, more: [RowAction]) {
        // Open and Trash have no place on the page: the page is the open title.
        var supported = Set(CargoTitleAction.allCases)
        supported.subtract([.open, .trash, .startOver])
        if handlers[.watchTrailer] == nil { supported.remove(.watchTrailer) }
        guard let title, var state = titleState(for: title) else {
            // No identity yet: the page can still offer Get and the trailer.
            let trailer = handlers[.watchTrailer].map {
                [RowAction(title: CargoTitleMenu.watchTrailer.title, handler: $0)]
            }
            return (CargoTitleMenu.get, trailer ?? [])
        }
        if state.libraryItemIDs.isEmpty, let libraryItemID { state.libraryItemIDs = [libraryItemID] }
        let page = CargoTitleMenu.pageActions(for: state, supported: supported, cleanup: dashboardLibraryCleanup)
        var supplied: [CargoTitleAction: [RowAction]] = [:]
        for item in page.more.flatMap(\.items) {
            if let handler = handlers[item.action] {
                supplied[item.action] = [RowAction(title: item.title, handler: handler)]
            }
        }
        return (page.primary, rowActions(page.more, title: title, state: state, hit: hit, supplied: supplied))
    }

    private func rowActions(
        _ sections: [CargoTitleMenuSection], title: CargoPersonalTitle, state: CargoTitleState,
        hit: CargoIMDbLiteSearchHit?, supplied: [CargoTitleAction: [RowAction]]
    ) -> [RowAction] {
        var actions: [RowAction] = []
        for section in sections {
            var rows: [RowAction] = []
            for item in section.items {
                if let supplied = supplied[item.action] {
                    rows += supplied
                } else if let row = stateAction(item, title: title, state: state, hit: hit) {
                    rows.append(row)
                }
            }
            guard !rows.isEmpty else { continue }
            if let name = section.title {
                rows = [RowAction(title: name, children: rows) {}]
            }
            // One separator between sections, as on every platform.
            if !actions.isEmpty { rows[0].isSeparatorBefore = true }
            actions += rows
        }
        return actions
    }

    private func stateAction(
        _ item: CargoTitleMenuItem, title: CargoPersonalTitle, state: CargoTitleState, hit: CargoIMDbLiteSearchHit?
    ) -> RowAction? {
        switch item.action {
        case .watchlist:
            guard let hit = hit ?? title.watchlistHit else { return nil }
            let saved = isIMDbLiteBookmarked(hit)
            return RowAction(title: item.title) { [weak self] in
                self?.performTitleChange(leaving: saved ? .leaveToWatch(title.listKey) : nil) {
                    try await $0.setIMDbLiteBookmark(hit, isSaved: !saved)
                }
            }
        case .watched:
            return RowAction(title: item.title) { [weak self] in
                let leaving: CargoUndoAction = state.isWatched ? .leaveWatched(title.listKey) : .leaveToWatch(title.listKey)
                self?.performTitleChange(leaving: leaving) {
                    try await $0.editPersonalCatalog(.setWatched(
                        title: title, episode: nil, watched: !state.isWatched, requestID: UUID()
                    ))
                }
            }
        case .notInterested:
            return RowAction(title: item.title) { [weak self] in
                self?.performTitleChange(leaving: state.isNotInterested ? nil : .leaveToWatch(title.listKey)) {
                    try await $0.editPersonalCatalog(.setNotInterested(
                        title: title, notInterested: !state.isNotInterested, requestID: UUID()
                    ))
                }
            }
        case .logAnotherWatch:
            return RowAction(title: item.title) { [weak self] in
                self?.performTitleChange(leaving: nil) {
                    try await $0.editPersonalCatalog(.recordRewatch(title: title, episode: nil, requestID: UUID()))
                }
            }
        case .keep:
            return RowAction(title: item.title) { [weak self] in
                self?.performTitleChange(leaving: nil) {
                    try await $0.editPersonalCatalog(.setKeepForever(title: title, keep: !state.isKept))
                }
            }
        default:
            return nil
        }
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

extension CargoState {
    /// The Mac's state in the Kit types the title rules read. Library items carry only what identity needs.
    func titleStateIndex(pendingLibraryTrash: [CargoLibraryTrashRequest]) -> CargoTitleStateIndex {
        func kitMetadata(_ meta: TMDBMetadata) -> CargoRemoteKit.CargoRemoteTitleMetadata {
            CargoRemoteKit.CargoRemoteTitleMetadata(
                tmdbID: meta.tmdbID, imdbID: meta.imdbID, mediaType: meta.mediaType.rawValue, posterURL: nil,
                overview: nil, rating: nil, externalURL: "", episodeCounts: [:]
            )
        }
        let imported = imdbWatchlistItems.map { item in
            CargoRemoteKit.CargoRemoteWatchlistItem(
                id: item.id, title: item.title, year: item.year, titleType: item.titleType, addedAt: item.addedAt,
                metadata: metadata[item.id].map(kitMetadata)
            )
        }
        let library = libraryItems.map { item in
            CargoRemoteKit.CargoRemoteLibraryItem(
                id: item.id, kind: item.kind.twin(), title: item.title, year: item.year,
                relativePath: "", sizeBytes: 0, addedAt: item.addedAt, seasonCount: 0, episodeCount: 0, episodes: [:],
                metadata: metadata[item.id].map(kitMetadata)
            )
        }
        return CargoTitleStateIndex(
            personalCatalog: personalCatalog, saved: imdbLiteBookmarks, importedWatchlist: imported, library: library,
            pendingLibraryTrash: pendingLibraryTrash
        )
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
        // A video has no TMDB match. The video ID is its identity.
        if kind == .video { return videoID.map { .video(id: $0, title: title) } }
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType.rawValue) else { return nil }
        return CargoPersonalTitle(
            mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, title: title, year: year,
            posterURL: metadata.posterURL?.absoluteString
        )
    }
}
