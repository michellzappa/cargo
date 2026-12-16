import CargoRemoteKit
import Foundation

// The calendar feed and the Watchlist release check (#108). The feed format and the notice rule live in
// CargoRemoteKit (`CargoCalendarFeed`, `CargoMovieReleaseNotice`). This file feeds them the resident's state.

/// What `cargoctl calendar` prints. Only the url, rotate and check actions fill `url`: it holds the feed token.
struct CargoCalendarFeedInfo: Codable, Sendable {
    var enabled: Bool
    var url: String?
    var webcalURL: String?
    var notes: [String] = []
    var events: [CargoCalendarEvent]?
    var releases: [CargoMovieRelease]?
    var checked: Int?
}

/// The body of `POST /v1/local/calendar`. The answer can hold the feed token, so the route is local-only.
struct CargoLocalCalendarRequest: Codable, Sendable {
    enum Action: String, Codable, Sendable {
        /// The feed state, the events and the Watchlist releases. No URL.
        case status
        /// The feed URL. Turns the feed on when it is off.
        case url
        /// A new token and URL. The old URL stops working.
        case rotate
        /// Turns the feed off.
        case revoke
        /// Reads the Watchlist release dates from TMDB now, then posts a due release-day notice.
        case check
    }

    var action: Action
}

extension CargoCoordinator {
    /// The release check runs at most this often.
    static let watchlistReleaseCheckInterval: TimeInterval = 20 * 3600
    /// TMDB calls in one check.
    static let watchlistReleaseCheckLimit = 100

    /// The movies on the Watchlist (saved in Cargo or imported from IMDb) that are not watched, not in the
    /// Library and not hidden by the trash. One entry per TMDB ID.
    func watchlistMovies() -> [CargoPersonalTitle] {
        let saved = state.imdbLiteBookmarks.map(\.title.personalTitle)
        let imported = state.imdbWatchlistItems.map { $0.personalTitle(metadata: state.metadata[$0.id]) }
        var seen = Set<Int>()
        return (saved + imported).filter { title in
            guard title.mediaType == .movie, let id = title.tmdbID, seen.insert(id).inserted,
                  let known = titleState(for: title) else { return false }
            return known.onWatchlist && !known.isInLibrary && !known.isHiddenFromWatchlist
        }
    }

    private func watchlistMovieKeys() -> Set<String> {
        Set(watchlistMovies().compactMap { title in title.tmdbID.map { "tmdb:movie:\($0)" } })
    }

    /// The Watchlist releases of the movies that are still on the Watchlist, soonest first.
    func currentWatchlistReleases() -> [CargoMovieRelease] {
        let keys = watchlistMovieKeys()
        return state.watchlistReleases.values.filter { keys.contains($0.key) }.sorted {
            ($0.digitalDay ?? "9999", $0.title) < ($1.digitalDay ?? "9999", $1.title)
        }
    }

