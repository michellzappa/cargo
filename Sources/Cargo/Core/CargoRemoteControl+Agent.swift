import CargoRemoteKit
import Foundation

// The weekly digest and the tonight picker (#107). The rules live in CargoRemoteKit (`CargoDigestBuilder`,
// `CargoTonight`). This file feeds them the resident's state. `cargoctl digest`, `cargoctl tonight` and the
// `cargo_digest` and `cargo_tonight` MCP tools read the result.

extension CargoRemoteController {
    /// Every unwatched movie and series on the SSD. A series counts while one of its episodes on the SSD is
    /// unwatched. Downloaded videos, Not Interested titles and titles in the trash queue are left out.
    func unwatchedLibraryTitles() -> [CargoTonightCandidate] {
        let state = coordinator.state
        let catalog = state.personalCatalog
        let pendingIDs = Set(state.libraryTrashQueue.map(\.display.libraryItemID))
        return state.libraryItems.compactMap { item -> CargoTonightCandidate? in
            guard !pendingIDs.contains(item.id) else { return nil }
            let metadata = state.metadata[item.id]
            guard let title = item.personalTitle(metadata: metadata) else { return nil }
            // The shared title state decides watched, Not Interested and the trash queue (#362).
            if let titleState = coordinator.titleState(for: title),
               titleState.isWatched || titleState.isNotInterested || titleState.isTrashPending
                || titleState.series?.isWatchedToEnd == true {
                return nil
            }
            let reference = state.healthReferences[item.id]
            let canResume = state.playbackProgress.values.contains { $0.libraryItemID == item.id && $0.isResumable }
            let genres = metadata?.genreIDs ?? []
            switch item.kind {
            case .video:
                return nil
            case .movie:
                return CargoTonightCandidate(
                    libraryItemID: item.id, kind: .movie, title: item.title, year: item.year, genreIDs: genres,
                    rating: metadata?.voteAverage, runtimeMinutes: reference?.movieRuntimeMinutes,
                    isInProgress: canResume, canResume: canResume, addedAt: item.addedAt
                )
            case .show:
                let onDisk = item.episodes.keys.sorted().flatMap { season in
                    (item.episodes[season] ?? []).sorted().map { CargoPersonalEpisode(season: season, episode: $0) }
                }
                // Specials (season 0) come last: the next episode is a regular one when one is unwatched.
                let ordered = onDisk.filter { $0.season > 0 } + onDisk.filter { $0.season == 0 }
                let unwatched = ordered.filter { !catalog.isWatched(title, episode: $0) }
                guard let next = unwatched.first else { return nil }
                let watchedSome = unwatched.count < ordered.count
                return CargoTonightCandidate(
                    libraryItemID: item.id, kind: .series, title: item.title, year: item.year, genreIDs: genres,
                    rating: metadata?.voteAverage,
                    runtimeMinutes: reference?.episodeRuntimes[CargoFileHealth.episodeKey(season: next.season, episode: next.episode)],
                    nextEpisode: next, unwatchedEpisodes: unwatched.count, isInProgress: watchedSome || canResume,
                    canResume: canResume, addedAt: item.addedAt
                )
            }
        }
    }

    func tonight(_ request: CargoTonightRequest, now: Date = Date()) -> CargoTonightResult {
        CargoTonight.pick(
            unwatchedLibraryTitles(), minutes: request.minutes, mood: request.mood,
            limit: request.limit ?? CargoTonight.defaultLimit, now: now
        )
    }

