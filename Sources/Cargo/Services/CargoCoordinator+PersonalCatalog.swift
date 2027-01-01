import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    func editPersonalCatalog(_ change: CargoPersonalCatalogChange) async throws {
        if try await executeRemoteIfNeeded(.editPersonalCatalog(change)) { return }
        try await applyPersonalCatalogChangeLoadingEpisodes(change)
    }

    /// Marking a whole series watched needs its aired episodes from TMDB first.
    func applyPersonalCatalogChangeLoadingEpisodes(_ change: CargoPersonalCatalogChange) async throws {
        var episodes: [CargoPersonalEpisode] = []
        if case .setWatched(let title, nil, true, _) = change, title.mediaType == .tv {
            episodes = try await airedEpisodes(of: title)
        }
        try applyPersonalCatalogChange(change, airedEpisodes: episodes)
    }

    private func airedEpisodes(of title: CargoPersonalTitle) async throws -> [CargoPersonalEpisode] {
        let unavailable = CargoRemoteAPIError.commandFailed("Cargo could not load the episodes. Check TMDB and try again.")
        guard let tmdbID = title.tmdbID ?? title.imdbID.flatMap({ state.metadata[$0]?.tmdbID }) else { throw unavailable }
        let controller = CargoRemoteController(coordinator: self)
        let seasons = try await controller.imdbLiteTitle(for: .tmdb(.tv, tmdbID), mustBeFresh: true).seasonSummaries ?? []
        var result: [CargoPersonalEpisode] = []
        for season in seasons where season.seasonNumber > 0 {
            result += try await controller.imdbLiteSeason(tmdbID: tmdbID, season: season.seasonNumber, mustBeFresh: true).episodes
                .filter(\.isAired)
                .map { CargoPersonalEpisode(season: $0.seasonNumber, episode: $0.episodeNumber, name: String($0.title.prefix(300))) }
        }
        guard !result.isEmpty else { throw unavailable }
        return result
    }

    func applyPersonalCatalogChange(
        _ change: CargoPersonalCatalogChange, airedEpisodes: [CargoPersonalEpisode] = [], now: Date = Date()
    ) throws {
        var nextState = state
        try Self.apply(change, airedEpisodes: airedEpisodes, to: &nextState, now: now)
        guard nextState.personalCatalog != state.personalCatalog
                || nextState.imdbLiteBookmarks != state.imdbLiteBookmarks else { return }
        nextState.lastUpdated = now
        try store.replace(with: nextState)
        state = nextState
    }

    static func apply(
        _ change: CargoPersonalCatalogChange, airedEpisodes: [CargoPersonalEpisode] = [],
        source: CargoViewingEvent.Source = .manual, to state: inout CargoState, now: Date = Date()
    ) throws {
        var catalog = state.personalCatalog
        switch change {
        case .setWatched(let target, let episode, let watched, let requestID):
            let title = try validatedWatchTarget(target, episode: episode)
            if catalog.viewingHistory.contains(where: { $0.id == requestID }) { return }
            var entry = catalog.editableEntry(title: title, episode: episode, now: now)
            if episode == nil { entry.title = entry.title.withPoster(state.knownPoster(for: entry.title)) }
            if watched && entry.isWatched != true {
                catalog.recordWatch(title: entry.title, episode: episode, id: requestID, source: source, now: now)
            }
            entry.isWatched = watched
            if watched { entry.isNotInterested = nil; entry.notInterestedAt = nil }
            catalog.save(entry)
            if watched { catalog.clearNotInterested(title, now: now) }
            if title.mediaType == .tv {
                if episode != nil {
                    // One unwatched episode means the series is no longer watched.
                    if !watched { catalog.clearWatchedSeries(title, now: now) }
                } else if watched {
                    for aired in airedEpisodes {
                        var item = catalog.editableEntry(title: entry.title, episode: aired, now: now)
                        item.isWatched = true
                        catalog.save(item)
                    }
                } else {
                    catalog.entries.removeAll { $0.episode != nil && $0.title.matches(title) }
                }
            }
            if watched && episode == nil {
                state.imdbLiteBookmarks.removeAll { $0.title.personalTitle.matches(title) }
            }

        case .setNotInterested(let target, let notInterested, _):
            // The same flag again changes nothing, so a retry is safe.
            let title = try validatedWatchTarget(target, episode: nil).withPoster(state.knownPoster(for: target))
            guard catalog.setNotInterested(title, notInterested, now: now) else { return }
            // Not Interested excludes the Watchlist.
            if notInterested { state.imdbLiteBookmarks.removeAll { $0.title.personalTitle.matches(title) } }

        case .recordRewatch(let target, let episode, let requestID):
            let title = try validatedWatchTarget(target, episode: episode)
            if catalog.viewingHistory.contains(where: { $0.id == requestID }) { return }
            var entry = catalog.editableEntry(title: title, episode: episode, now: now)
            catalog.recordWatch(title: entry.title, episode: episode, id: requestID, source: source, now: now)
            entry.isWatched = true
            catalog.save(entry)

        case .removeViewingEvent(let id):
            guard let index = catalog.viewingHistory.firstIndex(where: { $0.id == id }) else { return }
            let event = catalog.viewingHistory.remove(at: index)
            if var entry = catalog.entry(for: event.title, episode: event.episode),
               !catalog.viewingHistory.contains(where: { entry.matches(title: $0.title, episode: $0.episode) }),
               entry.isWatched == true {
                entry.isWatched = false
                entry.updatedAt = now
                catalog.save(entry)
                // Removing a whole-series watch also unmarks its episodes without their own watch.
                if event.episode == nil && event.title.mediaType == .tv {
                    let history = catalog.viewingHistory
                    catalog.entries.removeAll { item in
                        item.episode != nil && item.title.matches(event.title)
                            && !history.contains { item.matches(title: $0.title, episode: $0.episode) }
                    }
                }
            }

        case .setViewingEventDate(let id, let watchedAt):
            // A correction changes one event only. Watched state, other watches and the Library stay.
            guard CargoViewingEvent.isValidDate(watchedAt, now: now) else {
                throw CargoRemoteAPIError.badRequest("Choose a watch date between 1900 and now.")
            }
            guard catalog.viewingHistory.contains(where: { $0.id == id }) else {
                throw CargoRemoteAPIError.badRequest("Cargo has no viewing entry with that ID.")
            }
            catalog.setViewingEventDate(id: id, watchedAt: watchedAt)

        case .setKeepForever(let target, let keep):
            guard let title = target.validated() else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or a series with an IMDb or TMDB ID.")
            }
            catalog.setKeepForever(title, keep)

        case .setDismissed(let target, let dismissed):
            // Dismiss hides the imported IMDb row in Cargo. The IMDb list and the Library do not change.
            guard let title = target.validated() else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or a series with an IMDb or TMDB ID.")
            }
            catalog.setDismissed(title, at: dismissed ? now : nil)

        case .setViewingNote(let target, let note):
            guard let title = target.validated() else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or a series with an IMDb or TMDB ID.")
            }
            if let note, note.count > CargoViewingDiary.maxNoteLength * 4 {
                throw CargoRemoteAPIError.badRequest("Keep the note to one short line.")
            }
            catalog.setViewingNote(title, note)
        }
        state.personalCatalog = catalog
    }

    private static func validatedWatchTarget(
        _ source: CargoPersonalTitle, episode: CargoPersonalEpisode?
    ) throws -> CargoPersonalTitle {
        guard let title = source.validated() else {
            throw CargoRemoteAPIError.badRequest("Choose a movie or series with an IMDb or TMDB ID.")
        }
        guard (title.mediaType == .movie && episode == nil) || (title.mediaType == .tv && episode?.isValid != false) else {
            throw CargoRemoteAPIError.badRequest("Choose a movie, a series or a TV episode.")
        }
        return title
    }
}