    /// Every event of the feed: the last episode and each announced episode of the current season of each followed
    /// series (the same list as the Following calendar), and the digital release of each Watchlist movie.
    func calendarEvents() -> [CargoCalendarEvent] {
        var events: [CargoCalendarEvent] = []
        for subscription in state.subscriptions {
            guard case .series(let imdbID, let tmdbID, let title, _) = subscription.kind else { continue }
            let metadata = subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state)
            let upcoming = metadata?.upcomingEpisodes ?? [metadata?.nextEpisodeToAir].compactMap { $0 }
            for episode in [metadata?.lastEpisodeToAir].compactMap({ $0 }) + upcoming {
                guard let season = episode.seasonNumber, let number = episode.episodeNumber,
                      let airDate = episode.airDate,
                      let event = CargoCalendarFeed.episode(
                          showTMDBID: tmdbID, show: title, season: season, episode: number, name: episode.name,
                          airDate: airDate
                      ) else { continue }
                events.append(event)
            }
        }
        events += currentWatchlistReleases().compactMap { CargoCalendarFeed.digitalRelease($0) }
        return events
    }

    /// Runs the release check once a day from the background cycle. Between checks it only posts a due notice.
    func checkWatchlistReleasesIfNeeded(now: Date = Date()) async {
        guard !isRemoteClientMode else { return }
        if let last = state.lastWatchlistReleaseCheckAt, now.timeIntervalSince(last) < Self.watchlistReleaseCheckInterval {
            noticeDigitalReleases(now: now)
            return
        }
        await checkWatchlistReleases(now: now)
    }

    /// Reads the digital release day of each Watchlist movie from TMDB and refreshes the episode schedule of the
    /// followed series. Then it posts the release-day notice. Returns how many movies TMDB answered for.
    @discardableResult
    func checkWatchlistReleases(now: Date = Date()) async -> Int {
        guard !isRemoteClientMode, let key = keychain.readTMDBKey(), !key.isEmpty else { return 0 }
        let client = TMDBClient(apiKey: key)
        let region = TMDBClient.watchRegion
        let movies = watchlistMovies()
        let keys = Set(movies.compactMap { title in title.tmdbID.map { "tmdb:movie:\($0)" } })
        var releases = state.watchlistReleases.filter { keys.contains($0.key) }
        var checked = 0
        for movie in movies.prefix(Self.watchlistReleaseCheckLimit) {
            guard let id = movie.tmdbID, let dates = try? await client.movieReleaseDates(tmdbID: id) else { continue }
            let key = "tmdb:movie:\(id)"
            let day = dates.digitalReleaseDay(region: region)
            var release = releases[key]
                ?? CargoMovieRelease(title: movie.title, year: movie.year, tmdbID: id, digitalDay: day, checkedAt: now)
            // A new day gets its own notice.
            if release.digitalDay != day { release.noticedAt = nil }
            release.title = movie.title
            release.year = movie.year
            release.digitalDay = day
            release.checkedAt = now
            releases[key] = release
            checked += 1
        }
        state.watchlistReleases = releases
        state.lastWatchlistReleaseCheckAt = now
        persistQuietly()
        try? await refreshSubscriptionSchedules()
        noticeDigitalReleases(now: now)
        scheduleChangeNotification()
        return checked
    }

    /// Posts one notice for the Watchlist movies whose digital day is today, or passed in the last days while the
    /// Mac was off. Each movie gets one notice. It stays silent while Notifications is off.
    func noticeDigitalReleases(now: Date = Date()) {
        guard !isRemoteClientMode, state.settings.notificationsEnabled else { return }
        let zone = TimeZone.current
        let today = CargoCalendarFeed.dayString(now, timeZone: zone)
        let earliest = CargoCalendarFeed.dayString(
            now.addingTimeInterval(-Double(CargoMovieReleaseNotice.graceDays) * 86_400), timeZone: zone
        )
        let due = CargoMovieReleaseNotice.due(currentWatchlistReleases(), today: today, earliest: earliest)
        guard let notice = CargoMovieReleaseNotice.notice(for: due) else { return }
        for release in due {
            state.watchlistReleases[release.key]?.noticedAt = now
        }
        persistQuietly()
        onDigitalReleaseNotice?(notice.title, notice.body)
    }

    /// The feed URL for a token: the Tailscale name of this Mac and the resident port.
    func calendarFeedInfo(token: String?) async -> CargoCalendarFeedInfo {
        guard let token else {
            return CargoCalendarFeedInfo(enabled: false, notes: ["The calendar feed is off. Run cargoctl calendar url to turn it on."])
        }
        var notes: [String] = []
        let host: String
        if let name = await CargoTailscaleDiscovery.selfDNSName() {
            host = name
        } else {
            host = ProcessInfo.processInfo.hostName
            notes.append("Tailscale is not connected, so the URL uses \(host).")
        }
        if state.settings.remoteNetworkScope != .localNetwork {
            let reason = state.settings.remoteNetworkScope == .off ? "Remote access is off" : "The resident API listens on this Mac only"
            notes.append("\(reason). Set Network to Local network in Settings, Network and access, so other devices reach the feed.")
        }
        let address = "\(host):\(CargoHTTPServer.Configuration.defaultPort)\(CargoCalendarFeed.path)?token=\(token)"
        notes.append("Anyone with this URL can read the feed. cargoctl calendar rotate gives a new URL, cargoctl calendar revoke turns the feed off.")
        return CargoCalendarFeedInfo(enabled: true, url: "http://\(address)", webcalURL: "webcal://\(address)", notes: notes)
    }
}
