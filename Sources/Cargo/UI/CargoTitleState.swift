import AppKit
import CargoRemoteKit

/// The action row of a Mac title page: primary, Watch Status, More.
struct CargoMacTitlePageActions {
    let primary: CargoTitleMenuItem?
    /// The primary button shows the transfer stage and runs nothing.
    let isWorking: Bool
    /// The Watch Status button: its bookmark symbol and its menu. Nil hides the button.
    let watchStatus: (symbolName: String, actions: [RowAction])?
    let more: [RowAction]
    /// The screen the primary button names. The button then opens the controls of that screen.
    var playingOn: CargoRemotePlayerState? = nil
}

/// The stamp of the state a title index was built from.
struct CargoTitleIndexStamp: Equatable {
    let lastUpdated: Date
    let catalogEntries: Int
    let saved: Int
    let imported: Int
    let library: Int
    let pendingTrash: Int
    let trashed: Int
    let subscriptions: Int
    let playbackProgress: Int
    /// A job changing stage changes the marks of its title, so the jobs are part of the stamp.
    let externalJobs: [CargoRemoteExternalJob]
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
            trashed: state.personalCatalog.entries.filter { $0.trashedAt != nil }.count,
            subscriptions: state.subscriptions.count, playbackProgress: state.playbackProgress.count,
            externalJobs: dashboardExternalJobs
        )
        if let cache = titleIndexCache, cache.stamp == stamp { return cache.index }
        let index = state.titleStateIndex(
            pendingLibraryTrash: dashboardPendingLibraryTrash, externalJobs: dashboardExternalJobs
        )
        titleIndexCache = (stamp, index)
        return index
    }

    func titleState(for title: CargoPersonalTitle?) -> CargoTitleState? {
        title?.ref.map { titleIndex.state(for: $0) }
    }

    func titleState(for ref: CargoTitleRef) -> CargoTitleState? {
        titleIndex.state(for: ref)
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
        // A film list shows every film, watched ones too.
        if hit.rankLabel != nil { return true }
        guard let state = titleState(for: hit.personalTitle) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .discover, showWatched: showWatched)
    }

    /// The one title menu as row actions. Names, order and eligibility come from `CargoTitleMenu`. The page
    /// supplies the actions only it can run (Open, Play, Get, Share, Follow, Trash). `named` builds an action
    /// from the menu item, so the page never writes the name (Follow or Unfollow). Watchlist, Dismiss,
    /// Watched, Not Interested, Log Another Watch and Keep Forever run here. Watch Status is a submenu. `libraryItemID` tells the menu about a file the state does not know.
    func titleMenu(
        for title: CargoPersonalTitle?, hit: CargoIMDbLiteSearchHit? = nil, libraryItemID: String? = nil,
        cleanup: CargoCleanupReport? = nil,
        supplied: [CargoTitleAction: [RowAction]] = [:],
        named: [CargoTitleAction: (CargoTitleMenuItem) -> RowAction] = [:]
    ) -> [RowAction] {
        guard let title, var state = titleState(for: title) else {
            return CargoTitleAction.allCases.flatMap { supplied[$0] ?? [] }
        }
        if state.libraryItemIDs.isEmpty, let libraryItemID { state.libraryItemIDs = [libraryItemID] }
        let sections = CargoTitleMenu.sections(
            for: state, extensionActions: titleExtensionActions(for: state), cleanup: cleanup ?? dashboardLibraryCleanup
        )
        return rowActions(sections, title: title, state: state, hit: hit, supplied: supplied, named: named)
    }

    /// The action row of a title page on the Mac, from `CargoTitleMenu.pageRow`: the primary item for the
    /// page's main button, the Watch Status button and its menu, and the More menu as row actions. `handlers` are the actions
    /// only the page can run. An action with no handler is not offered. The menu item names come from the
    /// package. `stage` is the transfer stage the page found, and `playTitle` names what Play starts.
    func titlePageActions(
        for title: CargoPersonalTitle?, hit: CargoIMDbLiteSearchHit? = nil, libraryItemID: String? = nil,
        stage: CargoTitleStage = .none, playTitle: String? = nil,
        handlers: [CargoTitleAction: @MainActor () -> Void]
    ) -> CargoMacTitlePageActions {
        // Open and Trash have no place on the page: the page is the open title. The artwork plays the trailer.
        var supported = Set(CargoTitleAction.allCases)
        supported.subtract([.open, .trash, .startOver, .watchTrailer])
        guard let title, var state = titleState(for: title) else {
            // No identity yet: the page can still offer Get.
            return CargoMacTitlePageActions(primary: CargoTitleMenu.search, isWorking: false, watchStatus: nil, more: [])
        }
        if state.libraryItemIDs.isEmpty, let libraryItemID { state.libraryItemIDs = [libraryItemID] }
        if state.stage == .none { state.stage = stage }
        let row = CargoTitleMenu.pageRow(
            for: state, supported: supported, playTitle: playTitle,
            extensionActions: titleExtensionActions(for: state), cleanup: dashboardLibraryCleanup,
            playingOn: CargoScreenList.playingScreen(for: state, among: screenPlayers, excluding: nil)
        )
        var supplied: [CargoTitleAction: [RowAction]] = [:]
        for item in row.more.flatMap(\.items) {
            if let handler = handlers[item.action] {
                supplied[item.action] = [RowAction(title: item.title, handler: handler)]
            }
        }
        let watchStatus = row.watchStatus.flatMap { section -> (symbolName: String, actions: [RowAction])? in
            let actions = rowActions([section], title: title, state: state, hit: hit, supplied: supplied, flat: true)
            return actions.isEmpty ? nil : (section.symbolName ?? "bookmark", actions)
        }
        return CargoMacTitlePageActions(
            primary: row.primary, isWorking: row.isWorking, watchStatus: watchStatus,
            more: rowActions(row.more, title: title, state: state, hit: hit, supplied: supplied),
            playingOn: row.playingOn
        )
    }

    /// What Play starts for a Library item, by the rule every platform uses.
    func nextUp(for item: LibraryItem) -> CargoNextUp {
        let state = dashboardState
        return CargoRemoteSnapshot.nextUp(
            for: CargoRemoteKit.CargoRemoteLibraryItem(item, metadata: state.metadata[item.id]),
            playbackProgress: Array(state.playbackProgress.values), personalCatalog: state.personalCatalog
        )
    }

    /// Where a title is on its way to the Library, by the rule the resident serves to every client.
    func titleStage(for hit: CargoIMDbLiteSearchHit) -> CargoTitleStage {
        let state = dashboardState
        return CargoRemoteSnapshot.stage(
            title: hit.title, year: hit.year, imdbID: hit.imdbID, mediaType: hit.mediaType,
            libraryItemID: hit.libraryItemID,
            library: state.libraryItems.map { CargoRemoteKit.CargoRemoteLibraryItem($0, metadata: state.metadata[$0.id]) },
            syncJobs: state.localJobs.map {
                CargoRemoteKit.CargoRemoteSyncJob($0, displayName: LibraryOrganizer.displayTitle(for: $0.name))
            },
            transfers: state.transfers.map {
                CargoRemoteKit.CargoRemoteTransfer($0, displayName: LibraryOrganizer.displayTitle(for: $0.name))
            },
            watchlist: [],
            externalJobs: dashboardExternalJobs,
            tmdbID: hit.tmdbID
        )
    }

    private func rowActions(
        _ sections: [CargoTitleMenuSection], title: CargoPersonalTitle, state: CargoTitleState,
        hit: CargoIMDbLiteSearchHit?, supplied: [CargoTitleAction: [RowAction]],
        named: [CargoTitleAction: (CargoTitleMenuItem) -> RowAction] = [:], flat: Bool = false
    ) -> [RowAction] {
        var actions: [RowAction] = []
        for section in sections {
            var rows: [RowAction] = []
            for item in section.items {
                if let supplied = supplied[item.action] {
                    rows += supplied
                } else if let make = named[item.action] {
                    rows.append(make(item))
                } else if let row = stateAction(item, title: title, state: state, hit: hit) {
                    rows.append(row)
                }
            }
            guard !rows.isEmpty else { continue }
            // `flat` lists a submenu's items in place, for the menu of the Watch Status button.
            if let name = section.title, !flat {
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
        case .dismiss:
            return RowAction(title: item.title) { [weak self] in
                self?.performTitleChange(leaving: .leaveToWatch(title.listKey)) {
                    try await $0.editPersonalCatalog(.setDismissed(title: title, dismissed: true))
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
        case .extensionAction:
            guard let action = item.extensionAction else { return nil }
            return RowAction(title: item.title) { [weak self] in
                self?.presentExtensionAction(action, title: title)
            }
        case .fixMatch:
            guard let itemID = state.libraryItemIDs.first else { return nil }
            return RowAction(title: item.title) { [weak self] in
                self?.presentFixMatch(libraryItemID: itemID)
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
    func titleStateIndex(
        pendingLibraryTrash: [CargoLibraryTrashRequest], externalJobs: [CargoRemoteExternalJob] = []
    ) -> CargoTitleStateIndex {
        func kitMetadata(_ meta: TMDBMetadata) -> CargoRemoteKit.CargoRemoteTitleMetadata {
            CargoRemoteKit.CargoRemoteTitleMetadata(
                tmdbID: meta.tmdbID, imdbID: meta.imdbID, mediaType: meta.mediaType.rawValue, posterURL: nil,
                overview: nil, rating: nil, externalURL: "", episodeCounts: meta.episodeCounts,
                showStatus: meta.showStatus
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
            // Follow and Resume read these. Without them the Mac menu says Follow for a followed series.
            subscriptions: subscriptions.map(CargoRemoteSubscription.init),
            playbackProgress: playbackProgress.values.sorted { $0.id < $1.id },
            pendingLibraryTrash: pendingLibraryTrash, seriesMetadata: seriesStatusMetadata, externalJobs: externalJobs
        )
    }

    /// Every cached series with a TMDB status, so the title state knows ended and returning series
    /// beyond the Library and the Watchlist.
    var seriesStatusMetadata: [CargoRemoteKit.CargoRemoteTitleMetadata] {
        metadata.values.compactMap { meta -> CargoRemoteKit.CargoRemoteTitleMetadata? in
            guard meta.mediaType == .tv, meta.showStatus != nil else { return nil }
            return CargoRemoteKit.CargoRemoteTitleMetadata(
                tmdbID: meta.tmdbID, imdbID: meta.imdbID, mediaType: meta.mediaType.rawValue, posterURL: nil,
                overview: nil, rating: nil, externalURL: "", episodeCounts: meta.episodeCounts,
                showStatus: meta.showStatus
            )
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
        // A video has no TMDB match. The video ID is its identity.
        if kind == .video { return videoID.map { .video(id: $0, title: title) } }
        guard let metadata, let mediaType = CargoIMDbLiteMediaType(rawValue: metadata.mediaType.rawValue) else { return nil }
        return CargoPersonalTitle(
            mediaType: mediaType, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, title: title, year: year,
            posterURL: metadata.posterURL?.absoluteString
        )
    }
}
