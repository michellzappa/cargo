import CargoRemoteKit
import Foundation

extension CargoCoordinator {
    /// Posts one notice that names the followed series with a season Cargo has not seen before (#408).
    /// The rules are pure and live in `CargoSeasonNotice`. It reads the series metadata that the schedule
    /// refresh keeps, so it makes no TMDB call. It stays silent while Notifications is off.
    func noticeNewSeasons() {
        guard !isRemoteClientMode else { return }
        let followed: [CargoSeasonNotice.Followed] = state.subscriptions.compactMap { subscription in
            guard case .series(let imdbID, let tmdbID, let title, _) = subscription.kind else { return nil }
            let facts = subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state).map(Self.returningFacts)
            return CargoSeasonNotice.Followed(
                tmdbID: tmdbID, title: title, newestSeason: facts.flatMap(CargoReturningSeries.newestSeason)
            )
        }
        let outcome = CargoSeasonNotice.evaluate(followed: followed, seen: state.seasonNoticeSeen)
        guard outcome.seen != state.seasonNoticeSeen else { return }
        state.seasonNoticeSeen = outcome.seen
        persistQuietly()
        guard state.settings.notificationsEnabled, let notice = CargoSeasonNotice.notice(for: outcome.due) else { return }
        onNewSeasonNotice?(notice.title, notice.body)
    }

    /// The TMDB facts that the returning and new-season rules read.
    static func returningFacts(_ metadata: TMDBMetadata) -> CargoReturningSeries.Facts {
        CargoReturningSeries.Facts(
            showStatus: metadata.showStatus, episodeCounts: metadata.episodeCounts,
            nextEpisodeSeason: metadata.nextEpisodeToAir?.seasonNumber,
            lastEpisodeSeason: metadata.lastEpisodeToAir?.seasonNumber
        )
    }
}