    func digest(days: Int, now: Date = Date()) async -> CargoDigest {
        let state = coordinator.state
        let pendingIDs = Set(state.libraryTrashQueue.map(\.display.libraryItemID))
        let library = state.libraryItems
            .filter { !pendingIDs.contains($0.id) }
            .map {
                CargoDigestTitle(libraryItemID: $0.id, title: $0.title, year: $0.year, kind: $0.kind.rawValue, addedAt: $0.addedAt)
            }
        var showNames: [String: String] = [:]
        var airings: [CargoDigestAiring] = []
        for subscription in state.subscriptions {
            guard case .series(let imdbID, let tmdbID, let title, _) = subscription.kind else { continue }
            showNames[EpisodeLedgerEntry.normalizeIMDbID(imdbID)] = title
            let metadata = coordinator.subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state)
            for episode in [metadata?.lastEpisodeToAir, metadata?.nextEpisodeToAir].compactMap({ $0 }) {
                guard let season = episode.seasonNumber, let number = episode.episodeNumber,
                      let airDate = episode.airDate, !airDate.isEmpty else { continue }
                airings.append(CargoDigestAiring(show: title, season: season, episode: number, name: episode.name, airDate: airDate))
            }
        }
        let episodes = state.episodeLedger.filter { $0.state == .downloaded }.map { entry in
            CargoDigestEpisode(
                show: showNames[EpisodeLedgerEntry.normalizeIMDbID(entry.imdbID)] ?? entry.imdbID,
                season: entry.season, episode: entry.episode, at: entry.updatedAt
            )
        }
        var onMyServices: [CargoDigestServiceTitle]?
        var servicesNote: String?
        if state.myServices.isEmpty {
            servicesNote = "No streaming services are set. Run cargoctl services set <provider-id>."
        } else if let report = try? await watchlistServiceReport() {
            onMyServices = state.imdbLiteBookmarks.map(\.title)
                .filter { report.statuses[$0.id] == .onMine }
                .map { CargoDigestServiceTitle(key: $0.id, title: $0.title, year: $0.year) }
            if report.unchecked > 0 {
                servicesNote = "TMDB could not check \(report.unchecked) Watchlist title\(report.unchecked == 1 ? "" : "s")."
            }
        } else {
            servicesNote = "TMDB could not check the Watchlist against your services."
        }
        return CargoDigestBuilder.build(
            days: days, now: now, library: library, downloadedEpisodes: episodes, airings: airings,
            waiting: unwatchedLibraryTitles(), onMyServices: onMyServices, servicesNote: servicesNote
        )
    }
}

// The viewing diary, the year in review and the export (#106). The rules live in `CargoViewingDiary`
// (CargoRemoteKit). The resident adds the facts it knows about a watched title: runtime and genres from the
// SSD copy. A title that left the SSD has none, and the review counts it as unknown.
extension CargoRemoteController {
    func diaryFacts(for catalog: CargoPersonalCatalog) -> [UUID: CargoDiaryFacts] {
        let state = coordinator.state
        var result: [UUID: CargoDiaryFacts] = [:]
        for event in catalog.viewingHistory {
            guard let item = state.libraryItems.first(where: { item in
                guard item.kind != .video, let title = item.personalTitle(metadata: state.metadata[item.id]),
                      title.matches(event.title) else { return false }
                guard let episode = event.episode else { return true }
                return item.episodes[episode.season, default: []].contains(episode.episode)
            }) else { continue }
            var runtime = state.healthReferences[item.id]?.movieRuntimeMinutes
            if let episode = event.episode {
                runtime = state.healthReferences[item.id]?
                    .episodeRuntimes[CargoFileHealth.episodeKey(season: episode.season, episode: episode.episode)]
            }
            result[event.id] = CargoDiaryFacts(runtimeMinutes: runtime, genreIDs: state.metadata[item.id]?.genreIDs)
        }
        return result
    }

    func diary(_ request: CargoDiaryRequest) -> CargoDiary {
        CargoViewingDiary.diary(coordinator.state.personalCatalog, year: request.year, limit: request.limit)
    }

    func yearInReview(year: Int) -> CargoYearInReview {
        let catalog = coordinator.state.personalCatalog
        return CargoViewingDiary.yearInReview(catalog, year: year, facts: diaryFacts(for: catalog))
    }

    func diaryExport(_ request: CargoDiaryExportRequest) throws -> CargoDiaryExport {
        try CargoViewingDiary.export(coordinator.state.personalCatalog, format: request.format, year: request.year)
    }
}

/// Resident-only reads for agents that the HTTP API adds beyond `CargoRemoteControlling`.
@MainActor
protocol CargoRemoteAgentProviding: AnyObject {
    func tonight(_ request: CargoTonightRequest, now: Date) -> CargoTonightResult
    func digest(days: Int, now: Date) async -> CargoDigest
    func diary(_ request: CargoDiaryRequest) -> CargoDiary
    func yearInReview(year: Int) -> CargoYearInReview
    func diaryExport(_ request: CargoDiaryExportRequest) throws -> CargoDiaryExport
}

extension CargoRemoteController: CargoRemoteAgentProviding {}
