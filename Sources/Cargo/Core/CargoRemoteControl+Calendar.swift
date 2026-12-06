import CargoRemoteKit
import Foundation

/// The calendar feed side of the resident API (#108). The router asks for the feed token on each feed request,
/// so a rotate or a revoke takes effect at once.
@MainActor
protocol CargoCalendarFeedControl: AnyObject {
    /// The current feed token. Nil when the feed is off.
    var calendarFeedToken: String? { get }
    func calendarFeedBody(now: Date) -> String
    func localCalendar(_ request: CargoLocalCalendarRequest) async throws -> CargoCalendarFeedInfo
}

extension CargoRemoteController: CargoCalendarFeedControl {
    var calendarFeedToken: String? { coordinator.calendarFeedTokens.current }

    func calendarFeedBody(now: Date) -> String {
        CargoCalendarFeed.render(coordinator.calendarEvents(), stamp: now)
    }

    func localCalendar(_ request: CargoLocalCalendarRequest) async throws -> CargoCalendarFeedInfo {
        let tokens = coordinator.calendarFeedTokens
        switch request.action {
        case .status:
            var info = await coordinator.calendarFeedInfo(token: tokens.current)
            info.url = nil
            info.webcalURL = nil
            info.notes = info.enabled ? ["The feed is on. cargoctl calendar url prints its URL."] : info.notes
            info.events = coordinator.calendarEvents()
            info.releases = coordinator.currentWatchlistReleases()
            return info
        case .url:
            let token = try tokens.ensure()
            return await coordinator.calendarFeedInfo(token: token)
        case .rotate:
            let token = try tokens.rotate()
            return await coordinator.calendarFeedInfo(token: token)
        case .revoke:
            try tokens.revoke()
            return await coordinator.calendarFeedInfo(token: nil)
        case .check:
            let checked = await coordinator.checkWatchlistReleases()
            var info = CargoCalendarFeedInfo(enabled: tokens.current != nil)
            info.checked = checked
            info.releases = coordinator.currentWatchlistReleases()
            info.events = coordinator.calendarEvents()
            if checked == 0 { info.notes = ["TMDB answered for no Watchlist movie. Check the TMDB key, or the Watchlist has no movie."] }
            return info
        }
    }
}
