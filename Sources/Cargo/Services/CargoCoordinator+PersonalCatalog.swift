import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    func editPersonalCatalog(_ change: CargoPersonalCatalogChange) async throws {
        if try await executeRemoteIfNeeded(.editPersonalCatalog(change)) { return }
        try applyPersonalCatalogChange(change)
    }

    func applyPersonalCatalogChange(_ change: CargoPersonalCatalogChange, now: Date = Date()) throws {
        var catalog = state.personalCatalog
        switch change {
        case .setRating(let source, let rating):
            let title = try Self.validatedCatalogTitle(source)
            guard rating.map({ (1...5).contains($0) }) ?? true else {
                throw CargoRemoteAPIError.badRequest("Choose a rating from 1 to 5 stars.")
            }
            var entry = catalog.editableEntry(title: title, episode: nil, now: now)
            entry.rating = rating
            catalog.save(entry)

        case .setWatched(let source, let episode, let watched, let requestID):
            let title = try Self.validatedWatchTarget(source, episode: episode)
            if catalog.viewingHistory.contains(where: { $0.id == requestID }) { return }
            var entry = catalog.editableEntry(title: title, episode: episode, now: now)
            if watched && entry.isWatched != true {
                catalog.recordWatch(title: entry.title, episode: episode, id: requestID, now: now)
            }
            entry.isWatched = watched
            catalog.save(entry)

        case .recordRewatch(let source, let episode, let requestID):
            let title = try Self.validatedWatchTarget(source, episode: episode)
            if catalog.viewingHistory.contains(where: { $0.id == requestID }) { return }
            var entry = catalog.editableEntry(title: title, episode: episode, now: now)
            catalog.recordWatch(title: entry.title, episode: episode, id: requestID, now: now)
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
            }
        }

        guard catalog != state.personalCatalog else { return }
        var nextState = state
        nextState.personalCatalog = catalog
        nextState.lastUpdated = now
        try store.replace(with: nextState)
        state = nextState
    }

    private static func validatedCatalogTitle(_ source: CargoPersonalTitle) throws -> CargoPersonalTitle {
        guard let title = source.validated() else {
            throw CargoRemoteAPIError.badRequest("Choose a movie or series with an IMDb or TMDB ID.")
        }
        return title
    }

    private static func validatedWatchTarget(
        _ source: CargoPersonalTitle, episode: CargoPersonalEpisode?
    ) throws -> CargoPersonalTitle {
        let title = try validatedCatalogTitle(source)
        guard (title.mediaType == .movie && episode == nil) || (title.mediaType == .tv && episode?.isValid == true) else {
            throw CargoRemoteAPIError.badRequest("Choose a movie or a TV episode.")
        }
        return title
    }
}

private extension CargoPersonalCatalog {
    func editableEntry(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, now: Date) -> CargoPersonalMediaEntry {
        let related = entries.filter { $0.matches(title: title, episode: episode) }
            .sorted { $0.updatedAt > $1.updatedAt }
        let canonical = related.reduce(title) { $0.merging($1.title) }
        return CargoPersonalMediaEntry(
            title: canonical, episode: episode, rating: related.compactMap(\.rating).first,
            isWatched: related.compactMap(\.isWatched).first, updatedAt: now
        )
    }

    mutating func save(_ entry: CargoPersonalMediaEntry) {
        entries.removeAll { $0.matches(title: entry.title, episode: entry.episode) }
        if entry.rating != nil || entry.isWatched != nil {
            entries.append(entry)
        }
    }

    mutating func recordWatch(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, id: UUID, now: Date) {
        viewingHistory.insert(
            CargoViewingEvent(id: id, title: title, episode: episode, watchedAt: now, source: .manual),
            at: 0
        )
    }
}
