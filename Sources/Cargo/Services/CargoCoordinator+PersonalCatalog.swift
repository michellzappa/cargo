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
        if case .setWatched(let title, nil, true, _, _) = change, title.mediaType == .tv {
            episodes = try await airedEpisodes(of: title)
        }
        try applyPersonalCatalogChange(change, airedEpisodes: episodes)
    }

    private func airedEpisodes(of title: CargoPersonalTitle) async throws -> [CargoPersonalEpisode] {
        let unavailable = CargoRemoteAPIError.commandFailed("Cargo could not load the episodes. Check TMDB and try again.")
        guard let tmdbID = title.tmdbID ?? title.imdbID.flatMap({ state.metadata[$0]?.tmdbID }) else { throw unavailable }
        let controller = CargoRemoteController(coordinator: self)
        let seasons = try await controller.imdbLiteTitle(for: .tmdb(.tv, tmdbID)).seasonSummaries ?? []
        var result: [CargoPersonalEpisode] = []
        for season in seasons where season.seasonNumber > 0 {
            result += try await controller.imdbLiteSeason(tmdbID: tmdbID, season: season.seasonNumber).episodes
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
        case .setWatched(let target, let episode, let watched, let requestID, let requested):
            let title = try validatedWatchTarget(target, episode: episode)
            if catalog.viewingHistory.contains(where: { $0.id == requestID }) { return }
            let audience = try Self.validatedAudience(requested)
            // Marking watched with no audience means Me. Unmarking with none clears every audience.
            let marking = audience ?? .me
            var entry = catalog.editableEntry(title: title, episode: episode, now: now)
            if episode == nil { entry.title = entry.title.withPoster(state.knownPoster(for: entry.title)) }
            if watched {
                if !entry.audiences.contains(marking) {
                    catalog.recordWatch(title: entry.title, episode: episode, id: requestID, source: source, audience: marking, now: now)
                }
                entry.markWatched(by: marking)
            } else {
                entry.clearWatched(by: audience)
            }
            if watched { entry.isNotInterested = nil; entry.notInterestedAt = nil }
            catalog.save(entry)
            if watched { catalog.clearNotInterested(title, now: now) }
            if title.mediaType == .tv {
                if episode != nil {
                    // One unwatched episode means the audience no longer watched the series.
                    if !watched { catalog.clearWatchedSeries(title, by: audience, now: now) }
                } else if watched {
                    for aired in airedEpisodes {
                        var item = catalog.editableEntry(title: entry.title, episode: aired, now: now)
                        item.markWatched(by: marking)
                        catalog.save(item)
                    }
                } else {
                    catalog.clearEpisodes(of: title, by: audience, now: now)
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

        case .recordRewatch(let target, let episode, let requestID, let requested):
            let title = try validatedWatchTarget(target, episode: episode)
            if catalog.viewingHistory.contains(where: { $0.id == requestID }) { return }
            let audience = try Self.validatedAudience(requested) ?? .me
            var entry = catalog.editableEntry(title: title, episode: episode, now: now)
            catalog.recordWatch(title: entry.title, episode: episode, id: requestID, source: source, audience: audience, now: now)
            entry.markWatched(by: audience)
            catalog.save(entry)

        case .removeViewingEvent(let id):
            guard let index = catalog.viewingHistory.firstIndex(where: { $0.id == id }) else { return }
            let event = catalog.viewingHistory.remove(at: index)
            let history = catalog.viewingHistory
            // The audience stays on an entry while another event of that audience covers it.
            func covered(_ entry: CargoPersonalMediaEntry) -> Bool {
                history.contains { $0.audience == event.audience && entry.matches(title: $0.title, episode: $0.episode) }
            }
            if var entry = catalog.entry(for: event.title, episode: event.episode),
               entry.audiences.contains(event.audience), !covered(entry) {
                entry.clearWatched(by: event.audience)
                entry.updatedAt = now
                catalog.save(entry)
                // Removing a whole-series watch also unmarks its episodes without their own watch.
                if event.episode == nil && event.title.mediaType == .tv {
                    for index in catalog.entries.indices {
                        let item = catalog.entries[index]
                        if item.episode != nil, item.title.matches(event.title), !covered(item) {
                            catalog.entries[index].clearWatched(by: event.audience)
                        }
                    }
                    catalog.entries.removeAll { $0.episode != nil && $0.title.matches(event.title) && $0.isWatched != true }
                }
            }

        case .setDefaultAudience(let target, let requested):
            guard let title = target.validated() else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or a series with an IMDb or TMDB ID.")
            }
            catalog.setDefaultAudience(try Self.validatedAudience(requested), for: title)

        case .setKeepForever(let target, let keep):
            guard let title = target.validated() else {
                throw CargoRemoteAPIError.badRequest("Choose a movie or a series with an IMDb or TMDB ID.")
            }
            catalog.setKeepForever(title, keep)

        case .setPersonName(let person, let name):
            guard person.isKnown else { throw CargoRemoteAPIError.badRequest("Choose a person in the household.") }
            var household = catalog.household
            guard let index = household.firstIndex(where: { $0.id == person }) else { break }
            household[index].name = CargoPerson.cleaned(name)
                ?? CargoPerson.defaults.first { $0.id == person }?.name ?? household[index].name
            catalog.people = household
        }
        state.personalCatalog = catalog
    }

    /// The resident accepts only the audiences it knows.
    static func validatedAudience(_ audience: CargoAudienceID?) throws -> CargoAudienceID? {
        guard let audience else { return nil }
        guard audience.isKnown else { throw CargoRemoteAPIError.badRequest("Choose me, partner or together.") }
        return audience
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
        let newest = related.first { $0.isWatched != nil }
        return CargoPersonalMediaEntry(
            title: canonical, episode: episode, isWatched: newest?.isWatched, audiences: newest?.audiences, updatedAt: now,
            isNotInterested: related.compactMap(\.isNotInterested).first,
            notInterestedAt: related.compactMap(\.notInterestedAt).first,
            trashedAt: related.compactMap(\.trashedAt).first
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

    /// One unwatched episode: the series entry loses the audience (every audience when nil).
    mutating func clearWatchedSeries(_ title: CargoPersonalTitle, by audience: CargoAudienceID?, now: Date) {
        guard var series = entry(for: title), series.isWatched == true else { return }
        series.clearWatched(by: audience)
        series.updatedAt = now
        save(series)
    }

    /// Unwatching a whole series: its episodes lose the audience (every audience when nil).
    mutating func clearEpisodes(of title: CargoPersonalTitle, by audience: CargoAudienceID?, now: Date) {
        for index in entries.indices where entries[index].episode != nil && entries[index].title.matches(title) {
            entries[index].clearWatched(by: audience)
            entries[index].updatedAt = now
        }
        entries.removeAll { $0.episode != nil && $0.title.matches(title) && $0.isWatched != true }
    }

    mutating func recordWatch(
        title: CargoPersonalTitle, episode: CargoPersonalEpisode?, id: UUID,
        source: CargoViewingEvent.Source, audience: CargoAudienceID, now: Date
    ) {
        viewingHistory.insert(
            CargoViewingEvent(id: id, title: title, episode: episode, watchedAt: now, source: source, audience: audience),
            at: 0
        )
    }
}
