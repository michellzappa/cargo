import Foundation

/// One rule for whether a title shows in a list. The resident applies it to Discover lists, so every
/// client gets the same result. Clients apply it to lists they build themselves.
public enum CargoTitleVisibility {
    /// Where a title shows.
    public enum Context: String, Codable, CaseIterable, Sendable {
        /// Discover rows, genre and service grids, trending, new, and More Like This.
        case discover
        /// Search results.
        case search
        case library
        case watchlist
        case history
    }

    /// Discover hides Not Interested titles always, and watched titles unless `showWatched` is on.
    /// The Watchlist hides titles in the library trash queue, titles trashed and not saved again, and
    /// imported IMDb rows the person dismissed.
    /// The Library hides titles waiting in the library trash queue (even when held by a Theater link).
    /// Every other context shows everything.
    ///
    /// A movie is watched when the person marked it watched. A series is watched when the person marked the
    /// whole series watched, or when it has ended and the person watched every episode it has
    /// (`CargoSeriesProgress.isWatchedToEnd`). A returning series stays visible. A series in progress stays
    /// visible and carries an "Up to S3E4" badge.
    public static func isVisible(_ state: CargoTitleState, in context: Context, showWatched: Bool = false) -> Bool {
        // The Watchlist hides a title that waits for the trash, went to the trash and was not saved again,
        // is Not Interested, or has a dismissed imported row and no Cargo save.
        if context == .watchlist { return !state.isHiddenFromWatchlist }
        if context == .library { return !state.isTrashPending }
        guard context == .discover else { return true }
        if state.isNotInterested { return false }
        if state.isWatched || state.series?.isWatchedToEnd == true, !showWatched { return false }
        return true
    }

    /// True while a library item has no pending Trash request (matches unmatched titles and videos too).
    public static func isVisibleInLibrary(itemID: String, pendingLibraryTrash: [CargoLibraryTrashRequest]) -> Bool {
        !pendingLibraryTrash.contains { $0.libraryItemID == itemID }
    }

    /// Hide Watched hides watched titles and series with all known episodes watched.
    /// A series stays visible when it has an unwatched library episode or metadata lists episodes it lacks.
    static func showsWhenHidingWatched(
        _ state: CargoTitleState, for item: CargoRemoteLibraryItem,
        isEpisodeWatched: (CargoEpisodeKey) -> Bool
    ) -> Bool {
        guard item.kind == .show else { return !state.isWatched }

        let episodes = item.episodes.filter { $0.key > 0 }.flatMap { season, numbers in
            numbers.filter { $0 > 0 }.map { CargoEpisodeKey(season: season, episode: $0) }
        }
        let expectedBySeason = item.metadata?.episodeCounts.filter { $0.key > 0 && $0.value > 0 } ?? [:]
        let libraryCoversKnownEpisodes = !expectedBySeason.contains { season, expected in
            Set(item.episodes[season, default: []].filter { (1...expected).contains($0) }).count < expected
        }
        let watchedEpisodeCount = state.series?.episodesWatched ?? 0
        let couldBeFullyWatched = !episodes.isEmpty && libraryCoversKnownEpisodes
            && watchedEpisodeCount >= episodes.count
        let shouldCheckEpisodes = state.isWatched || couldBeFullyWatched
        let hasUnwatchedEpisodes = shouldCheckEpisodes && episodes.contains { !isEpisodeWatched($0) }

        if hasUnwatchedEpisodes { return true }
        return !state.isWatched && !couldBeFullyWatched
    }

    /// Reads the current audience's shared title and episode state from the resident snapshot.
    public static func showsWhenHidingWatched(_ item: CargoRemoteLibraryItem, snapshot: CargoRemoteSnapshot) -> Bool {
        guard let ref = item.ref else { return true }
        let state = snapshot.titleState(for: ref)
        return showsWhenHidingWatched(state, for: item) { snapshot.isWatched(item, episode: $0) }
    }

    /// Drops the hidden items of a list. Items with no valid ref stay.
    public static func filter<Item>(
        _ items: [Item], in context: Context, showWatched: Bool = false,
        ref: (Item) -> CargoTitleRef?, state: (CargoTitleRef) -> CargoTitleState
    ) -> [Item] {
        guard context == .discover || context == .watchlist || context == .library else { return items }
        return items.filter { item in
            guard let ref = ref(item) else { return true }
            return isVisible(state(ref), in: context, showWatched: showWatched)
        }
    }
}

extension CargoRemoteSnapshot {
    /// Library items not waiting in the Trash queue (including items held by Theater shares).
    public var visibleLibrary: [CargoRemoteLibraryItem] {
        guard !pendingLibraryTrash.isEmpty else { return library }
        let pending = Set(pendingLibraryTrash.map(\.libraryItemID))
        return library.filter { !pending.contains($0.id) }
    }
}

/// One small mark on a title. The registry for the badges on Mac, iPhone and Apple TV.
public enum CargoTitleBadge: Equatable, Sendable {
    case watched(Date?)
    case notInterested
    case onWatchlist
    case inLibrary
    /// A series in progress, such as "S03E04".
    case upTo(String)
    case stage(String)

    public var label: String {
        switch self {
        case .watched(let date):
            guard let date else { return CargoStatusLabel.watched.text }
            return "\(CargoStatusLabel.watched.text) \(date.formatted(date: .abbreviated, time: .omitted))"
        case .notInterested: return CargoStatusLabel.notInterested.text
        case .onWatchlist: return CargoStatusLabel.onWatchlist.text
        case .inLibrary: return CargoPipelineStep.inLibrary.label.text
        case .upTo(let episode): return "Up to \(episode)"
        case .stage(let text): return text
        }
    }

    public var symbolName: String {
        switch self {
        case .watched: "checkmark.circle.fill"
        case .notInterested: "eye.slash.fill"
        case .onWatchlist: "bookmark.fill"
        case .inLibrary: "film.stack"
        case .upTo: "play.circle"
        case .stage: "arrow.down.circle"
        }
    }
}

extension CargoTitleState {
    /// The badges of a title, most important first. Watched wins over On Watchlist.
    /// Search shows the watched date. Every context shows the Not Interested mark outside Discover.
    public var badges: [CargoTitleBadge] {
        var result: [CargoTitleBadge] = []
        if isWatched {
            result.append(.watched(watchedAt))
        } else if isNotInterested {
            result.append(.notInterested)
        } else if onWatchlist {
            result.append(.onWatchlist)
        }
        if !isWatched, let label = series?.upToLabel, (series?.episodesWatched ?? 0) > 0 { result.append(.upTo(label)) }
        if isInLibrary { result.append(.inLibrary) }
        switch stage {
        case .none, .ready: break
        default: if let badge = stage.badge { result.append(.stage(badge.text)) }
        }
        return result
    }
}