extension CargoState {
    /// True when an imported IMDb Watchlist row (the resident list or a client list) holds the title.
    func hasImportedRow(for title: CargoPersonalTitle) -> Bool {
        (imdbWatchlistItems + clientWatchlists.values.flatMap(\.items)).contains { item in
            item.personalTitle(metadata: metadata[item.id]).matches(title)
        }
    }

    /// A poster Cargo already has for this title, so the Watched list can show it.
    func knownPoster(for title: CargoPersonalTitle) -> String? {
        if let bookmark = imdbLiteBookmarks.first(where: { $0.title.personalTitle.matches(title) }),
           let poster = bookmark.title.posterURL { return poster }
        return metadata.values.first {
            $0.mediaType.rawValue == title.mediaType.rawValue
                && ($0.tmdbID == title.tmdbID || (title.imdbID != nil && $0.imdbID == title.imdbID))
        }?.posterURL?.absoluteString
    }
}

private extension CargoPersonalCatalog {
    func editableEntry(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, now: Date) -> CargoPersonalMediaEntry {
        let related = entries.filter { $0.matches(title: title, episode: episode) }
            .sorted { $0.updatedAt > $1.updatedAt }
        let canonical = related.reduce(title) { $0.merging($1.title) }
        return CargoPersonalMediaEntry(
            title: canonical, episode: episode, isWatched: related.compactMap(\.isWatched).first, updatedAt: now,
            isNotInterested: related.compactMap(\.isNotInterested).first,
            notInterestedAt: related.compactMap(\.notInterestedAt).first,
            trashedAt: related.compactMap(\.trashedAt).first,
            dismissedAt: related.compactMap(\.dismissedAt).first
        )
    }

    mutating func save(_ entry: CargoPersonalMediaEntry) {
        entries.removeAll { $0.matches(title: entry.title, episode: entry.episode) }
        if entry.holdsRecord {
            entries.append(entry)
        }
    }

    /// Watching any part of a title ends Not Interested.
    mutating func clearNotInterested(_ title: CargoPersonalTitle, now: Date) {
        guard var series = entry(for: title), series.isNotInterested == true else { return }
        series.isNotInterested = nil
        series.notInterestedAt = nil
        series.updatedAt = now
        save(series)
    }

    mutating func clearWatchedSeries(_ title: CargoPersonalTitle, now: Date) {
        guard var series = entry(for: title), series.isWatched == true else { return }
        series.isWatched = false
        series.updatedAt = now
        save(series)
    }

    mutating func recordWatch(
        title: CargoPersonalTitle, episode: CargoPersonalEpisode?, id: UUID,
        source: CargoViewingEvent.Source, now: Date
    ) {
        viewingHistory.insert(
            CargoViewingEvent(id: id, title: title, episode: episode, watchedAt: now, source: source), at: 0
        )
    }
}
